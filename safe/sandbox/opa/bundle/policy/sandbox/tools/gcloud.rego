package sandbox.tools.gcloud

import rego.v1
import data.sandbox.common.normalize as norm
import data.sandbox.common.guard as guard

cfg := data.sandbox.config

tool_cfg := object.get(cfg.tools, "gcloud", {})

allowed_products := object.get(tool_cfg, "allowed_products", [])

denied_products := object.get(tool_cfg, "denied_products", [])

read_verbs := object.get(tool_cfg, "read_verbs", [])

write_verbs := object.get(tool_cfg, "write_verbs", [])

applies if {
	norm.tool == "gcloud"
}

# gcloud 是层级命令：gcloud <product> [<group>] <verb>
product := norm.positionals[0] if {
	count(norm.positionals) > 0
} else := ""

verb := norm.positionals[2] if {
	count(norm.positionals) > 2
} else := norm.positionals[1] if {
	count(norm.positionals) > 1
} else := ""

group := norm.positionals[1] if {
	count(norm.positionals) > 2
} else := ""

project := object.get(
	norm.flag_values,
	"--project",
	object.get(
		norm.inline_flag_values,
		"--project",
		object.get(object.get(input, "action", {}), "project", ""),
	),
)

deny_reasons contains msg if {
	applies
	product in denied_products
	msg := sprintf("gcloud product is forbidden: %v", [product])
}

deny_reasons contains msg if {
	applies
	not product in denied_products
	not product in allowed_products
	msg := sprintf("gcloud product is not in the allowlist: %v", [product])
}

deny_reasons contains msg if {
	applies
	not verb in read_verbs
	not verb in write_verbs
	msg := sprintf("gcloud verb is not in the allowlist: %v", [verb])
}

deny_reasons contains msg if {
	applies
	project == ""
	msg := "gcloud requires an explicit --project"
}

deny_reasons contains msg if {
	applies
	project != ""
	not project in cfg.allowed_projects
	msg := sprintf("project is not allowed: %v", [project])
}

deny_reasons contains msg if {
	applies
	some f in guard.denied_flags("gcloud")
	msg := sprintf("gcloud flag is forbidden: %v", [f])
}

deny_reasons contains msg if {
	applies
	some f in guard.unlisted_flags("gcloud")
	msg := sprintf("gcloud flag is not in the allowlist: %v", [f])
}

default require_approval := false

require_approval if {
	applies
	verb in write_verbs
}

default allow := false

allow if {
	applies
	count(deny_reasons) == 0
}
