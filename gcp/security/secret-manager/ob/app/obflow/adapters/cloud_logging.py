"""
Cloud Logging（Stackdriver Logging）适配器。

用官方 SDK google-cloud-logging；没装 / 没凭据就返回 None，
上层自动降级为「只写本地日志」，不影响主流程。

写日志用的身份 = 当前 gcloud 登录账号的 ADC。
注意：只有 ADC（application_default_credentials.json）能写 Cloud Logging，
gcloud CLI 的 credentials.db 不行 —— 见 gcloud.py 的说明。
"""

from ..errors import AdapterError


class CloudLoggingAdapter:
    """薄封装：把 client 藏起来，只暴露 write_entries。"""

    def __init__(self, project_id, log_name=None, log=None):
        self.project_id = project_id
        self.log_name = log_name
        self.log = log
        self._client = None
        try:
            from google.cloud import logging as gcp_logging

            self._client = gcp_logging.Client(project=project_id)
            self.log_name = log_name or "obflow"
            if log:
                log.info(
                    "Cloud Logging 客户端就绪: project={} log={}".format(
                        project_id, self.log_name
                    )
                )
        except Exception as e:
            if log:
                log.warning(
                    "Cloud Logging 不可用({}: {})，日志只写本地文件".format(
                        type(e).__name__, e
                    )
                )

    @property
    def available(self):
        return self._client is not None

    def write_entries(self, entries, log_name=None):
        """写一批日志条目。"""
        if self._client is None:
            raise AdapterError("Cloud Logging client 未初始化")
        name = log_name or self.log_name
        # 用底层 API，避免 logger 名字的额外包装
        self._client.logging_api.write_entries(
            entries=entries, log_name=name
        )
