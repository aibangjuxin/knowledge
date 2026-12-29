package sandbox.common.guard

import rego.v1
import data.sandbox.common.normalize as norm

cfg := data.sandbox.config

tool_cfg(tool) := object.get(cfg.tools, tool, {})

# 明确禁用的 flag
denied_flags(tool) := {f |
	some f in norm.flag_names
	f in object.get(tool_cfg(tool), "denied_flags", [])
}

# 未列入白名单的 flag（默认拒绝）
unlisted_flags(tool) := {f |
	some f in norm.flag_names
	not f in object.get(tool_cfg(tool), "allowed_flags", [])
}

namespace_allowed if {
	ns := norm.namespace
	ns != ""
	ns in norm.effective_namespaces
}

approval_context := object.get(object.get(input, "context", {}), "approval_ticket", "")

approved_by_group := object.get(object.get(input, "context", {}), "approved_by_group", "")

default approval_ok := false

approval_ok if {
	approval_context != ""
	approved_by_group in object.get(cfg.approval, "approver_groups", [])
}

verb_requires_approval(v) if {
	v in object.get(cfg.approval, "required_for_verbs", [])
}

# 写操作要求 MFA（与审批流配合：谁批的、批的人是谁，都要有身份强度）
mfa_satisfied if {
	object.get(object.get(input, "principal", {}), "mfa", false)
}

mfa_missing if {
	not mfa_satisfied
}
