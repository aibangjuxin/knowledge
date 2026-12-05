#!/usr/bin/env python3
"""nginx control plane: atomic symlink swap, config test, reload, rollback.

The agent never mutates the live configuration directly.  Everything goes
through this module so that there is exactly ONE writer:

    1. build a candidate release directory (immutable once complete)
    2. point the "current" symlink at it        (atomic rename)
    3. run "nginx -t"                           (candidate is what nginx sees)
    4. on failure -> point the symlink back     (rollback, nginx untouched)
    5. on success -> "nginx -s reload"
"""

from __future__ import annotations

import errno
import os
import shutil
import subprocess
import time
from typing import List, Optional, Tuple


class NginxError(RuntimeError):
    """Raised when nginx could not be tested or reloaded."""


def atomic_symlink(link_path: str, target: str) -> None:
    """Point link_path at target using a single rename(2).

    rename(2) over an existing symlink replaces the symlink itself (not its
    target), so readers either see the old target or the new one -- never a
    missing path.
    """
    directory = os.path.dirname(link_path) or "."
    os.makedirs(directory, exist_ok=True)
    tmp_path = os.path.join(
        directory, "." + os.path.basename(link_path) + ".tmp." + str(os.getpid())
    )
    if os.path.islink(tmp_path) or os.path.exists(tmp_path):
        os.remove(tmp_path)
    os.symlink(target, tmp_path)
    try:
        os.replace(tmp_path, link_path)
    except OSError:
        if os.path.islink(tmp_path):
            os.remove(tmp_path)
        raise
    _fsync_dir(directory)


def _fsync_dir(directory: str) -> None:
    try:
        fd = os.open(directory, os.O_RDONLY)
    except OSError:
        return
    try:
        os.fsync(fd)
    except OSError:
        pass
    finally:
        os.close(fd)


def fsync_tree(path: str) -> None:
    """fsync every regular file below path (and the directories)."""
    for dirpath, _dirnames, filenames in os.walk(path):
        for filename in filenames:
            full = os.path.join(dirpath, filename)
            try:
                fd = os.open(full, os.O_RDONLY)
            except OSError:
                continue
            try:
                os.fsync(fd)
            finally:
                os.close(fd)
        _fsync_dir(dirpath)


def readlink_target(link_path: str) -> Optional[str]:
    """Return the raw target of a symlink, or None when it is not a symlink."""
    try:
        return os.readlink(link_path)
    except OSError:
        return None


class NginxController:
    """Thin wrapper around the nginx binary."""

    def __init__(
        self,
        nginx_bin: str = "nginx",
        conf: str = "/etc/nginx/nginx.conf",
        prefix: Optional[str] = None,
        reload_cmd: Optional[List[str]] = None,
        timeout: int = 60,
    ):
        self.nginx_bin = nginx_bin
        self.conf = conf
        self.prefix = prefix
        self.reload_cmd = reload_cmd
        self.timeout = timeout

    # -- helpers ----------------------------------------------------------
    def _base_cmd(self) -> List[str]:
        cmd = [self.nginx_bin]
        if self.prefix:
            cmd += ["-p", self.prefix]
        cmd += ["-c", self.conf]
        return cmd

    def _run(self, cmd: List[str]) -> Tuple[bool, str]:
        try:
            proc = subprocess.run(
                cmd,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                timeout=self.timeout,
            )
        except FileNotFoundError as exc:
            raise NginxError(
                self.nginx_bin + " not found; cannot manage nginx: " + str(exc)
            ) from exc
        except subprocess.TimeoutExpired as exc:
            raise NginxError(" ".join(cmd) + " timed out") from exc
        out = (proc.stdout or b"").decode("utf-8", "replace")
        err = (proc.stderr or b"").decode("utf-8", "replace")
        return proc.returncode == 0, (out + err).strip()

    # -- public API -------------------------------------------------------
    def test(self) -> Tuple[bool, str]:
        """Run "nginx -t".  Returns (ok, combined_output)."""
        return self._run(self._base_cmd() + ["-t"])

    def reload(self) -> Tuple[bool, str]:
        """Gracefully reload nginx.

        Preference order:
          1. an explicit --reload-cmd
          2. systemctl reload nginx   (systemd images)
          3. nginx -s reload          (raw binary)
        """
        if self.reload_cmd:
            return self._run(list(self.reload_cmd))

        if shutil.which("systemctl") and self._systemd_nginx_available():
            ok, out = self._run(["systemctl", "reload", "nginx"])
            if ok:
                return True, out
            # fall through to the binary based reload

        return self._run(self._base_cmd() + ["-s", "reload"])

    def is_running(self) -> bool:
        """Best effort check whether nginx master is alive."""
        if shutil.which("systemctl"):
            try:
                proc = subprocess.run(
                    ["systemctl", "is-active", "--quiet", "nginx"],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    timeout=15,
                )
                if proc.returncode == 0:
                    return True
            except (OSError, subprocess.SubprocessError):
                pass
        try:
            proc = subprocess.run(
                self._base_cmd() + ["-t"],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=self.timeout,
            )
            # nginx -t also succeeds when nginx is not running, so this is
            # only a weak signal; callers treat "not running" as "not fatal".
            return proc.returncode == 0
        except (OSError, subprocess.SubprocessError):
            return False

    @staticmethod
    def _systemd_nginx_available() -> bool:
        try:
            proc = subprocess.run(
                ["systemctl", "list-unit-files", "nginx.service", "--no-legend"],
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                timeout=15,
            )
        except (OSError, subprocess.SubprocessError):
            return False
        return proc.returncode == 0 and b"nginx.service" in (proc.stdout or b"")


def remove_tree(path: str) -> None:
    """rm -rf with a retry for the classic "directory not empty" race."""
    for attempt in range(3):
        try:
            shutil.rmtree(path)
            return
        except FileNotFoundError:
            return
        except OSError as exc:
            if exc.errno != errno.ENOTEMPTY:
                raise
            time.sleep(0.1 * (attempt + 1))
    shutil.rmtree(path, ignore_errors=True)
