#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Token 刷新器：用现有凭据换取新 Token，并原子写入本地状态文件。

设计要点（详见同目录 README.md）：
  1. 幂等：cron 每次都跑，脚本内部判断"是否该刷新"，不该刷新直接 no-op；
  2. 双保险：既看"距上次刷新是否满 10 天"，也看"距 token 过期是否进入安全窗口"；
  3. 自愈：refresh_token 失效（401）时自动回落到 bootstrap（用户名/密码换 token）；
  4. 原子落盘：临时文件 -> chmod 600 -> fsync -> rename，避免半截文件；
  5. 并发互斥：flock 文件锁，macOS / Linux 通用；
  6. 不泄密：日志只打 token 指纹（sha256 前 8 位），不打印明文。

依赖：仅 Python 3.8+ 标准库，无第三方包。

用法：
    python3 refresh_token.py                 # 按状态自动判断是否刷新
    python3 refresh_token.py --force         # 强制刷新
    python3 refresh_token.py --status        # 只看当前状态
    python3 refresh_token.py --env .env.prod # 指定环境
"""

from __future__ import annotations

import argparse
import base64
import fcntl
import hashlib
import json
import os
import random
import re
import shutil
import sys
import tempfile
import time
import urllib.error
import urllib.request
from typing import Any, Dict, Optional, Tuple

# --------------------------------------------------------------------------- #
# 默认配置（均可用环境变量或 .env 覆盖）
# --------------------------------------------------------------------------- #

DEFAULT_REFRESH_INTERVAL = 10 * 24 * 3600   # 10 天
DEFAULT_SKEW = 300                          # 到期前 5 分钟就当作"需要刷新"
DEFAULT_TIMEOUT = 15                        # 单次 HTTP 超时（秒）
DEFAULT_MAX_RETRIES = 3                     # 仅对可重试错误退避重试
DEFAULT_RETRY_BASE_DELAY = 2.0              # 指数退避基数（秒）

TOKEN_FIELDS = ("access_token", "token", "jwt", "id_token")
REFRESH_TOKEN_FIELDS = ("refresh_token", "refreshToken")
EXPIRES_IN_FIELDS = ("expires_in", "expiresIn", "expire_seconds", "ttl")


class TokenError(Exception):
    """不可重试的业务错误（凭据无效、响应格式不对等）。"""


class TransientError(Exception):
    """可重试的临时错误（网络抖动、5xx、429）。"""


# --------------------------------------------------------------------------- #
# 小工具
# --------------------------------------------------------------------------- #

def log(msg: str, level: str = "INFO") -> None:
    ts = time.strftime("%Y-%m-%d %H:%M:%S")
    print(f"[{ts}] [{level:<5}] {msg}", flush=True)


def fingerprint(token: str) -> str:
    """token 指纹：只暴露 8 位哈希，足够判断"是不是同一个 token"。"""
    if not token:
        return "<empty>"
    return hashlib.sha256(token.encode()).hexdigest()[:8]


def load_dotenv(path: str) -> None:
    """极简 .env 解析：只覆盖尚未在环境里显式设置的变量。"""
    if not os.path.isfile(path):
        return
    with open(path, "r", encoding="utf-8") as fh:
        for raw in fh:
            line = raw.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, _, value = line.partition("=")
            key = key.strip()
            value = value.strip().strip('"').strip("'")
            if key and key not in os.environ:
                os.environ[key] = value


def decode_jwt_exp(token: str) -> Optional[int]:
    """从 JWT payload 里读 exp（不校验签名，只用于判断到期时间）。"""
    parts = token.split(".")
    if len(parts) < 2:
        return None
    payload = parts[1]
    payload += "=" * (-len(payload) % 4)
    try:
        data = json.loads(base64.urlsafe_b64decode(payload.encode()))
    except Exception:
        return None
    exp = data.get("exp")
    return int(exp) if isinstance(exp, (int, float)) else None


def pick(body: Dict[str, Any], names) -> Optional[Any]:
    for name in names:
        if name in body and body[name] not in (None, ""):
            return body[name]
    return None


def atomic_write_json(path: str, data: Dict[str, Any], mode: int = 0o600) -> None:
    """原子写：临时文件 -> chmod -> fsync -> rename -> fsync(dir)。"""
    directory = os.path.dirname(os.path.abspath(path))
    os.makedirs(directory, exist_ok=True, mode=0o700)
    try:
        os.chmod(directory, 0o700)
    except OSError:
        pass

    fd, tmp = tempfile.mkstemp(dir=directory, prefix=".token-", suffix=".tmp")
    try:
        os.fchmod(fd, mode)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(data, fh, ensure_ascii=False, indent=2)
            fh.write("\n")
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp, path)          # 同目录 rename，原子替换
        dir_fd = os.open(directory, os.O_RDONLY)
        try:
            os.fsync(dir_fd)
        finally:
            os.close(dir_fd)
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


# --------------------------------------------------------------------------- #
# 状态存取
# --------------------------------------------------------------------------- #

class State:
    """本地状态：token 本体 + 时间戳 + 代次（generation）。"""

    def __init__(self, path: str):
        self.path = path
        self.data: Dict[str, Any] = {}

    def load(self) -> Optional[Dict[str, Any]]:
        if not os.path.isfile(self.path):
            return None
        try:
            with open(self.path, "r", encoding="utf-8") as fh:
                self.data = json.load(fh)
            return self.data
        except (json.JSONDecodeError, OSError) as exc:
            log(f"状态文件损坏，视为无状态: {exc}", "WARN")
            return None

    def save(self, data: Dict[str, Any]) -> None:
        # 保留上一代，误刷新后可回滚
        if os.path.isfile(self.path):
            try:
                shutil.copy2(self.path, self.path + ".bak")
                os.chmod(self.path + ".bak", 0o600)
            except OSError:
                pass
        atomic_write_json(self.path, data)
        self.data = data

    # --- 派生字段 ------------------------------------------------------- #

    @property
    def access_token(self) -> str:
        return self.data.get("access_token", "") or ""

    @property
    def refresh_token(self) -> str:
        return self.data.get("refresh_token", "") or ""

    @property
    def expires_at(self) -> Optional[int]:
        exp = self.data.get("expires_at")
        if isinstance(exp, (int, float)):
            return int(exp)
        return decode_jwt_exp(self.access_token)

    @property
    def last_refresh_at(self) -> int:
        return int(self.data.get("last_refresh_at", 0) or 0)

    @property
    def generation(self) -> int:
        return int(self.data.get("generation", 0) or 0)


# --------------------------------------------------------------------------- #
# 与 token 服务端交互
# --------------------------------------------------------------------------- #

class TokenClient:
    def __init__(self, cfg: Dict[str, Any]):
        self.url = cfg.get("token_url", "")
        self.timeout = int(cfg.get("timeout", DEFAULT_TIMEOUT))
        self.verify_ssl = str(cfg.get("verify_ssl", "true")).lower() != "false"
        self.token_header = cfg.get("token_header", "Authorization")
        self.token_prefix = cfg.get("token_prefix", "Bearer")
        self.extra_headers = json.loads(cfg.get("extra_headers", "{}") or "{}")

    def _post(self, payload: Dict[str, Any], headers: Dict[str, str]) -> Dict[str, Any]:
        data = json.dumps(payload).encode("utf-8")
        req = urllib.request.Request(self.url, data=data, method="POST")
        req.add_header("Content-Type", "application/json")
        req.add_header("Accept", "application/json")
        for key, value in {**self.extra_headers, **headers}.items():
            req.add_header(key, value)

        ctx = None
        if not self.verify_ssl:
            import ssl
            ctx = ssl.create_default_context()
            ctx.check_hostname = False
            ctx.verify_mode = ssl.CERT_NONE

        try:
            with urllib.request.urlopen(req, timeout=self.timeout, context=ctx) as resp:
                raw = resp.read().decode("utf-8", "replace")
        except urllib.error.HTTPError as exc:
            detail = exc.read().decode("utf-8", "replace")[:300]
            if exc.code in (429, 500, 502, 503, 504):
                raise TransientError(f"HTTP {exc.code}: {detail}") from exc
            raise TokenError(f"HTTP {exc.code}: {detail}") from exc
        except urllib.error.URLError as exc:
            raise TransientError(f"网络错误: {exc.reason}") from exc
        except TimeoutError as exc:
            raise TransientError(f"请求超时: {exc}") from exc

        try:
            body = json.loads(raw)
        except json.JSONDecodeError as exc:
            raise TokenError(f"响应不是合法 JSON: {raw[:200]}") from exc
        if not isinstance(body, dict):
            raise TokenError("响应 JSON 不是对象")
        return body

    # --- 两种换取方式 ---------------------------------------------------- #

    def refresh(self, refresh_token: str) -> Dict[str, Any]:
        """用现有 refresh_token 换新 token（主路径）。"""
        payload = {"grant_type": "refresh_token", "refresh_token": refresh_token}
        for extra in ("client_id", "client_secret", "scope"):
            value = self.cfg_get(extra)
            if value:
                payload[extra] = value
        return self._post(payload, {})

    def bootstrap(self) -> Dict[str, Any]:
        """用长期凭据（用户名/密码 或 client_id/secret）换第一个 token（兜底路径）。"""
        payload: Dict[str, Any] = {}
        if self.cfg_get("client_id"):
            payload = {
                "grant_type": "client_credentials",
                "client_id": self.cfg_get("client_id"),
                "client_secret": self.cfg_get("client_secret", ""),
            }
        else:
            payload = {
                "grant_type": "password",
                "username": self.cfg_get("api_username", ""),
                "password": self.cfg_get("api_password", ""),
            }
        scope = self.cfg_get("scope")
        if scope:
            payload["scope"] = scope
        return self._post(payload, {})

    def cfg_get(self, key: str, default: str = "") -> str:
        return os.environ.get(key.upper(), default)

    # --- 校验 ----------------------------------------------------------- #

    def verify(self, access_token: str) -> bool:
        """用新 token 打一次健康检查，确认真的可用（可选）。"""
        health_url = self.cfg_get("health_url")
        if not health_url:
            return True
        headers = {self.token_header: f"{self.token_prefix} {access_token}".strip()}
        req = urllib.request.Request(health_url, method="GET")
        for key, value in headers.items():
            req.add_header(key, value)
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                return 200 <= resp.status < 300
        except urllib.error.HTTPError as exc:
            log(f"健康检查失败: HTTP {exc.code}", "WARN")
            return False
        except Exception as exc:  # noqa: BLE001
            log(f"健康检查异常: {exc}", "WARN")
            return False


# --------------------------------------------------------------------------- #
# 核心：是否需要刷新 / 执行刷新
# --------------------------------------------------------------------------- #

def decide(state: Optional[State], interval: int, skew: int, force: bool) -> Tuple[bool, str]:
    """返回 (是否刷新, 原因)。这是整个机制最核心的一段逻辑。"""
    if force:
        return True, "强制刷新(--force)"
    if state is None or not state.access_token:
        return True, "无本地 token，需要 bootstrap"

    now = int(time.time())

    # 条件一：距上次刷新已满刷新周期（例如 10 天）
    if now - state.last_refresh_at >= interval:
        return True, f"距上次刷新已 {now - state.last_refresh_at}s，达到周期 {interval}s"

    # 条件二：token 已进入/越过安全窗口（比周期更硬的约束）
    exp = state.expires_at
    if exp:
        remain = exp - now
        if remain <= skew:
            return True, f"token 剩余 {remain}s，已进入安全窗口 {skew}s"

    # 条件三：兜底——状态文件缺少时间戳（旧版本迁移场景）
    if not state.last_refresh_at:
        return True, "状态缺少 last_refresh_at，按需刷新一次"

    return False, f"未到刷新点（剩余 {interval - (now - state.last_refresh_at)}s）"


def refresh_once(client: TokenClient, state: State, use_bootstrap: bool = False) -> Dict[str, Any]:
    """执行一次换取，返回新的状态字典。"""
    if use_bootstrap:
        log("使用 bootstrap 凭据换取 token")
        body = client.bootstrap()
    else:
        rt = state.refresh_token
        if not rt:
            # 首次运行：状态里没有 refresh_token，只能用长期凭据 bootstrap
            if not (client.cfg_get("client_id") or client.cfg_get("api_username")):
                raise TokenError("状态中没有 refresh_token，且未配置 bootstrap 凭据")
            log("状态中没有 refresh_token，改用 bootstrap")
            body = client.bootstrap()
        else:
            log(f"使用 refresh_token 换取新 token (fp={fingerprint(rt)})")
            try:
                body = client.refresh(rt)
            except TokenError as exc:
                # 401/400：refresh_token 失效，降级到 bootstrap
                if re.search(r"HTTP (400|401|403)", str(exc)):
                    log(f"refresh_token 失效（{exc}），回落到 bootstrap", "WARN")
                    body = client.bootstrap()
                else:
                    raise

    token = pick(body, TOKEN_FIELDS)
    if not token or not isinstance(token, str):
        raise TokenError(f"响应中没有 token 字段，拿到的是: {sorted(body.keys())}")
    new_refresh = pick(body, REFRESH_TOKEN_FIELDS) or state.refresh_token

    now = int(time.time())
    expires_in = pick(body, EXPIRES_IN_FIELDS)
    expires_at: Optional[int] = None
    if isinstance(expires_in, (int, float)):
        expires_at = now + int(expires_in)
    jwt_exp = decode_jwt_exp(token)
    if jwt_exp:
        expires_at = jwt_exp          # 以 JWT 自带的 exp 为准，更准

    new_state = {
        "access_token": token,
        "refresh_token": new_refresh or None,
        "issued_at": now,
        "expires_at": expires_at,
        "last_refresh_at": now,
        "generation": state.generation + 1,
        "token_fingerprint": fingerprint(token),
    }
    return new_state


def run_with_retry(client: TokenClient, state: State, use_bootstrap: bool) -> Dict[str, Any]:
    last_exc: Optional[Exception] = None
    for attempt in range(1, DEFAULT_MAX_RETRIES + 1):
        try:
            return refresh_once(client, state, use_bootstrap)
        except TransientError as exc:
            last_exc = exc
            if attempt == DEFAULT_MAX_RETRIES:
                break
            delay = DEFAULT_RETRY_BASE_DELAY * (2 ** (attempt - 1))
            delay += random.uniform(0, 1)          # 抖动，避免同时重试
            log(f"临时错误，{delay:.1f}s 后重试 ({attempt}/{DEFAULT_MAX_RETRIES}): {exc}", "WARN")
            time.sleep(delay)
        except TokenError:
            raise
    raise TokenError(f"重试 {DEFAULT_MAX_RETRIES} 次仍失败: {last_exc}")


# --------------------------------------------------------------------------- #
# 入口
# --------------------------------------------------------------------------- #

def main() -> int:
    parser = argparse.ArgumentParser(description="API Token 刷新器")
    parser.add_argument("--env", default=".env", help="环境变量文件 (默认 .env)")
    parser.add_argument("--state", default="", help="状态文件路径")
    parser.add_argument("--force", action="store_true", help="强制刷新")
    parser.add_argument("--status", action="store_true", help="只打印状态")
    parser.add_argument("--interval", type=int, default=0, help="刷新周期（秒），默认 10 天")
    parser.add_argument("--bootstrap", action="store_true", help="跳过 refresh_token，直接 bootstrap")
    args = parser.parse_args()

    load_dotenv(args.env)

    state_dir = os.environ.get("STATE_DIR", os.path.join(os.path.expanduser("~"), ".local/state/token-refresh"))
    state_path = args.state or os.environ.get("STATE_FILE", os.path.join(state_dir, "token.json"))
    interval = args.interval or int(os.environ.get("REFRESH_INTERVAL_SECONDS", DEFAULT_REFRESH_INTERVAL))
    skew = int(os.environ.get("SKEW_SECONDS", DEFAULT_SKEW))

    client = TokenClient({
        "token_url": os.environ.get("TOKEN_URL", ""),
        "timeout": int(os.environ.get("HTTP_TIMEOUT", DEFAULT_TIMEOUT)),
        "verify_ssl": os.environ.get("VERIFY_SSL", "true"),
        "token_header": os.environ.get("TOKEN_HEADER", "Authorization"),
        "token_prefix": os.environ.get("TOKEN_PREFIX", "Bearer"),
        "extra_headers": os.environ.get("EXTRA_HEADERS", "{}"),
    })
    if not client.url:
        log("未配置 TOKEN_URL，无法刷新", "ERROR")
        return 2

    state = State(state_path)
    loaded = state.load()

    # --- 只看状态 -------------------------------------------------------- #
    if args.status:
        if not loaded:
            print("无本地 token")
            return 1
        exp = state.expires_at
        remain = (exp - int(time.time())) if exp else None
        print(json.dumps({
            "state_file": state_path,
            "token_fingerprint": fingerprint(state.access_token),
            "last_refresh_at": state.last_refresh_at,
            "expires_at": exp,
            "seconds_remaining": remain,
            "generation": state.generation,
        }, ensure_ascii=False, indent=2))
        return 0

    # --- 决定是否刷新 ---------------------------------------------------- #
    need, reason = decide(state if loaded else None, interval, skew, args.force)
    log(f"刷新判定: need={need} reason={reason}")
    if not need:
        return 0

    # --- 加锁（防并发/防 cron 重叠） -------------------------------------- #
    os.makedirs(os.path.dirname(state_path), exist_ok=True)
    lock_path = state_path + ".lock"
    lock_fd = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        log("已有实例在刷新，本次退出", "WARN")
        os.close(lock_fd)
        return 0

    try:
        # 拿到锁后重新读一次状态，避免等待期间别人已经刷过
        state.load()
        new_state = run_with_retry(client, state, use_bootstrap=args.bootstrap)
        if new_state["access_token"] == state.access_token:
            log("服务端返回了相同的 token，跳过落盘", "WARN")
            return 0
        if not client.verify(new_state["access_token"]):
            log("新 token 健康检查未通过，不落盘（保留旧 token）", "ERROR")
            return 1
        state.save(new_state)
        log(f"刷新成功 fp={new_state['token_fingerprint']} "
            f"generation={new_state['generation']} "
            f"expires_at={new_state['expires_at']}")
        return 0
    except TokenError as exc:
        log(f"刷新失败: {exc}", "ERROR")
        return 1
    finally:
        fcntl.flock(lock_fd, fcntl.LOCK_UN)
        os.close(lock_fd)


if __name__ == "__main__":
    sys.exit(main())
