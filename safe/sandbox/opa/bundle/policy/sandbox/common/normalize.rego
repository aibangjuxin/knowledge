package sandbox.common.normalize

import rego.v1

cfg := data.sandbox.config

# ---------- argv 基础解析 ----------
# 只接受 execve 数组形式；不存在 shell 解析，因此分词由调用方保证。

argv := input.action.argv if {
	is_array(input.action.argv)
	count(input.action.argv) > 0
} else := []

bin_path := argv[0] if {
	count(argv) > 0
} else := ""

bin_name := lower(split(bin_path, "/")[count(split(bin_path, "/")) - 1]) if {
	count(argv) > 0
} else := ""

tool_map := {
	"kubectl": "kubectl",
	"helm": "helm",
	"gcloud": "gcloud",
	"git": "git",
	"curl": "curl",
	"terraform": "terraform",
}

tool := tool_map[bin_name] if {
	bin_name in tool_map
} else := "unknown"

tool_cfg := object.get(cfg.tools, tool, {})

# 带值的 flag（value_flags），用于区分 "kubectl get -n ns" 与 "kubectl get pods"
value_flags := object.get(tool_cfg, "value_flags", [])

is_value_pos(i) if {
	j := i - 1
	j >= 0
	argv[j] in value_flags
}

positionals := [a |
	some i
	a := argv[i]
	i > 0
	not startswith(a, "-")
	not is_value_pos(i)
]

verb := positionals[0] if {
	count(positionals) > 0
} else := ""

resources := [r |
	some i
	r := positionals[i]
	i > 0
]

resource_names := {split(r, "/")[0] | some r in resources}

flag_tokens := [a |
	some i
	a := argv[i]
	i > 0
	startswith(a, "-")
]

flag_names := {split(f, "=")[0] | some f in flag_tokens}

# "--flag value" 形式
flag_values := {argv[j]: argv[i] |
	some i
	i > 0
	j := i - 1
	argv[j] in value_flags
}

# "--flag=value" 形式
inline_flag_values := {split(f, "=")[0]: split(f, "=")[1] |
	some f in flag_tokens
	contains(f, "=")
}

namespace := object.get(
	flag_values,
	"--namespace",
	object.get(
		flag_values,
		"-n",
		object.get(
			inline_flag_values,
			"--namespace",
			object.get(inline_flag_values, "-n", ""),
		),
	),
)

# ---------- 主体与目标范围 ----------

principal := object.get(input, "principal", {})

principal_namespaces := object.get(principal, "namespaces", [])

allowed_ns := {ns | some ns in cfg.allowed_namespaces}

principal_ns := {ns | some ns in principal_namespaces}

# 生效命名空间 = 配置允许集合 ∩ 主体声明集合；主体未声明时退化为配置集合。
effective_namespaces := allowed_ns & principal_ns if {
	count(principal_ns) > 0
} else := allowed_ns
