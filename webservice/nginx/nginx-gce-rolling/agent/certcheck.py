#!/usr/bin/env python3
"""Certificate validation helpers for the nginx dynamic agent.

These checks live in the *certificate plane* of the agent: they answer
"is this certificate usable at all?" before anything is allowed to touch
the live nginx configuration.

Checks implemented:

* cert <-> key pairing (public key fingerprint comparison)
* validity window (notBefore / notAfter)
* SAN coverage of the nginx server_name patterns (wildcard aware)

Everything is implemented on top of the openssl CLI so that the agent
stays dependency-free.

Note on nginx behaviour: nginx does NOT complain about an expired
certificate or a SAN mismatch -- the symptom is a TLS handshake failure
on the client.  That is exactly why these checks belong here.
"""

from __future__ import annotations

import hashlib
import re
import ssl
import subprocess
from datetime import datetime, timezone
from typing import Dict, Iterable, List, Optional, Sequence, Tuple

OPENSSL = "openssl"
DEFAULT_TIMEOUT = 30


class CertCheckError(RuntimeError):
    """Raised when a certificate cannot be parsed or fails a check."""


# --------------------------------------------------------------------------
# low level openssl helpers
# --------------------------------------------------------------------------
def _run(args: Sequence[str], stdin: Optional[bytes] = None) -> bytes:
    try:
        proc = subprocess.run(
            list(args),
            input=stdin,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=DEFAULT_TIMEOUT,
        )
    except FileNotFoundError as exc:
        raise CertCheckError(OPENSSL + " not found: " + str(exc)) from exc
    except subprocess.TimeoutExpired as exc:
        raise CertCheckError(" ".join(args) + " timed out") from exc
    if proc.returncode != 0:
        err = (proc.stderr or b"").decode("utf-8", "replace").strip()
        raise CertCheckError(" ".join(args) + " failed: " + err)
    return proc.stdout or b""


def _sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


# --------------------------------------------------------------------------
# public key fingerprints
# --------------------------------------------------------------------------
def cert_pubkey_fingerprint(cert_path: str) -> str:
    """sha256 of the DER encoded SubjectPublicKeyInfo of the certificate."""
    pem = _run([OPENSSL, "x509", "-in", cert_path, "-noout", "-pubkey"])
    der = _run([OPENSSL, "pkey", "-pubin", "-outform", "DER"], stdin=pem)
    return _sha256(der)


def key_pubkey_fingerprint(key_path: str) -> str:
    """sha256 of the DER encoded SubjectPublicKeyInfo of the private key."""
    der = _run([OPENSSL, "pkey", "-in", key_path, "-pubout", "-outform", "DER"])
    return _sha256(der)


def cert_key_match(cert_path: str, key_path: str) -> bool:
    """True when the certificate and the private key belong together."""
    return cert_pubkey_fingerprint(cert_path) == key_pubkey_fingerprint(key_path)


# --------------------------------------------------------------------------
# validity window
# --------------------------------------------------------------------------
def _cert_date(cert_path: str, flag: str) -> datetime:
    out = _run([OPENSSL, "x509", "-in", cert_path, "-noout", flag])
    text = out.decode("utf-8", "replace").strip()
    if "=" not in text:
        raise CertCheckError("unexpected openssl output: " + repr(text))
    value = text.split("=", 1)[1].strip()
    try:
        ts = ssl.cert_time_to_seconds(value)
    except ValueError as exc:
        raise CertCheckError("cannot parse certificate date " + repr(value)) from exc
    return datetime.fromtimestamp(ts, tz=timezone.utc)


def cert_not_before(cert_path: str) -> datetime:
    return _cert_date(cert_path, "-startdate")


def cert_not_after(cert_path: str) -> datetime:
    return _cert_date(cert_path, "-enddate")


def cert_is_expired(cert_path: str, now: Optional[datetime] = None) -> bool:
    now = now or datetime.now(timezone.utc)
    return cert_not_after(cert_path) <= now


def cert_expires_in_days(cert_path: str, now: Optional[datetime] = None) -> float:
    now = now or datetime.now(timezone.utc)
    return (cert_not_after(cert_path) - now).total_seconds() / 86400.0


# --------------------------------------------------------------------------
# SAN handling
# --------------------------------------------------------------------------
def cert_sans(cert_path: str) -> List[str]:
    """All DNS entries of the Subject Alternative Name extension."""
    try:
        out = _run(
            [OPENSSL, "x509", "-in", cert_path, "-noout", "-ext", "subjectAltName"]
        )
    except CertCheckError:
        # Older openssl: fall back to parsing the full text dump.
        out = _run([OPENSSL, "x509", "-in", cert_path, "-noout", "-text"])
        return _parse_sans_from_text(out.decode("utf-8", "replace"))

    text = out.decode("utf-8", "replace")
    if "X509v3 Subject Alternative Name" not in text:
        return []
    return re.findall(r"DNS:([^,\s]+)", text)


def _parse_sans_from_text(text: str) -> List[str]:
    lines = text.splitlines()
    for index, line in enumerate(lines):
        if "Subject Alternative Name" in line:
            collected: List[str] = []
            for follow in lines[index + 1 :]:
                stripped = follow.strip()
                if not stripped.startswith("DNS:"):
                    if collected:
                        break
                    continue
                collected.extend(re.findall(r"DNS:([^,\s]+)", stripped))
                if stripped.endswith(","):
                    continue
                break
            return collected
    return []


def _strip_dot(value: str) -> str:
    return value.strip().lower().rstrip(".")


def host_matches_pattern(pattern: str, host: str) -> bool:
    """Match a concrete host against a (possibly wildcard) pattern.

    "*.example.com" matches "a.example.com" but neither "example.com"
    nor "a.b.example.com".
    """
    pattern = _strip_dot(pattern)
    host = _strip_dot(host)
    if pattern.startswith("*."):
        suffix = pattern[1:]
        if not host.endswith(suffix):
            return False
        label = host[: -len(suffix)]
        return bool(label) and "." not in label
    return pattern == host


def wildcard_covers_wildcard(cert_san: str, server_name: str) -> bool:
    """True when a wildcard certificate SAN covers a wildcard server_name.

    A certificate for "*.team1.fqdn.com" covers the server_name
    "*.team1.fqdn.com" (identical label count) but it does NOT cover
    "*.x.team1.fqdn.com" (one extra label) and it does not cover
    "*.fqdn.com" either.
    """
    cert_san = _strip_dot(cert_san)
    server_name = _strip_dot(server_name)
    if cert_san == server_name:
        return True
    if not cert_san.startswith("*.") or not server_name.startswith("*."):
        return False
    return cert_san[2:] == server_name[2:]


def cert_covers_server_name(cert_path: str, server_name: str) -> bool:
    """True when the certificate is valid for the given nginx server_name."""
    server_name = server_name.strip()
    if not server_name:
        return True
    if server_name in ("_", "*"):
        # nginx catch-all server_name -- any certificate technically works
        return True
    if server_name.startswith("~"):
        # regular expression server_name -- cannot be verified statically
        return True

    sans = cert_sans(cert_path)
    if not sans:
        return False

    for san in sans:
        san = _strip_dot(san)
        if san.startswith("*."):
            if server_name.startswith("*."):
                if wildcard_covers_wildcard(san, server_name):
                    return True
            else:
                if host_matches_pattern(san, server_name):
                    return True
        else:
            if _strip_dot(server_name) == san:
                return True
    return False


def cert_covers_all(cert_path: str, server_names: Iterable[str]) -> List[str]:
    """Return the list of server_names that the certificate does NOT cover."""
    return [name for name in server_names if not cert_covers_server_name(cert_path, name)]


# --------------------------------------------------------------------------
# nginx configuration parsing (minimal, best effort)
# --------------------------------------------------------------------------
_COMMENT_RE = re.compile(r"#[^\n]*")


def strip_comments(text: str) -> str:
    """Remove nginx # comments.

    Limitation: a # inside a quoted string would be stripped too.  That is
    acceptable for the machine generated templates this agent consumes and
    it is documented in docs/04-operations.md.
    """
    return _COMMENT_RE.sub("", text)


def iter_server_blocks(text: str) -> Iterable[str]:
    """Yield the body of every "server { ... }" block."""
    cleaned = strip_comments(text)
    for match in re.finditer(r"\bserver\s*\{", cleaned):
        depth = 1
        index = match.end()
        while index < len(cleaned) and depth > 0:
            char = cleaned[index]
            if char == "{":
                depth += 1
            elif char == "}":
                depth -= 1
            index += 1
        if depth == 0:
            yield cleaned[match.end() : index - 1]


def parse_server_names(text: str) -> List[str]:
    """All server_name values found in the configuration."""
    names: List[str] = []
    for block in iter_server_blocks(text):
        for match in re.finditer(r"\bserver_name\s+([^;]+);", block):
            names.extend(match.group(1).split())
    return names


def parse_cert_refs(text: str) -> Tuple[List[str], List[str]]:
    """Return (certificate_paths, certificate_key_paths) referenced by the config."""
    certs: List[str] = []
    keys: List[str] = []
    for block in iter_server_blocks(text):
        for match in re.finditer(r"\bssl_certificate\s+([^;]+);", block):
            certs.extend(match.group(1).split())
        for match in re.finditer(r"\bssl_certificate_key\s+([^;]+);", block):
            keys.extend(match.group(1).split())
    return certs, keys


# --------------------------------------------------------------------------
# convenience report
# --------------------------------------------------------------------------
def describe_cert(cert_path: str) -> Dict[str, object]:
    """A small dict describing the certificate, for logs and RELEASE.json."""
    try:
        subject = (
            _run([OPENSSL, "x509", "-in", cert_path, "-noout", "-subject"])
            .decode("utf-8", "replace")
            .strip()
        )
        sans = cert_sans(cert_path)
        not_after = cert_not_after(cert_path)
        fingerprint = cert_pubkey_fingerprint(cert_path)
    except CertCheckError as exc:
        return {"error": str(exc)}
    return {
        "subject": subject,
        "sans": sans,
        "not_after": not_after.isoformat(),
        "not_after_ts": int(not_after.timestamp()),
        "pubkey_sha256": fingerprint,
    }
