#!/usr/bin/env python3
"""The release manifest -- the contract between the two planes.

The manifest is the only thing the configuration plane and the certificate
plane share.  It describes ONE release:

    release_id      immutable identifier of this release (idempotency key)
    created_at      publication timestamp
    teams[]         per team:
        config_object        bucket object holding the nginx snippet
        server_names[]       the domains this team serves
        certificate:
            cert_object / key_object   bucket objects holding the KMS ciphertext
            cert_file  / key_file       file names inside the release directory
            kms_key                    Cloud KMS key used to decrypt

Two modes are supported:

manifest   the bucket contains a release-manifest.json (recommended)
legacy     the bucket only contains loose *.conf and *.en objects; the
           dependency graph is derived by parsing the configurations

See docs/02-decoupling-design.md for the rationale.
"""

from __future__ import annotations

import hashlib
import json
import os
from dataclasses import dataclass, field
from typing import Callable, Dict, List, Optional, Sequence, Tuple

import certcheck


class ManifestError(RuntimeError):
    """Raised when a manifest is missing required information."""


def strip_en_suffix(name: str) -> str:
    """'team1.cer.en' -> 'team1.cer'"""
    base = os.path.basename(name)
    if base.endswith(".en"):
        return base[: -len(".en")]
    return base


def sha256_hex(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


@dataclass
class CertSpec:
    """The certificate pair of one team."""

    name: str
    cert_object: str
    key_object: str
    cert_file: str
    key_file: str
    cert_sha256: Optional[str] = None
    key_sha256: Optional[str] = None
    kms_key: Optional[str] = None
    not_before: Optional[str] = None
    not_after: Optional[str] = None

    def to_dict(self) -> Dict[str, object]:
        return {
            "name": self.name,
            "cert_object": self.cert_object,
            "key_object": self.key_object,
            "cert_file": self.cert_file,
            "key_file": self.key_file,
            "cert_sha256": self.cert_sha256,
            "key_sha256": self.key_sha256,
            "kms_key": self.kms_key,
            "not_before": self.not_before,
            "not_after": self.not_after,
        }


@dataclass
class TeamSpec:
    """One team: one nginx server block plus the certificate it serves."""

    name: str
    config_object: str
    config_file: str
    config_sha256: Optional[str] = None
    server_names: List[str] = field(default_factory=list)
    cert: Optional[CertSpec] = None

    def to_dict(self) -> Dict[str, object]:
        return {
            "name": self.name,
            "config_object": self.config_object,
            "config_file": self.config_file,
            "config_sha256": self.config_sha256,
            "server_names": list(self.server_names),
            "certificate": self.cert.to_dict() if self.cert else None,
        }


@dataclass
class Manifest:
    """An immutable description of one release."""

    release_id: str
    created_at: str
    teams: Dict[str, TeamSpec]
    source: str = "manifest"
    raw: Dict[str, object] = field(default_factory=dict)

    @property
    def team_list(self) -> List[TeamSpec]:
        return [self.teams[key] for key in sorted(self.teams)]

    def to_dict(self) -> Dict[str, object]:
        return {
            "release_id": self.release_id,
            "created_at": self.created_at,
            "source": self.source,
            "teams": {name: team.to_dict() for name, team in self.teams.items()},
        }

    # ------------------------------------------------------------------
    @classmethod
    def from_json(cls, data: Dict[str, object]) -> "Manifest":
        if not isinstance(data, dict):
            raise ManifestError("manifest must be a JSON object")

        release_id = str(data.get("release_id") or "").strip()
        created_at = str(data.get("created_at") or "")

        teams_raw = data.get("teams")
        if teams_raw is None:
            teams_raw = {}
        if not isinstance(teams_raw, dict):
            raise ManifestError("manifest 'teams' must be an object")

        teams: Dict[str, TeamSpec] = {}
        for team_name, team_raw in teams_raw.items():
            if not isinstance(team_raw, dict):
                raise ManifestError("team " + repr(team_name) + " must be an object")

            config_object = str(team_raw.get("config_object") or "").strip()
            if not config_object:
                raise ManifestError(
                    "team " + repr(team_name) + " is missing 'config_object'"
                )
            config_file = str(
                team_raw.get("config_file") or os.path.basename(config_object)
            )

            cert_raw = team_raw.get("certificate") or team_raw.get("cert") or {}
            if not isinstance(cert_raw, dict):
                raise ManifestError(
                    "team " + repr(team_name) + " has an invalid 'certificate'"
                )
            cert_object = str(
                cert_raw.get("cert_object") or cert_raw.get("cipher_object") or ""
            ).strip()
            key_object = str(
                cert_raw.get("key_object") or cert_raw.get("cipher_key_object") or ""
            ).strip()
            if not cert_object or not key_object:
                raise ManifestError(
                    "team "
                    + repr(team_name)
                    + " is missing certificate.cert_object / certificate.key_object"
                )
            cert_file = str(cert_raw.get("cert_file") or strip_en_suffix(cert_object))
            key_file = str(cert_raw.get("key_file") or strip_en_suffix(key_object))

            cert = CertSpec(
                name=str(cert_raw.get("name") or strip_en_suffix(cert_object)),
                cert_object=cert_object,
                key_object=key_object,
                cert_file=cert_file,
                key_file=key_file,
                cert_sha256=cert_raw.get("cert_sha256"),
                key_sha256=cert_raw.get("key_sha256"),
                kms_key=cert_raw.get("kms_key"),
                not_before=cert_raw.get("not_before"),
                not_after=cert_raw.get("not_after"),
            )

            server_names = team_raw.get("server_names") or []
            if isinstance(server_names, str):
                server_names = server_names.split()
            if not isinstance(server_names, list):
                raise ManifestError(
                    "team " + repr(team_name) + " has an invalid 'server_names'"
                )

            teams[str(team_name)] = TeamSpec(
                name=str(team_name),
                config_object=config_object,
                config_file=config_file,
                config_sha256=team_raw.get("config_sha256"),
                server_names=[str(n) for n in server_names],
                cert=cert,
            )

        if not release_id:
            # Fall back to a content hash so that the release is still
            # idempotent even when the publisher did not set an id.
            canonical = json.dumps(data, sort_keys=True, separators=(",", ":"))
            release_id = "auto-" + sha256_hex(canonical.encode())[:16]

        return cls(
            release_id=release_id,
            created_at=created_at,
            teams=teams,
            source="manifest",
            raw=data,
        )

    # ------------------------------------------------------------------
    @classmethod
    def legacy_from_configs(
        cls,
        configs: Sequence[Tuple[str, str]],
        default_kms_key: str,
        resolve_cipher: Callable[[str], Optional[str]],
        release_id: str,
        created_at: str = "",
    ) -> "Manifest":
        """Build a manifest from loose configuration files.

        configs          sequence of (bucket_object_name, config_text)
        default_kms_key  KMS key used when the bucket layout does not
                         carry per-team key information
        resolve_cipher   callable(basename) -> bucket object of the
                         ciphertext, or None when it cannot be found
        """
        teams: Dict[str, TeamSpec] = {}
        problems: List[str] = []

        for obj_name, text in configs:
            stem = os.path.basename(obj_name)
            if stem.endswith(".conf"):
                stem = stem[: -len(".conf")]
            team_name = stem

            server_names = certcheck.parse_server_names(text)
            cert_paths, key_paths = certcheck.parse_cert_refs(text)

            cert_spec: Optional[CertSpec] = None
            if cert_paths and key_paths:
                cert_base = os.path.basename(cert_paths[0])
                key_base = os.path.basename(key_paths[0])
                cert_obj = resolve_cipher(cert_base)
                key_obj = resolve_cipher(key_base)
                if cert_obj and key_obj:
                    cert_spec = CertSpec(
                        name=strip_en_suffix(cert_base),
                        cert_object=cert_obj,
                        key_object=key_obj,
                        cert_file=cert_base,
                        key_file=key_base,
                        kms_key=default_kms_key or None,
                    )
                else:
                    problems.append(
                        "team "
                        + team_name
                        + ": cannot locate the ciphertext for "
                        + cert_base
                        + " / "
                        + key_base
                        + " in the bucket"
                    )
            elif cert_paths or key_paths:
                problems.append(
                    "team "
                    + team_name
                    + ": ssl_certificate and ssl_certificate_key must both be set"
                )

            teams[team_name] = TeamSpec(
                name=team_name,
                config_object=obj_name,
                config_file=os.path.basename(obj_name),
                config_sha256=sha256_hex(text.encode()),
                server_names=server_names,
                cert=cert_spec,
            )

        if problems:
            raise ManifestError("; ".join(problems))

        return cls(
            release_id=release_id,
            created_at=created_at,
            teams=teams,
            source="legacy",
            raw={"legacy": True},
        )
