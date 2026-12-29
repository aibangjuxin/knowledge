package sandbox.action

import rego.v1
import data.sandbox.common.normalize as norm
import data.sandbox.common.safety as safety
import data.sandbox.common.guard as guard
import data.sandbox.tools.kubectl as kubectl
import data.sandbox.tools.helm as helm
import data.sandbox.tools.gcloud as gcloud
import data.sandbox.tools.git as git
import data.sandbox.tools.curl as curl
import data.sandbox.tools.terraform as terraform

cfg := data.sandbox.config

# 参与决策的工具策略：只要 applies 为真，其 deny_reasons 都进入总集合。
tool_policies := [kubectl, helm, gcloud, git, curl, terraform]

deny_reasons contains msg if {
	some p in tool_policies
	p.applies
	some m in p.deny_reasons
	msg := m
}

deny_reasons contains msg if {
	some m in safety.deny_reasons
	msg := m
}

deny_reasons contains msg if {
	not norm.tool in object.keys(cfg.tools)
	msg := sprintf("tool is not allowed: %v", [norm.tool])
}

# 是否需要人工审批：工具策略声明的写操作，或配置里显式要求的动词。
default requires_approval := false

requires_approval if {
	some p in tool_policies
	p.applies
	p.require_approval
}

requires_approval if {
	norm.verb in object.get(cfg.approval, "required_for_verbs", [])
}

# 审批上下文是否满足：审批人属于 approver_groups，且已批准本次动作。
default approval_present := false

approval_present if {
	guard.approval_ok
}

default approval_missing := false

approval_missing if {
	requires_approval
	not approval_present
}

default allow := false

allow if {
	count(deny_reasons) == 0
	not approval_missing
}

decision := {
	"allow": allow,
	"deny_reasons": sort([m | some m in deny_reasons]),
	"requires_approval": requires_approval,
	"approval_present": approval_present,
	"approval_missing": approval_missing,
	"policy_version": cfg.version,
	"tool": norm.tool,
	"verb": norm.verb,
	"resources": sort([r | some r in norm.resource_names]),
	"namespace": norm.namespace,
	"flags": sort([f | some f in norm.flag_names]),
	"normalized": {
		"bin_path": norm.bin_path,
		"bin_name": norm.bin_name,
		"argv": norm.argv,
		"positionals": norm.positionals,
		"flag_values": norm.flag_values,
		"inline_flag_values": norm.inline_flag_values,
	},
}
