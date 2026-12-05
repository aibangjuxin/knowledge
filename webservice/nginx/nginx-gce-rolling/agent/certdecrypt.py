#!/usr/bin/env python3
"""KMS envelope decryption for nginx TLS material.

Bucket layout (application-level envelope encryption)::

    gs://<bucket>/certs/<name>.cer.en   # KMS ciphertext of the PEM certificate
    gs://<bucket>/certs/<name>.key.en   # KMS ciphertext of the PEM private key

The plaintext is recovered with a Cloud KMS key.  Two interchangeable
back-ends are provided:

gcloud    spawns "gcloud kms decrypt" -- zero python dependencies,
          works on minimal GCE images.  This is the default because the
          gcloud SDK is already present on the image.
kmsapi    uses the google-cloud-kms client -- no process spawns,
          noticeably faster when a release touches many teams.

The module is intentionally dependency-free so that it can be imported by
both the long running agent and the boot-time bootstrap script.

Only *decryption* is ever performed; the agent never calls Encrypt.
"""

from __future__ import annotations

import argparse
import json
import logging
import os
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from typing import Optional

LOG = logging.getLogger("certdecrypt")

DEFAULT_TIMEOUT = 60


class DecryptError(RuntimeError):
    """Raised when ciphertext could not be turned into plaintext."""


@dataclass(frozen=True)
class KmsKeyRef:
    """A Cloud KMS crypto key, optionally pinned to a key version.

    Accepted textual forms::

        projects/P/locations/L/keyRings/R/cryptoKeys/K
        projects/P/locations/L/keyRings/R/cryptoKeys/K/cryptoKeyVersions/V
        P/L/R/K
    """

    project: str
    location: str
    keyring: str
    key: str
    version: Optional[str] = None

    @classmethod
    def parse(cls, raw: str, default_project: str = "") -> "KmsKeyRef":
        raw = (raw or "").strip()
        if not raw:
            raise DecryptError("empty KMS key reference")

        if raw.startswith("projects/"):
            parts = raw.split("/")
            if len(parts) % 2 != 0:
                raise DecryptError("malformed KMS key reference: " + repr(raw))
            kv = {parts[i]: parts[i + 1] for i in range(0, len(parts), 2)}
            for required in ("locations", "keyRings", "cryptoKeys"):
                if required not in kv:
                    raise DecryptError(
                        "KMS key reference " + repr(raw) + " is missing " + repr(required)
                    )
            project = kv.get("projects") or default_project
            if not project:
                raise DecryptError(
                    "cannot determine project for KMS key reference " + repr(raw)
                )
            return cls(
                project=project,
                location=kv["locations"],
                keyring=kv["keyRings"],
                key=kv["cryptoKeys"],
                version=kv.get("cryptoKeyVersions"),
            )

        bits = raw.split("/")
        if len(bits) == 4:
            project, location, keyring, key = bits
            project = project or default_project
            if not project:
                raise DecryptError(
                    "cannot determine project for KMS key reference " + repr(raw)
                )
            return cls(project, location, keyring, key)

        raise DecryptError("cannot parse KMS key reference: " + repr(raw))

    @property
    def crypto_key_name(self) -> str:
        return (
            "projects/" + self.project
            + "/locations/" + self.location
            + "/keyRings/" + self.keyring
            + "/cryptoKeys/" + self.key
        )

    @property
    def crypto_key_version_name(self) -> Optional[str]:
        if not self.version:
            return None
        return self.crypto_key_name + "/cryptoKeyVersions/" + self.version

    def __str__(self) -> str:  # pragma: no cover - cosmetic
        return self.crypto_key_version_name or self.crypto_key_name


class Decryptor:
    """Interface implemented by every back-end."""

    name = "base"

    def decrypt(self, ciphertext: bytes, key: KmsKeyRef) -> bytes:
        raise NotImplementedError


class GcloudDecryptor(Decryptor):
    """Decrypt by shelling out to gcloud kms decrypt.

    Pros: no python dependencies, identical behaviour to what an operator
          would run by hand during an incident.
    Cons: one process per object (roughly 0.4-0.8s each).
    """

    name = "gcloud"

    def __init__(self, timeout: int = DEFAULT_TIMEOUT, gcloud_bin: str = "gcloud"):
        self.timeout = timeout
        self.gcloud_bin = gcloud_bin

    def decrypt(self, ciphertext: bytes, key: KmsKeyRef) -> bytes:
        if key.version:
            # gcloud's --key flag does not accept a key version; a pinned
            # version is only supported by the API back-end.
            raise DecryptError(
                "gcloud back-end cannot pin a cryptoKeyVersion; "
                "use --kms-backend kmsapi or drop the version from the manifest"
            )

        with tempfile.TemporaryDirectory(prefix="ngxdec-") as tmpdir:
            cipher_path = os.path.join(tmpdir, "ciphertext.bin")
            plain_path = os.path.join(tmpdir, "plaintext.bin")
            with open(cipher_path, "wb") as fh:
                fh.write(ciphertext)

            cmd = [
                self.gcloud_bin,
                "kms",
                "decrypt",
                "--ciphertext-file",
                cipher_path,
                "--plaintext-file",
                plain_path,
                "--key",
                key.key,
                "--keyring",
                key.keyring,
                "--location",
                key.location,
                "--project",
                key.project,
                "--quiet",
            ]
            LOG.debug("running: %s", " ".join(cmd))
            try:
                proc = subprocess.run(
                    cmd,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    timeout=self.timeout,
                )
            except FileNotFoundError as exc:
                raise DecryptError(self.gcloud_bin + " not found: " + str(exc)) from exc
            except subprocess.TimeoutExpired as exc:
                raise DecryptError(
                    "gcloud kms decrypt timed out after " + str(self.timeout) + "s"
                ) from exc

            if proc.returncode != 0:
                stderr = (proc.stderr or b"").decode("utf-8", "replace").strip()
                raise DecryptError(
                    "gcloud kms decrypt failed (rc="
                    + str(proc.returncode)
                    + ") for "
                    + str(key)
                    + ": "
                    + stderr
                )
            if not os.path.exists(plain_path):
                raise DecryptError(
                    "gcloud kms decrypt reported success but produced no plaintext for "
                    + str(key)
                )
            with open(plain_path, "rb") as fh:
                return fh.read()


class KmsApiDecryptor(Decryptor):
    """Decrypt through the Cloud KMS client library.

    Pros: no process spawns, supports pinned cryptoKeyVersions.
    Cons: requires google-cloud-kms to be installed.
    """

    name = "kmsapi"

    def __init__(self, timeout: int = DEFAULT_TIMEOUT):
        try:
            from google.cloud import kms_v1  # type: ignore
        except ImportError as exc:  # pragma: no cover - depends on env
            raise DecryptError(
                "google-cloud-kms is not installed; "
                "install agent/requirements.txt or use --kms-backend gcloud"
            ) from exc
        self._kms = kms_v1
        self._client = kms_v1.KeyManagementServiceClient()
        self.timeout = timeout

    def _resolve_version(self, key: KmsKeyRef) -> str:
        if key.version:
            return key.crypto_key_name + "/cryptoKeyVersions/" + key.version
        try:
            crypto_key = self._client.get_crypto_key(
                request={"name": key.crypto_key_name}, timeout=self.timeout
            )
            primary = getattr(crypto_key, "primary", None)
            if primary and primary.name:
                return primary.name
        except Exception as exc:  # noqa: BLE001 - surfaced as DecryptError
            raise DecryptError(
                "cannot resolve primary cryptoKeyVersion for " + str(key) + ": " + str(exc)
            ) from exc
        raise DecryptError(
            "crypto key " + key.crypto_key_name + " has no primary version; "
            "publish a manifest with an explicit cryptoKeyVersion"
        )

    def decrypt(self, ciphertext: bytes, key: KmsKeyRef) -> bytes:
        version_name = self._resolve_version(key)
        try:
            response = self._client.decrypt(
                request={"name": version_name, "ciphertext": ciphertext},
                timeout=self.timeout,
            )
        except Exception as exc:  # noqa: BLE001 - surfaced as DecryptError
            raise DecryptError(
                "KMS decrypt failed for " + version_name + ": " + str(exc)
            ) from exc
        return response.plaintext


class PlaintextDecryptor(Decryptor):
    """Local-test-only back-end.

    Expects the "ciphertext" to be a UTF-8 file whose first line is
    LOCALPLAINTEXT; everything after the first newline is the plaintext.
    This exists purely so that the end-to-end test can run without a KMS
    account.  The agent refuses to enable it unless
    --allow-plaintext-backend is passed explicitly.
    """

    name = "plain"
    MAGIC = "LOCALPLAINTEXT"

    def decrypt(self, ciphertext: bytes, key: KmsKeyRef) -> bytes:
        head, sep, tail = ciphertext.partition(b"\n")
        if not sep or head.strip() != self.MAGIC.encode():
            raise DecryptError(
                "plaintext back-end expects a file starting with "
                + repr(self.MAGIC)
                + " (this is the local test format)"
            )
        return tail


def build_decryptor(backend: str, timeout: int = DEFAULT_TIMEOUT) -> Decryptor:
    backend = (backend or "gcloud").lower()
    if backend == "gcloud":
        return GcloudDecryptor(timeout=timeout)
    if backend == "kmsapi":
        return KmsApiDecryptor(timeout=timeout)
    if backend == "plain":
        return PlaintextDecryptor()
    raise DecryptError("unknown kms backend: " + repr(backend))


def decrypt_bytes(
    ciphertext: bytes,
    key_ref: str,
    decryptor: Decryptor,
    default_project: str = "",
) -> bytes:
    """Decrypt ciphertext with the key named by key_ref."""
    key = KmsKeyRef.parse(key_ref, default_project=default_project)
    return decryptor.decrypt(ciphertext, key)


def decrypt_file(
    src_path: str,
    dst_path: str,
    key_ref: str,
    decryptor: Decryptor,
    default_project: str = "",
    mode: int = 0o600,
) -> bytes:
    """Decrypt src_path into dst_path; returns the plaintext bytes."""
    with open(src_path, "rb") as fh:
        ciphertext = fh.read()
    plaintext = decrypt_bytes(ciphertext, key_ref, decryptor, default_project)
    tmp_path = dst_path + ".tmp"
    with open(tmp_path, "wb") as fh:
        fh.write(plaintext)
        fh.flush()
        os.fsync(fh.fileno())
    os.chmod(tmp_path, mode)
    os.replace(tmp_path, dst_path)
    return plaintext


def _main(argv: Optional[list] = None) -> int:
    parser = argparse.ArgumentParser(
        description="Decrypt a KMS envelope-encrypted file (helper CLI)."
    )
    parser.add_argument("--ciphertext-file", required=True)
    parser.add_argument("--plaintext-file", required=True)
    parser.add_argument("--kms-key", required=True)
    parser.add_argument(
        "--backend", default="gcloud", choices=["gcloud", "kmsapi", "plain"]
    )
    parser.add_argument("--project", default="")
    args = parser.parse_args(argv)

    logging.basicConfig(level=logging.INFO, format="%(message)s")
    try:
        decryptor = build_decryptor(args.backend)
        plaintext = decrypt_file(
            args.ciphertext_file,
            args.plaintext_file,
            args.kms_key,
            decryptor,
            default_project=args.project,
        )
    except DecryptError as exc:
        LOG.error("%s", exc)
        return 1
    print(json.dumps({"bytes": len(plaintext), "output": args.plaintext_file}))
    return 0


if __name__ == "__main__":
    sys.exit(_main())
