package sandbox.tools.curl

import rego.v1
import data.sandbox.common.normalize as norm
import data.sandbox.common.guard as guard

cfg := data.sandbox.config

tool_cfg := object.get(cfg.tools, "curl", {})

denied_flags := object.get(tool_cfg, "denied_flags", [])

allowed_flags := object.get(tool_cfg, "allowed_flags", [])

value_flags := object.get(tool_cfg, "value_flags", [])

applies if {
	norm.tool == "curl"
}

url := url_candidate if {
	some p in norm.positionals
	contains(p, "://")
	url_candidate := p
} else := ""

host := split(split(url, "://")[1], "/")[0] if {
	url != ""
} else := ""

scheme := split(url, "://")[0] if {
	url != ""
} else := ""

method := norm.flag_values["-X"] if {
	m := norm.flag_values["-X"]
	m != ""
} else := norm.inline_flag_values["--request"] if {
	m := norm.inline_flag_values["--request"]
	m != ""
} else := "GET"

deny_reasons contains msg if {
	applies
	url == ""
	msg := "curl requires a URL"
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
	not method in cfg.egress.allowed_methods
	msg := sprintf("HTTP method is not allowed: %v", [method])
}

deny_reasons contains msg if {
	applies
	some f in guard.denied_flags("curl")
	msg := sprintf("curl flag is forbidden: %v", [f])
}

deny_reasons contains msg if {
	applies
	some f in guard.unlisted_flags("curl")
	msg := sprintf("curl flag is not in the allowlist: %v", [f])
}

default require_approval := false

default allow := false

allow if {
	applies
	count(deny_reasons) == 0
}
