"""
gcloud 适配器：封装 CLI 调用 + 凭据探测。

关键事实（决定设计）：
  gcloud auth login                      → 写 credentials.db（CLI 专用）
  gcloud auth application-default login  → 写 application_default_credentials.json
                                             （Python SDK 读这个）
所以「登录了 gcloud」≠「Python 能调 GCP API」，两件事要分开做。

交互式登录的实现方式：
  `gcloud auth login --no-launch-browser` 会打印一个 URL，
  用户在浏览器里授权后拿到 verification code，粘回终端。
  这里用 Popen + 管道：把 stdout 逐行读出来，识别到 URL 就立刻
  打印给用户，同时继续等用户输入 code（从 stdin 读）。
  这样调用方（Python 脚本）能把 URL 单独取出来，比如发到 IM 机器人。
"""

import os
import re
import shutil
import subprocess
import sys

from ..errors import AdapterError, AuthError

URL_RE = re.compile(r"https://\S+")
CODE_PROMPT_RE = re.compile(r"(verification code|code)", re.IGNORECASE)


class GcloudAdapter:
    """所有 gcloud CLI 调用的唯一入口。"""

    def __init__(self, binary="gcloud", log=None, dry_run=False):
        self.binary = binary
        self.log = log
        self.dry_run = dry_run

    # ---------------------------------------------------------------- 基础

    def which(self):
        p = shutil.which(self.binary)
        if not p:
            raise AdapterError(
                "找不到 gcloud（{}）。请安装 Cloud SDK 并确保它在 PATH 中。".format(
                    self.binary
                )
            )
        return p

    def available(self):
        return shutil.which(self.binary) is not None

    def _run(self, args, check=True):
        cmd = [self.binary] + args
        if self.log:
            self.log.info("$ {}".format(" ".join(cmd)))
        if self.dry_run:
            return 0, ""
        try:
            proc = subprocess.run(
                cmd,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
            )
        except OSError as e:
            raise AdapterError("执行 gcloud 失败: {}".format(e))
        if check and proc.returncode != 0:
            raise AdapterError(
                "gcloud {} 失败 (exit={}):\n{}".format(
                    " ".join(args), proc.returncode, proc.stdout
                )
            )
        return proc.returncode, proc.stdout

    # ---------------------------------------------------------------- 认证

    def is_logged_in(self):
        """gcloud CLI 是否有已登录账号。"""
        if not self.available():
            return False
        rc, out = self._run(["auth", "list", "--filter=status:ACTIVE", "--format=value(account)"], check=False)
        return rc == 0 and bool(out.strip())

    def active_account(self):
        rc, out = self._run(["config", "get-value", "account"], check=False)
        return out.strip() if rc == 0 else ""

    def list_accounts(self):
        rc, out = self._run(["auth", "list", "--format=table(account,status)"], check=False)
        return out

    def login(self, on_url=None, scopes=None):
        """
        交互式 gcloud auth login。

        on_url: 可选回调，收到授权 URL 时调用（用于推送到 IM / 写日志）。
        返回 (account, url)。
        """
        if not self.available():
            raise AdapterError("找不到 gcloud，无法登录")
        args = ["auth", "login", "--no-launch-browser", "--quiet"]
        if scopes:
            args += ["--scopes", scopes]
        cmd = [self.binary] + args
        if self.log:
            self.log.info("请在浏览器打开下面链接完成授权：")
            self.log.info("$ {}".format(" ".join(cmd)))

        proc = subprocess.Popen(
            cmd,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            bufsize=1,
        )
        url = None
        # gcloud 会先打印 URL，然后等用户把 verification code 输回去
        for line in proc.stdout:
            line = line.rstrip()
            if line:
                print(line, flush=True)
            m = URL_RE.search(line)
            if m and url is None:
                url = m.group(0)
                if on_url:
                    on_url(url)
                # 提示用户粘贴 code
                print("--> 请把浏览器得到的 verification code 粘贴到下面：", flush=True)
                try:
                    code = input("verification code> ").strip()
                except (EOFError, KeyboardInterrupt):
                    proc.kill()
                    raise AuthError("用户取消了登录")
                proc.stdin.write(code + "\n")
                proc.stdin.flush()
        proc.wait()
        if proc.returncode != 0:
            raise AuthError("gcloud auth login 失败 (exit={})".format(proc.returncode))
        account = self.active_account()
        return account, url

    def adc_login(self, on_url=None):
        """
        生成 Application Default Credentials（Python SDK 必需）。

        同样交互式：gcloud 打印 URL → 用户授权 → 粘 code。
        """
        if not self.available():
            raise AdapterError("找不到 gcloud，无法生成 ADC")
        cmd = [self.binary, "auth", "application-default", "login", "--no-launch-browser", "--quiet"]
        if self.log:
            self.log.info("$ {}".format(" ".join(cmd)))
        proc = subprocess.Popen(
            cmd,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            bufsize=1,
        )
        url = None
        for line in proc.stdout:
            line = line.rstrip()
            if line:
                print(line, flush=True)
            m = URL_RE.search(line)
            if m and url is None:
                url = m.group(0)
                if on_url:
                    on_url(url)
                print("--> 请把浏览器得到的 verification code 粘贴到下面：", flush=True)
                try:
                    code = input("verification code> ").strip()
                except (EOFError, KeyboardInterrupt):
                    proc.kill()
                    raise AuthError("用户取消了 ADC 登录")
                proc.stdin.write(code + "\n")
                proc.stdin.flush()
        proc.wait()
        if proc.returncode != 0:
            raise AuthError("gcloud auth application-default login 失败 (exit={})".format(proc.returncode))
        return url

    # ---------------------------------------------------------------- ADC 探测

    def adc_path(self):
        cfg_dir = os.environ.get("CLOUDSDK_CONFIG") or os.path.join(
            os.path.expanduser("~"), ".config", "gcloud"
        )
        return os.path.join(cfg_dir, "application_default_credentials.json")

    def detect_adc(self):
        """探测 ADC 是否可用。"""
        env_path = os.environ.get("GOOGLE_APPLICATION_CREDENTIALS")
        if env_path:
            return {
                "found": os.path.exists(env_path),
                "source": "GOOGLE_APPLICATION_CREDENTIALS",
                "path": env_path,
            }
        adc = self.adc_path()
        return {
            "found": os.path.exists(adc),
            "source": "ADC file" if os.path.exists(adc) else "none",
            "path": adc,
        }
