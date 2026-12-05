#!/usr/bin/env python3
"""Bucket access abstraction.

Three interchangeable back-ends:

gcs-cli   gcloud storage / gsutil (default, no python dependencies)
gcs-lib   google-cloud-storage (no process spawns, exposes object metadata)
file      a local directory that mimics a bucket (used by the local e2e test)

Only read operations are implemented.  The agent is a *consumer*: it never
writes to the bucket, so a compromised instance cannot publish a release.
"""

from __future__ import annotations

import base64
import binascii
import hashlib
import os
import shutil
import subprocess
import tempfile
from typing import Dict, List, Optional


class BucketError(RuntimeError):
    """Raised when an object could not be read or listed."""


class BucketClient:
    """Read-only view over a GCS bucket (or a local directory)."""

    def __init__(self, bucket: str, backend: str = "gcs-cli", timeout: int = 60):
        self.bucket = bucket
        self.backend = backend
        self.timeout = timeout
        if backend == "gcs-lib":
            try:
                from google.cloud import storage  # type: ignore
            except ImportError as exc:  # pragma: no cover - depends on env
                raise BucketError(
                    "google-cloud-storage is not installed; "
                    "use --bucket-backend gcs-cli or install agent/requirements.txt"
                ) from exc
            self._storage = storage
            self._client = storage.Client()
            self._bucket_obj = self._client.bucket(bucket)
        elif backend == "gcs-cli":
            self._gcloud = shutil.which("gcloud")
            self._gsutil = shutil.which("gsutil")
            if not self._gcloud and not self._gsutil:
                raise BucketError(
                    "neither gcloud nor gsutil found; cannot read from " + bucket
                )
        elif backend == "file":
            self._root = bucket
        else:
            raise BucketError("unknown bucket backend: " + repr(backend))

    # -- helpers ----------------------------------------------------------
    def _gcs_uri(self, obj: str) -> str:
        return "gs://" + self.bucket + "/" + obj.lstrip("/")

    # -- public API -------------------------------------------------------
    def get_bytes(self, obj: str) -> bytes:
        """Read an object fully into memory."""
        if self.backend == "file":
            path = os.path.join(self._root, obj)
            try:
                with open(path, "rb") as fh:
                    return fh.read()
            except OSError as exc:
                raise BucketError("cannot read " + path + ": " + str(exc)) from exc

        if self.backend == "gcs-lib":
            blob = self._bucket_obj.blob(obj)
            try:
                data = blob.download_as_bytes(timeout=self.timeout)
            except Exception as exc:  # noqa: BLE001 - surfaced as BucketError
                raise BucketError(
                    "cannot download " + self._gcs_uri(obj) + ": " + str(exc)
                ) from exc
            return data

        tmpdir = tempfile.mkdtemp(prefix="ngxobj-")
        dest = os.path.join(tmpdir, "object")
        try:
            self._cli_copy(obj, dest)
            with open(dest, "rb") as fh:
                return fh.read()
        finally:
            shutil.rmtree(tmpdir, ignore_errors=True)

    def get_to_file(self, obj: str, dest: str) -> int:
        """Download an object to a local file; returns the byte count."""
        if self.backend == "file":
            src = os.path.join(self._root, obj)
            try:
                shutil.copyfile(src, dest)
            except OSError as exc:
                raise BucketError("cannot copy " + src + ": " + str(exc)) from exc
            return os.path.getsize(dest)

        if self.backend == "gcs-lib":
            blob = self._bucket_obj.blob(obj)
            try:
                blob.download_to_filename(dest, timeout=self.timeout)
            except Exception as exc:  # noqa: BLE001 - surfaced as BucketError
                raise BucketError(
                    "cannot download " + self._gcs_uri(obj) + ": " + str(exc)
                ) from exc
            return os.path.getsize(dest)

        self._cli_copy(obj, dest)
        return os.path.getsize(dest)

    def list(self, prefix: str = "") -> List[str]:
        """List object names under a prefix (sorted)."""
        if self.backend == "file":
            root = os.path.join(self._root, prefix) if prefix else self._root
            found: List[str] = []
            for dirpath, _dirnames, filenames in os.walk(root):
                for filename in filenames:
                    full = os.path.join(dirpath, filename)
                    rel = os.path.relpath(full, self._root)
                    found.append(rel.replace(os.sep, "/"))
            return sorted(found)

        if self.backend == "gcs-lib":
            names: List[str] = []
            for blob in self._client.list_blobs(
                self._bucket_obj, prefix=prefix, timeout=self.timeout
            ):
                names.append(blob.name)
            return sorted(names)

        cmd = self._cli_list_cmd(prefix)
        try:
            proc = subprocess.run(
                cmd,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                timeout=self.timeout,
            )
        except FileNotFoundError as exc:
            raise BucketError("cannot list objects: " + str(exc)) from exc
        except subprocess.TimeoutExpired as exc:
            raise BucketError("listing objects timed out") from exc
        if proc.returncode != 0:
            err = (proc.stderr or b"").decode("utf-8", "replace").strip()
            raise BucketError("cannot list objects: " + err)

        out: List[str] = []
        marker = "gs://" + self.bucket + "/"
        for line in (proc.stdout or b"").decode("utf-8", "replace").splitlines():
            line = line.strip()
            if not line:
                continue
            if line.startswith(marker):
                line = line[len(marker) :]
            out.append(line)
        return sorted(out)

    def exists(self, obj: str) -> bool:
        try:
            self.get_bytes(obj)
            return True
        except BucketError:
            return False

    def stat(self, obj: str) -> Optional[Dict[str, object]]:
        """Best effort object metadata.

        Returns a dict with "size" and (when available) "md5" / "updated",
        or None when the object does not exist.  The md5 is the hex encoded
        GCS MD5 hash, which is what the legacy release id is built from.
        """
        if self.backend == "file":
            path = os.path.join(self._root, obj)
            if not os.path.exists(path):
                return None
            info = os.stat(path)
            md5 = hashlib.md5()
            with open(path, "rb") as fh:
                for chunk in iter(lambda: fh.read(65536), b""):
                    md5.update(chunk)
            return {
                "size": info.st_size,
                "md5": md5.hexdigest(),
                "updated": int(info.st_mtime),
            }

        if self.backend == "gcs-lib":
            blob = self._bucket_obj.blob(obj)
            try:
                blob.reload(timeout=self.timeout)
            except Exception:  # noqa: BLE001 - object probably does not exist
                return None
            md5_hex = None
            if getattr(blob, "md5_hash", None):
                try:
                    md5_hex = binascii.hexlify(base64.b64decode(blob.md5_hash)).decode()
                except (binascii.Error, ValueError):
                    md5_hex = None
            updated = None
            if getattr(blob, "updated", None):
                updated = int(blob.updated.timestamp())
            return {"size": blob.size, "md5": md5_hex, "updated": updated}

        # gcs-cli: ask for the long listing which contains the MD5
        cmd = [self._gcloud or self._gsutil]
        if self._gcloud:
            cmd += ["storage", "ls", "--long", self._gcs_uri(obj)]
        else:
            cmd += ["ls", "-L", self._gcs_uri(obj)]
        try:
            proc = subprocess.run(
                cmd,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                timeout=self.timeout,
            )
        except (FileNotFoundError, subprocess.SubprocessError):
            return None
        if proc.returncode != 0:
            return None
        text = (proc.stdout or b"").decode("utf-8", "replace")
        return _parse_long_listing(text)

    # -- CLI helpers ------------------------------------------------------
    def _cli_copy(self, obj: str, dest: str) -> None:
        uri = self._gcs_uri(obj)
        if self._gcloud:
            cmd = [self._gcloud, "storage", "cp", uri, dest, "--quiet"]
        else:
            cmd = [self._gsutil, "cp", uri, dest, "-q"]
        try:
            proc = subprocess.run(
                cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=self.timeout
            )
        except FileNotFoundError as exc:
            raise BucketError("cannot run " + cmd[0] + ": " + str(exc)) from exc
        except subprocess.TimeoutExpired as exc:
            raise BucketError("download of " + uri + " timed out") from exc
        if proc.returncode != 0:
            err = (proc.stderr or b"").decode("utf-8", "replace").strip()
            raise BucketError("cannot download " + uri + ": " + err)

    def _cli_list_cmd(self, prefix: str) -> List[str]:
        uri = "gs://" + self.bucket + "/" + prefix.lstrip("/")
        if self._gcloud:
            return [self._gcloud, "storage", "ls", uri]
        return [self._gsutil, "ls", uri]


def _parse_long_listing(text: str) -> Optional[Dict[str, object]]:
    """Parse the output of "gcloud storage ls --long" / "gsutil ls -L"."""
    result: Dict[str, object] = {}
    for line in text.splitlines():
        stripped = line.strip()
        if not stripped:
            continue
        if stripped.lower().startswith("content-length:"):
            try:
                result["size"] = int(stripped.split(":", 1)[1].strip())
            except ValueError:
                pass
        elif stripped.lower().startswith("md5:"):
            value = stripped.split(":", 1)[1].strip()
            try:
                result["md5"] = binascii.hexlify(
                    base64.b64decode(value)
                ).decode()
            except (binascii.Error, ValueError):
                pass
    if not result:
        return None
    return result


def parse_bucket_uri(uri: str) -> str:
    """Accept both "gs://bucket" and a bare "bucket"."""
    uri = (uri or "").strip()
    if uri.startswith("gs://"):
        uri = uri[len("gs://") :]
    return uri.strip("/")
