"""
Change Request 适配器：从内部 API 拉取变更单数据并做结构化校验。

为什么要单独一层：
  * 「怎么拿到数据」（HTTP / 认证 / 超时 / 重试）是技术细节；
  * 「什么算合法」（必填字段、枚举值、跨字段一致性）是业务规则。
  两者分离后，规则可以由业务同学单独改、单独测。

实现只用标准库 urllib，避免为一个 GET 请求引入 requests 依赖；
装了 requests 也不影响。
"""

import json
import os
import ssl
import urllib.error
import urllib.request

from ..errors import AdapterError, ValidationError

# ---- 校验规则表（业务同学改这里）----

REQUIRED_FIELDS = ("id", "title", "applicant", "targetEnv", "apiName", "secrets")

VALID_ENVS = ("dev", "sit", "uat", "prod")

SECRET_NAME_RE = r"^[A-Za-z0-9_-]{1,64}$"


class ChangeRequestClient:
    """拉取 change request。"""

    def __init__(self, base_url=None, token=None, timeout=30, log=None):
        self.base_url = (base_url or os.environ.get("CHANGE_REQUEST_URL") or "").rstrip("/")
        self.token = token or os.environ.get("CHANGE_REQUEST_TOKEN")
        self.timeout = timeout
        self.log = log

    def fetch(self, cr_id=None, path=None):
        """
        拉取一个 change request，返回 dict。
        path 给了就用 path，否则用 {base_url}/api/change-requests/{cr_id}
        """
        if path:
            url = path if path.startswith("http") else self.base_url + path
        elif self.base_url and cr_id:
            url = "{}/api/change-requests/{}".format(self.base_url, cr_id)
        else:
            raise AdapterError(
                "缺少 change request 来源：需要 --cr-id + CHANGE_REQUEST_URL，"
                "或 --cr-path"
            )

        req = urllib.request.Request(url, headers={"Accept": "application/json"})
        if self.token:
            req.add_header("Authorization", "Bearer {}".format(self.token))

        if self.log:
            self.log.info("GET {}".format(url))
        try:
            ctx = ssl.create_default_context()
            with urllib.request.urlopen(req, timeout=self.timeout, context=ctx) as resp:
                body = resp.read().decode("utf-8")
        except urllib.error.HTTPError as e:
            raise AdapterError("change request API 返回 {}: {}".format(e.code, e.reason))
        except urllib.error.URLError as e:
            raise AdapterError("无法访问 change request API: {}".format(e.reason))
        except OSError as e:
            raise AdapterError("change request 请求失败: {}".format(e))

        try:
            return json.loads(body)
        except ValueError as e:
            raise AdapterError("change request 返回的不是合法 JSON: {}".format(e))

    def fetch_local(self, path):
        """从本地文件读（离线自检 / 单元测试用）。"""
        with open(path, "r", encoding="utf-8") as f:
            return json.load(f)


class ChangeRequestValidator:
    """结构化校验：返回 (errors, warnings, normalized)。"""

    def validate(self, cr):
        import re

        errors = []
        warnings = []
        norm = {}

        if not isinstance(cr, dict):
            raise ValidationError("change request 必须是 JSON object")

        # 必填
        for f in REQUIRED_FIELDS:
            if cr.get(f) in (None, "", [], {}):
                errors.append("缺少必填字段: {}".format(f))

        # 枚举
        env = cr.get("targetEnv")
        if env and env not in VALID_ENVS:
            errors.append(
                "targetEnv 非法: {}（允许: {}）".format(env, ", ".join(VALID_ENVS))
            )

        # secrets 列表结构
        secrets = cr.get("secrets")
        if isinstance(secrets, list):
            seen = set()
            for i, s in enumerate(secrets):
                if not isinstance(s, dict):
                    errors.append("secrets[{}] 不是 object".format(i))
                    continue
                name = s.get("name")
                if not name:
                    errors.append("secrets[{}] 缺少 name".format(i))
                elif not re.match(SECRET_NAME_RE, name):
                    errors.append("secrets[{}].name 非法: {}".format(i, name))
                if name in seen:
                    errors.append("secrets 名称重复: {}".format(name))
                seen.add(name)
                if s.get("value") in (None, ""):
                    warnings.append("secrets[{}] 没有 value，将写入空值".format(i))
        elif secrets is not None:
            errors.append("secrets 必须是数组")

        norm = {
            "id": cr.get("id"),
            "title": cr.get("title"),
            "applicant": cr.get("applicant"),
            "targetEnv": env,
            "apiName": cr.get("apiName"),
            "teamName": cr.get("teamName"),
            "secretNames": [s.get("name") for s in (secrets or []) if isinstance(s, dict)],
            "keyNameList": [s.get("name") for s in (secrets or []) if isinstance(s, dict)],
        }
        return errors, warnings, norm
