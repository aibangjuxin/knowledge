#!/usr/bin/env python3
"""nginx dynamic configuration + certificate agent.

Replaces the "decrypt the certificates during a rolling update" model with
a reconciler that keeps the running nginx in sync with a release published
in a GCS bucket.

    +------------------+        +------------------+
    |  CONFIG PLANE    |        |  CERT PLANE      |
    |  plain *.conf    |        |  *.cer.en/*.key.en|
    |  no decryption   |        |  KMS decrypt     |
    +--------+---------+        +--------+---------+
             |                           |
             |        release manifest  |  (the only shared contract)
             +------------+--------------+
                          v
              +---------------------------+
              |  release/<id>/             |
              |    conf/teams/*.conf       |
              |    certs/*.cer             |
              |    private/*.key           |
              +------------+--------------+
                           v
              atomic symlink swap  ->  nginx -t  ->  nginx -s reload

The two planes are independent: a KMS failure never blocks the download of
the configurations and a syntax error in a configuration never blocks the
decryption of a certificate.  They are joined exactly once, in the commit
step, where both are swapped in with a single rename(2).

See docs/02-decoupling-design.md for the full rationale.
"""

from __future__ import annotations

import argparse
import fcntl
import hashlib
import json
import os
import re
import shutil
import signal
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from typing import Dict, List, Optional, Sequence, Tuple

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import bucket as bucket_mod  # noqa: E402
import certcheck  # noqa: E402
import certdecrypt  # noqa: E402
import manifest as manifest_mod  # noqa: E402
import nginxctl  # noqa: E402

LEVELS = {"debug": 10, "info": 20, "warning": 30, "error": 40}


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


def sha256_hex(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sanitize_release_id(release_id: str) -> str:
    """Make a release id safe to use as a directory name."""
    cleaned = re.sub(r"[^A-Za-z0-9._-]", "_", release_id.strip())
    return cleaned[:180] or "release"


class RejectedRelease(Exception):
    """A release that must not become live (with a machine readable reason)."""

    def __init__(self, reason: str, detail: str = ""):
        super().__init__(reason + ": " + detail if detail else reason)
        self.reason = reason
        self.detail = detail


class JsonLogger:
    """Emit one JSON object per line (Cloud Logging friendly)."""

    def __init__(self, level: str = "info", path: Optional[str] = None):
        self.threshold = LEVELS.get(level, 20)
        self.path = path
        self._fh = None
        self._lock = threading.Lock()
        if path:
            directory = os.path.dirname(path)
            if directory:
                os.makedirs(directory, exist_ok=True)
            try:
                self._fh = open(path, "a", buffering=1)
            except OSError:
                self._fh = None

    def log(self, event: str, level: str = "info", **fields) -> None:
        if LEVELS.get(level, 20) < self.threshold:
            return
        record = {"ts": utc_now(), "level": level, "event": event}
        record.update(fields)
        line = json.dumps(record, default=str)
        with self._lock:
            try:
                print(line, flush=True)
            except (BrokenPipeError, OSError):
                pass
            if self._fh is not None:
                try:
                    self._fh.write(line + "\n")
                except OSError:
                    pass

    def close(self) -> None:
        if self._fh is not None:
            try:
                self._fh.close()
            except OSError:
                pass
            self._fh = None


class Agent:
    """The reconciler."""

    def __init__(self, opts: argparse.Namespace):
        self.o = opts
        self.logger = JsonLogger(opts.log_level, opts.log_file)
        self.stop_requested = False

        root = (opts.runtime_root or "").rstrip("/")
        self.root = root

        def p(path: str) -> str:
            if root:
                return os.path.join(root, path.lstrip("/"))
            return path

        self.state_dir = p(opts.state_dir)
        self.releases_dir = os.path.join(self.state_dir, "releases")
        self.current_link = os.path.join(self.state_dir, "current")
        self.state_file = os.path.join(self.state_dir, "state", "applied.json")
        self.metrics_file = os.path.join(self.state_dir, "state", "metrics.json")
        self.lock_file = os.path.join(self.state_dir, "state", "agent.lock")

        self.teams_conf_dir = p(opts.teams_conf_dir)
        self.certs_dir = p(opts.certs_dir)
        self.keys_dir = p(opts.keys_dir)
        self.nginx_conf = p(opts.nginx_conf)

        self.bucket = bucket_mod.BucketClient(
            opts.bucket, opts.bucket_backend, timeout=opts.http_timeout
        )
        self.decryptor = certdecrypt.build_decryptor(opts.kms_backend)
        self.nginx = nginxctl.NginxController(
            nginx_bin=opts.nginx_bin,
            conf=self.nginx_conf,
            prefix=opts.nginx_prefix or None,
            reload_cmd=opts.reload_cmd or None,
            timeout=opts.nginx_timeout,
        )

        self.created_links: List[str] = []
        self._counter_lock = threading.Lock()
        self.counters = {
            "kms_decrypt_calls": 0,
            "reloads": 0,
            "bucket_gets": 0,
            "consecutive_failures": 0,
        }
        self.last_success_ts: Optional[int] = None
        self.last_error: Optional[str] = None

    # ------------------------------------------------------------------
    # small helpers
    # ------------------------------------------------------------------
    def log(self, event: str, level: str = "info", **fields) -> None:
        self.logger.log(event, level, **fields)

    def _ensure_dirs(self) -> None:
        for path in (
            self.state_dir,
            self.releases_dir,
            os.path.dirname(self.state_file),
        ):
            os.makedirs(path, exist_ok=True)

    def _bucket_get(self, obj: str) -> bytes:
        with self._counter_lock:
            self.counters["bucket_gets"] += 1
        return self.bucket.get_bytes(obj)

    @staticmethod
    def _is_not_found(exc: Exception) -> bool:
        text = str(exc).lower()
        return any(
            token in text
            for token in ("not found", "no such", "404", "does not exist", "notfound")
        )

    # ------------------------------------------------------------------
    # locking / state
    # ------------------------------------------------------------------
    def _lock(self):
        os.makedirs(os.path.dirname(self.lock_file), exist_ok=True)
        handle = open(self.lock_file, "w")
        try:
            fcntl.flock(handle.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            handle.close()
            return None
        return handle

    def load_state(self) -> Dict[str, object]:
        try:
            with open(self.state_file, "r", encoding="utf-8") as fh:
                return json.load(fh)
        except (OSError, ValueError):
            return {}

    def save_state(self, state: Dict[str, object]) -> None:
        os.makedirs(os.path.dirname(self.state_file), exist_ok=True)
        tmp = self.state_file + ".tmp"
        with open(tmp, "w", encoding="utf-8") as fh:
            json.dump(state, fh, indent=2, default=str)
            fh.write("\n")
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp, self.state_file)

    def write_metrics(self, state: Dict[str, object]) -> None:
        metrics = {
            "last_success_ts": self.last_success_ts,
            "last_attempt_ts": int(time.time()),
            "applied_release_id": state.get("release_id"),
            "last_error": self.last_error,
            "consecutive_failures": self.counters["consecutive_failures"],
            "kms_decrypt_calls": self.counters["kms_decrypt_calls"],
            "reloads": self.counters["reloads"],
            "bucket_gets": self.counters["bucket_gets"],
        }
        try:
            os.makedirs(os.path.dirname(self.metrics_file), exist_ok=True)
            tmp = self.metrics_file + ".tmp"
            with open(tmp, "w", encoding="utf-8") as fh:
                json.dump(metrics, fh, indent=2, default=str)
                fh.write("\n")
            os.replace(tmp, self.metrics_file)
        except OSError:
            pass

    # ------------------------------------------------------------------
    # manifest discovery
    # ------------------------------------------------------------------
    def fetch_manifest(self) -> manifest_mod.Manifest:
        try:
            raw = self._bucket_get(self.o.manifest_object)
        except bucket_mod.BucketError as exc:
            if self._is_not_found(exc):
                self.log(
                    "manifest_missing_legacy_mode",
                    warning=True,
                    manifest_object=self.o.manifest_object,
                )
                return self.fetch_legacy_manifest()
            raise
        try:
            data = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, ValueError) as exc:
            raise RejectedRelease(
                "manifest_invalid", self.o.manifest_object + ": " + str(exc)
            ) from exc
        return manifest_mod.Manifest.from_json(data)

    def fetch_legacy_manifest(self) -> manifest_mod.Manifest:
        """Compatibility mode: derive the dependency graph from the configs."""
        if not self.o.default_kms_key:
            raise RejectedRelease(
                "legacy_mode_needs_kms_key",
                "--default-kms-key is required when the bucket has no "
                + self.o.manifest_object,
            )

        objects = [
            obj
            for obj in self.bucket.list(self.o.conf_prefix)
            if obj.endswith(".conf")
        ]
        if not objects:
            raise RejectedRelease(
                "legacy_mode_no_configs",
                "no *.conf object found under " + repr(self.o.conf_prefix),
            )

        configs: List[Tuple[str, str]] = []
        for obj in objects:
            configs.append((obj, self._bucket_get(obj).decode("utf-8")))

        resolved: Dict[str, str] = {}

        def resolve_cipher(basename: str) -> Optional[str]:
            candidates = [
                self.o.cert_prefix + basename + ".en",
                basename + ".en",
            ]
            for candidate in candidates:
                if self.bucket.exists(candidate):
                    resolved[basename] = candidate
                    return candidate
            return None

        manifest = manifest_mod.Manifest.legacy_from_configs(
            configs,
            self.o.default_kms_key,
            resolve_cipher,
            release_id="legacy-pending",
        )

        parts = ["conf:" + obj + ":" + sha256_hex(text.encode()) for obj, text in configs]
        for basename, obj in sorted(resolved.items()):
            parts.append("cert:" + obj + ":" + self._object_fingerprint(obj))
        manifest.release_id = "legacy-" + sha256_hex("\n".join(sorted(parts)).encode())[:16]
        return manifest

    def _object_fingerprint(self, obj: str) -> str:
        info = self.bucket.stat(obj)
        if info and info.get("md5"):
            return "md5:" + str(info["md5"])
        return "sha256:" + sha256_hex(self._bucket_get(obj))

    # ------------------------------------------------------------------
    # materialisation (the two planes)
    # ------------------------------------------------------------------
    def materialize(self, manifest: manifest_mod.Manifest) -> str:
        staging = os.path.join(
            self.releases_dir,
            ".staging-%d-%d" % (os.getpid(), int(time.time())),
        )
        shutil.rmtree(staging, ignore_errors=True)
        os.makedirs(os.path.join(staging, "conf", "teams"), exist_ok=True)
        os.makedirs(os.path.join(staging, "certs"), mode=0o755, exist_ok=True)
        os.makedirs(os.path.join(staging, "private"), mode=0o700, exist_ok=True)
        os.chmod(os.path.join(staging, "private"), 0o700)

        try:
            config_texts = self._config_plane(manifest, staging)
            self._cert_plane(manifest, staging)
            self._dependency_gate(config_texts, staging)
            self._write_release_metadata(manifest, staging)
            nginxctl.fsync_tree(staging)
        except Exception:
            shutil.rmtree(staging, ignore_errors=True)
            raise

        release_id = sanitize_release_id(manifest.release_id)
        final = os.path.join(self.releases_dir, release_id)
        if os.path.exists(final):
            shutil.rmtree(final, ignore_errors=True)
        os.rename(staging, final)
        self.log(
            "release_materialized",
            release_id=release_id,
            teams=len(manifest.teams),
            source=manifest.source,
        )
        return final

    def _config_plane(
        self, manifest: manifest_mod.Manifest, staging: str
    ) -> Dict[str, str]:
        """Plane A: download the nginx snippets (plain text, no decryption)."""
        config_texts: Dict[str, str] = {}
        conf_dir = os.path.join(staging, "conf", "teams")
        for team in manifest.team_list:
            try:
                raw = self._bucket_get(team.config_object)
            except bucket_mod.BucketError as exc:
                raise RejectedRelease(
                    "config_download_failed",
                    team.name + ": " + str(exc),
                ) from exc

            digest = sha256_hex(raw)
            if team.config_sha256 and team.config_sha256 != digest:
                raise RejectedRelease(
                    "config_checksum_mismatch",
                    team.name
                    + ": expected "
                    + str(team.config_sha256)
                    + " got "
                    + digest,
                )
            team.config_sha256 = digest

            target = os.path.join(conf_dir, team.config_file)
            with open(target, "wb") as fh:
                fh.write(raw)
                fh.flush()
                os.fsync(fh.fileno())
            os.chmod(target, 0o644)

            try:
                config_texts[team.config_file] = raw.decode("utf-8")
            except UnicodeDecodeError as exc:
                raise RejectedRelease(
                    "config_not_utf8", team.name + ": " + str(exc)
                ) from exc

            if not team.server_names:
                team.server_names = certcheck.parse_server_names(config_texts[team.config_file])
        return config_texts

    def _cert_plane(self, manifest: manifest_mod.Manifest, staging: str) -> None:
        """Plane B: download the ciphertext, decrypt it, validate it.

        The teams are processed in parallel because the KMS call is the
        bottleneck of the whole cycle (roughly half a second per object with
        the gcloud CLI back-end).  A failure in one team aborts the release
        but never leaves a partially written release behind: the staging
        directory is removed by materialize().
        """
        teams = manifest.team_list
        if not teams:
            return

        workers = max(1, min(self.o.parallelism, len(teams)))
        if workers == 1:
            for team in teams:
                self._cert_plane_one(team, staging)
            return

        with ThreadPoolExecutor(max_workers=workers) as pool:
            futures = [
                pool.submit(self._cert_plane_one, team, staging) for team in teams
            ]
            for future in futures:
                future.result()

    def _cert_plane_one(self, team: manifest_mod.TeamSpec, staging: str) -> None:
        certs_dir = os.path.join(staging, "certs")
        private_dir = os.path.join(staging, "private")

        spec = team.cert
        if spec is None:
            raise RejectedRelease(
                "certificate_spec_missing", "team " + team.name + " has no certificate"
            )
        kms_key = spec.kms_key or self.o.default_kms_key
        if not kms_key:
            raise RejectedRelease(
                "kms_key_missing",
                "team " + team.name + ": no kms_key in the manifest and no "
                "--default-kms-key configured",
            )

        cert_bytes = self._decrypt_object(spec.cert_object, kms_key, team.name)
        key_bytes = self._decrypt_object(spec.key_object, kms_key, team.name)

        if spec.cert_sha256 and spec.cert_sha256 != sha256_hex(cert_bytes):
            raise RejectedRelease("certificate_checksum_mismatch", "team " + team.name)
        if spec.key_sha256 and spec.key_sha256 != sha256_hex(key_bytes):
            raise RejectedRelease("private_key_checksum_mismatch", "team " + team.name)
        spec.cert_sha256 = sha256_hex(cert_bytes)
        spec.key_sha256 = sha256_hex(key_bytes)

        cert_path = os.path.join(certs_dir, spec.cert_file)
        key_path = os.path.join(private_dir, spec.key_file)
        self._write_file(cert_path, cert_bytes, 0o644)
        self._write_file(key_path, key_bytes, 0o600)

        self._validate_certificate(team, spec, cert_path, key_path)

    def _decrypt_object(self, obj: str, kms_key: str, team: str) -> bytes:
        try:
            ciphertext = self._bucket_get(obj)
        except bucket_mod.BucketError as exc:
            raise RejectedRelease(
                "ciphertext_download_failed", team + ": " + str(exc)
            ) from exc
        try:
            with self._counter_lock:
                self.counters["kms_decrypt_calls"] += 1
            plaintext = certdecrypt.decrypt_bytes(
                ciphertext,
                kms_key,
                self.decryptor,
                default_project=self.o.project,
            )
        except certdecrypt.DecryptError as exc:
            raise RejectedRelease("kms_decrypt_failed", team + ": " + str(exc)) from exc
        if not plaintext:
            raise RejectedRelease(
                "kms_decrypt_empty", team + ": " + obj + " decrypted to an empty file"
            )
        return plaintext

    @staticmethod
    def _write_file(path: str, data: bytes, mode: int) -> None:
        tmp = path + ".tmp"
        with open(tmp, "wb") as fh:
            fh.write(data)
            fh.flush()
            os.fsync(fh.fileno())
        os.chmod(tmp, mode)
        os.replace(tmp, path)

    def _validate_certificate(
        self,
        team: manifest_mod.TeamSpec,
        spec: manifest_mod.CertSpec,
        cert_path: str,
        key_path: str,
    ) -> None:
        """Gate 1 + Gate 2: the certificate must be usable on its own."""
        try:
            if not certcheck.cert_key_match(cert_path, key_path):
                raise RejectedRelease(
                    "cert_key_mismatch",
                    "team " + team.name + ": " + spec.cert_file + " does not match "
                    + spec.key_file,
                )
        except certcheck.CertCheckError as exc:
            raise RejectedRelease(
                "certificate_unparsable", "team " + team.name + ": " + str(exc)
            ) from exc

        try:
            if certcheck.cert_is_expired(cert_path):
                raise RejectedRelease(
                    "certificate_expired",
                    "team " + team.name + ": " + spec.cert_file + " expired on "
                    + certcheck.cert_not_after(cert_path).isoformat(),
                )
            days = certcheck.cert_expires_in_days(cert_path)
        except certcheck.CertCheckError as exc:
            raise RejectedRelease(
                "certificate_unparsable", "team " + team.name + ": " + str(exc)
            ) from exc

        if days < self.o.expire_warning_days:
            self.log(
                "certificate_expiring_soon",
                level="warning",
                team=team.name,
                cert=spec.cert_file,
                days_left=round(days, 1),
            )

        server_names = team.server_names or []
        if server_names:
            try:
                uncovered = certcheck.cert_covers_all(cert_path, server_names)
            except certcheck.CertCheckError as exc:
                raise RejectedRelease(
                    "certificate_unparsable", "team " + team.name + ": " + str(exc)
                ) from exc
            if uncovered:
                raise RejectedRelease(
                    "certificate_san_mismatch",
                    "team " + team.name + ": " + spec.cert_file + " does not cover "
                    + ", ".join(uncovered),
                )

    def _dependency_gate(
        self, config_texts: Dict[str, str], staging: str
    ) -> None:
        """Gate 3: every certificate referenced by the config must exist."""
        problems: List[str] = []
        for config_file, text in sorted(config_texts.items()):
            cert_paths, key_paths = certcheck.parse_cert_refs(text)
            for path in cert_paths:
                name = os.path.basename(path)
                if not os.path.exists(os.path.join(staging, "certs", name)):
                    problems.append(
                        config_file + " references missing certificate " + name
                    )
            for path in key_paths:
                name = os.path.basename(path)
                if not os.path.exists(os.path.join(staging, "private", name)):
                    problems.append(
                        config_file + " references missing private key " + name
                    )
        if problems:
            raise RejectedRelease("missing_certificate", "; ".join(problems))

    def _write_release_metadata(
        self, manifest: manifest_mod.Manifest, staging: str
    ) -> None:
        metadata = {
            "release_id": manifest.release_id,
            "created_at": manifest.created_at,
            "materialized_at": utc_now(),
            "source": manifest.source,
            "teams": manifest.to_dict()["teams"],
        }
        path = os.path.join(staging, "RELEASE.json")
        with open(path, "w", encoding="utf-8") as fh:
            json.dump(metadata, fh, indent=2, default=str)
            fh.write("\n")

    # ------------------------------------------------------------------
    # runtime links
    # ------------------------------------------------------------------
    def _link_targets(self) -> Dict[str, str]:
        current = os.path.join(self.state_dir, "current")
        return {
            self.teams_conf_dir: os.path.join(current, "conf", "teams"),
            self.certs_dir: os.path.join(current, "certs"),
            self.keys_dir: os.path.join(current, "private"),
        }

    def ensure_runtime_links(self) -> None:
        """Make sure the three runtime paths point into the release store."""
        for path, target in self._link_targets().items():
            if os.path.islink(path):
                continue
            if os.path.exists(path):
                if not self.o.adopt_runtime_paths:
                    raise RuntimeError(
                        path
                        + " exists and is not a symlink; run with "
                        "--adopt-runtime-paths once to migrate it"
                    )
                self._adopt_runtime_path(path, target)
                continue
            os.makedirs(os.path.dirname(path) or "/", exist_ok=True)
            nginxctl.atomic_symlink(path, target)
            self.created_links.append(path)
            self.log("runtime_link_created", path=path, target=target)

    def _adopt_runtime_path(self, path: str, target: str) -> None:
        """Move the existing content into a baseline release, then symlink."""
        baseline = os.path.join(
            self.releases_dir, "baseline-" + datetime.now(timezone.utc).strftime("%Y%m%d%H%M%S")
        )
        mapping = {
            self.teams_conf_dir: os.path.join(baseline, "conf", "teams"),
            self.certs_dir: os.path.join(baseline, "certs"),
            self.keys_dir: os.path.join(baseline, "private"),
        }
        destination = mapping.get(path)
        if destination is None:
            raise RuntimeError("cannot adopt " + path)
        os.makedirs(destination, exist_ok=True)
        for name in os.listdir(path):
            source = os.path.join(path, name)
            if not os.path.isfile(source):
                continue
            shutil.move(source, os.path.join(destination, name))
        if path == self.keys_dir:
            os.chmod(destination, 0o700)
            for name in os.listdir(destination):
                os.chmod(os.path.join(destination, name), 0o600)
        shutil.rmtree(path, ignore_errors=True)
        nginxctl.atomic_symlink(path, target)
        self.log("runtime_path_adopted", path=path, baseline=baseline)

    # ------------------------------------------------------------------
    # commit
    # ------------------------------------------------------------------
    def commit(
        self,
        release_dir: str,
        manifest: manifest_mod.Manifest,
        state: Dict[str, object],
    ) -> None:
        """Gate 4 + Gate 5: swap, test, reload, record."""
        self.ensure_runtime_links()

        release_name = os.path.basename(release_dir)
        target = os.path.join("releases", release_name)
        previous = nginxctl.readlink_target(self.current_link)

        nginxctl.atomic_symlink(self.current_link, target)
        self.log("release_link_switched", release_id=release_name, target=target)

        ok, output = self.nginx.test()
        if not ok:
            self._restore_current(previous)
            self.log(
                "release_rejected",
                level="error",
                reason="nginx_test_failed",
                release_id=release_name,
                nginx_output=output[-4000:],
            )
            raise RejectedRelease("nginx_test_failed", output[-2000:])

        if self.o.dry_run:
            self._restore_current(previous, remove_created=previous is None)
            self.log(
                "release_dry_run_ok",
                release_id=release_name,
                teams=len(manifest.teams),
                nginx_output=output[-1000:],
            )
            return

        if not self.o.skip_reload:
            ok, output = self.nginx.reload()
            if not ok:
                self.log(
                    "release_rejected",
                    level="error",
                    reason="nginx_reload_failed",
                    release_id=release_name,
                    nginx_output=output[-4000:],
                )
                raise RejectedRelease("nginx_reload_failed", output[-2000:])
            self.counters["reloads"] += 1

        new_state = {
            "release_id": manifest.release_id,
            "release_dir": release_dir,
            "applied_at": utc_now(),
            "applied_at_ts": int(time.time()),
            "source": manifest.source,
            "teams": len(manifest.teams),
        }
        self.save_state(new_state)
        self.last_success_ts = int(time.time())
        self.last_error = None
        self.counters["consecutive_failures"] = 0
        self.log(
            "release_applied",
            release_id=manifest.release_id,
            teams=len(manifest.teams),
            source=manifest.source,
        )

    def _restore_current(
        self, previous: Optional[str], remove_created: bool = False
    ) -> None:
        """Put the "current" symlink back where it was.

        remove_created is used by --dry-run on a fresh instance: the runtime
        links we created during the cycle would dangle once "current" is
        removed again, so they are removed as well.
        """
        if previous:
            nginxctl.atomic_symlink(self.current_link, previous)
            return
        try:
            os.remove(self.current_link)
        except OSError:
            pass
        if remove_created:
            for link in self.created_links:
                try:
                    os.remove(link)
                except OSError:
                    pass
            self.created_links = []

    # ------------------------------------------------------------------
    # housekeeping
    # ------------------------------------------------------------------
    def cleanup(self) -> None:
        try:
            entries = [
                name
                for name in os.listdir(self.releases_dir)
                if not name.startswith(".staging-")
                and os.path.isdir(os.path.join(self.releases_dir, name))
            ]
        except OSError:
            return
        current = os.path.basename(self.current_link)
        current_target = nginxctl.readlink_target(self.current_link)
        current_name = os.path.basename(current_target) if current_target else current

        def sort_key(name: str) -> float:
            try:
                return os.path.getmtime(os.path.join(self.releases_dir, name))
            except OSError:
                return 0.0

        entries.sort(key=sort_key, reverse=True)
        keep = self.o.keep_releases
        for index, name in enumerate(entries):
            if name == current_name:
                continue
            if index < keep:
                continue
            path = os.path.join(self.releases_dir, name)
            shutil.rmtree(path, ignore_errors=True)
            self.log("release_pruned", release=name)

    # ------------------------------------------------------------------
    # main loop
    # ------------------------------------------------------------------
    def run_once(self) -> bool:
        self._ensure_dirs()
        handle = self._lock()
        if handle is None:
            self.log("another_agent_instance_is_running", level="warning")
            return False

        started = time.time()
        state = self.load_state()
        try:
            try:
                manifest = self.fetch_manifest()
            except RejectedRelease as exc:
                self._record_failure(exc.reason, exc.detail)
                return False
            except Exception as exc:  # noqa: BLE001
                self._record_failure("manifest_fetch_failed", str(exc))
                return False

            if (
                manifest.release_id == state.get("release_id")
                and not self.o.force
                and not self.o.dry_run
            ):
                self.log(
                    "release_unchanged",
                    release_id=manifest.release_id,
                    source=manifest.source,
                )
                self.last_success_ts = int(time.time())
                self.last_error = None
                self.counters["consecutive_failures"] = 0
                self.write_metrics(state)
                return True

            try:
                release_dir = self.materialize(manifest)
            except RejectedRelease as exc:
                self._record_failure(exc.reason, exc.detail, manifest.release_id)
                return False
            except Exception as exc:  # noqa: BLE001
                self._record_failure("materialize_failed", str(exc), manifest.release_id)
                return False

            try:
                self.commit(release_dir, manifest, state)
            except RejectedRelease as exc:
                self._record_failure(exc.reason, exc.detail, manifest.release_id)
                return False
            except Exception as exc:  # noqa: BLE001
                self._record_failure("commit_failed", str(exc), manifest.release_id)
                return False

            self.cleanup()
            self.write_metrics(self.load_state())
            self.log(
                "cycle_completed",
                duration_ms=int((time.time() - started) * 1000),
            )
            return True
        finally:
            try:
                fcntl.flock(handle.fileno(), fcntl.LOCK_UN)
            finally:
                handle.close()

    def _record_failure(
        self, reason: str, detail: str = "", release_id: Optional[str] = None
    ) -> None:
        self.counters["consecutive_failures"] += 1
        self.last_error = reason + (": " + detail if detail else "")
        self.log(
            "release_rejected",
            level="error",
            reason=reason,
            detail=detail[:2000],
            release_id=release_id,
            consecutive_failures=self.counters["consecutive_failures"],
        )
        self.write_metrics(self.load_state())

    def run(self) -> int:
        self.log(
            "agent_started",
            bucket=self.o.bucket,
            interval=self.o.interval,
            kms_backend=self.o.kms_backend,
            state_dir=self.state_dir,
            dry_run=self.o.dry_run,
        )
        if self.o.once:
            return 0 if self.run_once() else 1

        while not self.stop_requested:
            try:
                self.run_once()
            except Exception as exc:  # noqa: BLE001 - never die on a bad cycle
                self.log("cycle_crashed", level="error", error=str(exc))
            if self.stop_requested:
                break
            sleep_for = self.o.interval
            slept = 0.0
            while slept < sleep_for and not self.stop_requested:
                time.sleep(min(5.0, sleep_for - slept))
                slept += 5.0
        self.log("agent_stopped")
        return 0


# ----------------------------------------------------------------------
# CLI
# ----------------------------------------------------------------------
def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="nginx-dynamic-agent",
        description="Keep nginx in sync with a release published in a GCS bucket.",
    )
    parser.add_argument("--bucket", required=True, help="gs://bucket or a local dir")
    parser.add_argument(
        "--bucket-backend",
        default="gcs-cli",
        choices=["gcs-cli", "gcs-lib", "file"],
    )
    parser.add_argument("--manifest-object", default="release-manifest.json")
    parser.add_argument("--conf-prefix", default="conf/")
    parser.add_argument("--cert-prefix", default="certs/")
    parser.add_argument("--interval", type=int, default=300, help="poll interval (s)")
    parser.add_argument("--once", action="store_true", help="run a single cycle")
    parser.add_argument("--force", action="store_true", help="apply even if unchanged")
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="validate the candidate release (nginx -t) but leave the live release untouched",
    )
    parser.add_argument(
        "--skip-reload", action="store_true", help="switch the symlink but do not reload"
    )
    parser.add_argument(
        "--adopt-runtime-paths",
        action="store_true",
        help="migrate existing runtime directories into a baseline release",
    )
    parser.add_argument("--state-dir", default="/var/lib/nginx-dynamic")
    parser.add_argument("--teams-conf-dir", default="/etc/nginx/conf.d/teams")
    parser.add_argument("--certs-dir", default="/etc/pki/tls/certs")
    parser.add_argument("--keys-dir", default="/etc/pki/tls/private")
    parser.add_argument("--nginx-conf", default="/etc/nginx/nginx.conf")
    parser.add_argument("--nginx-bin", default="nginx")
    parser.add_argument("--nginx-prefix", default="")
    parser.add_argument("--nginx-timeout", type=int, default=60)
    parser.add_argument(
        "--reload-cmd",
        default="",
        help="explicit reload command (split on spaces), e.g. 'systemctl reload nginx'",
    )
    parser.add_argument("--kms-backend", default="gcloud", choices=["gcloud", "kmsapi", "plain"])
    parser.add_argument("--default-kms-key", default="")
    parser.add_argument("--project", default="")
    parser.add_argument(
        "--allow-plaintext-backend",
        action="store_true",
        help="allow the local-test plaintext KMS back-end (never use in production)",
    )
    parser.add_argument("--keep-releases", type=int, default=3)
    parser.add_argument(
        "--parallelism",
        type=int,
        default=8,
        help="how many teams to decrypt in parallel (the KMS call is the bottleneck)",
    )
    parser.add_argument("--expire-warning-days", type=int, default=14)
    parser.add_argument("--http-timeout", type=int, default=60)
    parser.add_argument("--log-level", default="info", choices=list(LEVELS))
    parser.add_argument("--log-file", default="")
    parser.add_argument(
        "--runtime-root",
        default="",
        help="prefix every filesystem path (used by the local end to end test)",
    )
    return parser


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = build_parser()
    opts = parser.parse_args(argv)

    if opts.reload_cmd:
        opts.reload_cmd = opts.reload_cmd.split()
    if opts.kms_backend == "plain" and not opts.allow_plaintext_backend:
        parser.error(
            "--kms-backend plain requires --allow-plaintext-backend "
            "(it is only meant for the local test)"
        )

    agent = Agent(opts)

    def handle_signal(signum, _frame):
        agent.stop_requested = True
        agent.log("signal_received", signal=int(signum))

    signal.signal(signal.SIGTERM, handle_signal)
    signal.signal(signal.SIGINT, handle_signal)

    try:
        return agent.run()
    finally:
        agent.logger.close()


if __name__ == "__main__":
    sys.exit(main())
