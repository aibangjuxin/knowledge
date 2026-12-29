package sandbox.tools.terraform

import rego.v1
import data.sandbox.common.normalize as norm
import data.sandbox.common.guard as guard

cfg := data.sandbox.config

tool_cfg := object.get(cfg.tools, "terraform", {})

read_verbs := object.get(tool_cfg, "read_verbs", [])

write_verbs := object.get(tool_cfg, "write_verbs", [])

denied_verbs := object.get(tool_cfg, "denied_verbs", [])

applies if {
	norm.tool == "terraform"
}

deny_reasons contains msg if {
	applies
	norm.verb in denied_verbs
	msg := sprintf("terraform subcommand is forbidden: %v", [norm.verb])
}

deny_reasons contains msg if {
	applies
	not norm.verb in read_verbs
	not norm.verb in write_verbs
	msg := sprintf("terraform subcommand is not in the allowlist: %v", [norm.verb])
}

deny_reasons contains msg if {
	applies
	some f in guard.denied_flags("terraform")
	msg := sprintf("terraform flag is forbidden: %v", [f])
}

deny_reasons contains msg if {
	applies
	some f in guard.unlisted_flags("terraform")
	msg := sprintf("terraform flag is not in the allowlist: %v", [f])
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
