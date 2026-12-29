package sandbox.tools.kubectl

import rego.v1
import data.sandbox.common.normalize as norm
import data.sandbox.common.guard as guard

cfg := data.sandbox.config

tool_cfg := object.get(cfg.tools, "kubectl", {})

read_verbs := object.get(tool_cfg, "read_verbs", [])

write_verbs := object.get(tool_cfg, "write_verbs", [])

denied_verbs := object.get(tool_cfg, "denied_verbs", [])

read_resources := object.get(tool_cfg, "read_resources", [])

write_resources := object.get(tool_cfg, "write_resources", [])

applies if {
	norm.tool == "kubectl"
}

deny_reasons contains msg if {
	applies
	norm.verb in denied_verbs
	msg := sprintf("kubectl subcommand is forbidden: %v", [norm.verb])
}

deny_reasons contains msg if {
	applies
	not norm.verb in read_verbs
	not norm.verb in write_verbs
	msg := sprintf("kubectl subcommand is not in the allowlist: %v", [norm.verb])
}

deny_reasons contains msg if {
	applies
	norm.verb in read_verbs
	some r in norm.resource_names
	not r in read_resources
	msg := sprintf("kubectl resource is not in the allowlist: %v", [r])
}

deny_reasons contains msg if {
	applies
	norm.verb in write_verbs
	some r in norm.resource_names
	not r in write_resources
	msg := sprintf("kubectl resource is not writable: %v", [r])
}

deny_reasons contains msg if {
	applies
	not guard.namespace_allowed
	msg := sprintf("namespace is not allowed: %v", [norm.namespace])
}

deny_reasons contains msg if {
	applies
	some f in guard.denied_flags("kubectl")
	msg := sprintf("kubectl flag is forbidden: %v", [f])
}

deny_reasons contains msg if {
	applies
	some f in guard.unlisted_flags("kubectl")
	msg := sprintf("kubectl flag is not in the allowlist: %v", [f])
}

default require_approval := false

require_approval if {
	applies
	norm.verb in write_verbs
}

default allow := false

allow if {
	applies
	count(deny_reasons) == 0
}
