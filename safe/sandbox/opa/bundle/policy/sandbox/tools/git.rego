package sandbox.tools.git

import rego.v1
import data.sandbox.common.normalize as norm
import data.sandbox.common.guard as guard

cfg := data.sandbox.config

tool_cfg := object.get(cfg.tools, "git", {})

read_verbs := object.get(tool_cfg, "read_verbs", [])

write_verbs := object.get(tool_cfg, "write_verbs", [])

denied_verbs := object.get(tool_cfg, "denied_verbs", [])

applies if {
	norm.tool == "git"
}

url := norm.positionals[1] if {
	count(norm.positionals) > 1
	norm.verb in {"clone", "fetch", "pull", "push", "remote"}
} else := ""

host := trim_prefix(split(url, "/")[2], "") if {
	contains(url, "://")
} else := ""

scheme := split(url, "://")[0] if {
	contains(url, "://")
} else := ""

deny_reasons contains msg if {
	applies
	norm.verb in denied_verbs
	msg := sprintf("git subcommand is forbidden: %v", [norm.verb])
}

deny_reasons contains msg if {
	applies
	not norm.verb in read_verbs
	not norm.verb in write_verbs
	msg := sprintf("git subcommand is not in the allowlist: %v", [norm.verb])
}

deny_reasons contains msg if {
	applies
	norm.verb in {"clone", "fetch", "pull", "push"}
	url == ""
	msg := sprintf("git %v requires a repository URL", [norm.verb])
}

deny_reasons contains msg if {
	applies
	url != ""
	not scheme in cfg.egress.allowed_schemes
	msg := sprintf("scheme is not allowed: %v", [scheme])
}

deny_reasons contains msg if {
	applies
	url != ""
	not host in cfg.egress.allowed_hosts
	msg := sprintf("host is not allowed: %v", [host])
}

deny_reasons contains msg if {
	applies
	some f in guard.denied_flags("git")
	msg := sprintf("git flag is forbidden: %v", [f])
}

deny_reasons contains msg if {
	applies
	some f in guard.unlisted_flags("git")
	msg := sprintf("git flag is not in the allowlist: %v", [f])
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
