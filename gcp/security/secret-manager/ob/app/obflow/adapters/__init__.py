"""外部系统适配器。"""

from .gcloud import GcloudAdapter
from .secret_manager import (
    ROLE_IAM_SERVICE_ACCOUNT_ADMIN,
    ROLE_IAM_SERVICE_ACCOUNT_USER,
    ROLE_SECRET_ADMIN,
    ROLE_SECRET_ACCESSOR,
    ROLE_SECRET_VIEWER,
    SecretManagerAdapter,
    build_secret_id,
)
from .change_request import (
    ChangeRequestClient,
    ChangeRequestValidator,
)
from .cloud_logging import CloudLoggingAdapter

__all__ = [
    "GcloudAdapter",
    "SecretManagerAdapter",
    "ChangeRequestClient",
    "ChangeRequestValidator",
    "CloudLoggingAdapter",
    "build_secret_id",
    "ROLE_SECRET_ADMIN",
    "ROLE_SECRET_ACCESSOR",
    "ROLE_SECRET_VIEWER",
    "ROLE_IAM_SERVICE_ACCOUNT_USER",
    "ROLE_IAM_SERVICE_ACCOUNT_ADMIN",
]
