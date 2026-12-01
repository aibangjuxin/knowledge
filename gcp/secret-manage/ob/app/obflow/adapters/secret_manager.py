"""
Secret Manager 适配器。

沿用既有 common.py 的降级策略：
  * 装了 google-cloud-secretmanager 且非 dry-run → 真实 API
  * 否则 → 模拟模式，把将要执行的调用打印出来（本地/CI 演练）
"""

from ..errors import AdapterError

ROLE_SECRET_ADMIN = "roles/secretmanager.admin"
ROLE_SECRET_ACCESSOR = "roles/secretmanager.secretAccessor"
ROLE_SECRET_VIEWER = "roles/secretmanager.viewer"
ROLE_IAM_SERVICE_ACCOUNT_USER = "roles/iam.serviceAccountUser"
ROLE_IAM_SERVICE_ACCOUNT_ADMIN = "roles/iam.serviceAccountAdmin"

SECRET_ID_TEMPLATE = "{team}-{api}-{env}"


def build_secret_id(team, api, env):
    return SECRET_ID_TEMPLATE.format(team=team, api=api, env=env)


class SecretManagerAdapter:
    def __init__(self, project_id, dry_run=False, log=None):
        self.project_id = project_id
        self.dry_run = dry_run
        self.log = log
        self._client = None
        self._mode = "simulate"

        if dry_run:
            self._mode = "dry-run"
            self._log_info("SecretManager 模式: DRY-RUN（不调用真实 API）")
            return

        try:
            from google.cloud import secretmanager  # noqa: F401
            from google.cloud.secretmanager_v1.services import (
                secret_manager_service,
            )

            self._client = secretmanager_service.SecretManagerServiceClient()
            self._mode = "real"
            self._log_info("SecretManager 模式: REAL (project={})".format(project_id))
        except Exception as e:
            self._mode = "simulate"
            self._log_warn(
                "未能初始化真实客户端({}: {})，降级为模拟模式".format(
                    type(e).__name__, e
                )
            )

    # ---------------------------------------------------------------- 内部

    def _log_info(self, m):
        if self.log:
            self.log.info(m)

    def _log_warn(self, m):
        if self.log:
            self.log.warning(m)

    def _parent(self):
        return "projects/{}".format(self.project_id)

    def _full_name(self, secret_id):
        return "{}/secrets/{}".format(self._parent(), secret_id)

    # ---------------------------------------------------------------- API

    def secret_exists(self, secret_id):
        if self._mode != "real":
            return False
        from google.api_core import exceptions

        try:
            self._client.get_secret(name=self._full_name(secret_id))
            return True
        except exceptions.NotFound:
            return False

    def create_secret(self, secret_id, labels=None, replication_locations=None):
        if self._mode != "real":
            self._log_info(
                "  → API create_secret(secret_id={}, labels={}, replication={})".format(
                    secret_id, labels or {}, replication_locations or ["automatic"]
                )
            )
            return {"name": self._full_name(secret_id), "simulated": True}

        from google.cloud.secretmanager_v1.types import secret

        if self.secret_exists(secret_id):
            self._log_info("  → secret 已存在，跳过创建: {}".format(secret_id))
            return {"name": self._full_name(secret_id), "created": False}

        if replication_locations:
            replication = secret.Replication(
                {
                    "user_managed": {
                        "replicas": [{"location": loc} for loc in replication_locations]
                    }
                }
            )
        else:
            replication = secret.Replication.Automatic()

        req = secret.CreateSecretRequest(
            parent=self._parent(),
            secret_id=secret_id,
            secret=secret.Secret(replication=replication, labels=labels or {}),
        )
        resp = self._client.create_secret(request=req)
        self._log_info("  → secret 创建成功: {}".format(resp.name))
        return {"name": resp.name, "created": True}

    def add_secret_version(self, secret_id, payload, labels=None):
        if self._mode != "real":
            preview = payload[:32]
            if isinstance(preview, bytes):
                preview = preview.decode("utf-8", "replace")
            self._log_info(
                "  → API add_secret_version(secret_id={}, payload_len={}, payload={!r})".format(
                    secret_id, len(payload), preview
                )
            )
            return "projects/{}/secrets/{}/versions/1".format(
                self.project_id, secret_id
            )

        from google.cloud.secretmanager_v1.types import secret

        req = secret.AddSecretVersionRequest(
            parent=self._full_name(secret_id),
            payload=secret.Payload(data=payload),
            labels=labels or {},
        )
        resp = self._client.add_secret_version(request=req)
        self._log_info("  → version 创建成功: {}".format(resp.name))
        return resp.name

    def set_iam_policy(self, secret_id, member, role):
        if self._mode != "real":
            self._log_info(
                "  → API set_iam_policy(secret={}, member={}, role={})".format(
                    secret_id, member, role
                )
            )
            return {"simulated": True}

        from google.iam.v1 import iam_policy_pb2, options_pb2

        policy = self._client.get_iam_policy(
            request=iam_policy_pb2.GetIamPolicyRequest(
                resource=self._full_name(secret_id),
                options=options_pb2.GetPolicyOptions(requested_policy_version=3),
            )
        )
        policy.bindings.append(iam_policy_pb2.Binding(role=role, members=[member]))
        resp = self._client.set_iam_policy(
            request=iam_policy_pb2.SetIamPolicyRequest(
                resource=self._full_name(secret_id),
                policy=policy,
                update_mask={"paths": {"bindings"}},
            )
        )
        self._log_info("  → IAM 绑定完成: {} -> {}".format(member, role))
        return resp
