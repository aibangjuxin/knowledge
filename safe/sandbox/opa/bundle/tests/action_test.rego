package sandbox.tests.action_test

import rego.v1
import data.sandbox.action as action

ns := "example-namespace"

principal := {"mfa": true, "namespaces": [ns]}

test_kubectl_get_pods_allowed if {
	action.allow with input as {
		"action": {"argv": ["/usr/bin/kubectl", "get", "pods", "-n", ns]},
		"principal": principal,
	}
}

test_kubectl_exec_denied if {
	not action.allow with input as {
		"action": {"argv": ["/usr/bin/kubectl", "exec", "deploy/example-app", "--", "/bin/sh"]},
		"principal": principal,
	}
	some msg in action.deny_reasons with input as {
		"action": {"argv": ["/usr/bin/kubectl", "exec", "deploy/example-app", "--", "/bin/sh"]},
		"principal": principal,
	}
	contains(msg, "kubectl subcommand is forbidden")
}

test_kubectl_wrong_namespace_denied if {
	not action.allow with input as {
		"action": {"argv": ["/usr/bin/kubectl", "get", "pods", "-n", "other-namespace"]},
		"principal": principal,
	}
}

test_kubectl_all_namespaces_denied if {
	not action.allow with input as {
		"action": {"argv": ["/usr/bin/kubectl", "get", "pods", "-A"]},
		"principal": principal,
	}
}

test_kubectl_secret_read_denied if {
	not action.allow with input as {
		"action": {"argv": ["/usr/bin/kubectl", "get", "secrets", "-n", ns]},
		"principal": principal,
	}
}

test_kubectl_scale_requires_approval if {
	action.requires_approval with input as {
		"action": {"argv": ["/usr/bin/kubectl", "scale", "deploy/example-app", "--replicas=3", "-n", ns]},
		"principal": principal,
	}
	action.approval_missing with input as {
		"action": {"argv": ["/usr/bin/kubectl", "scale", "deploy/example-app", "--replicas=3", "-n", ns]},
		"principal": principal,
	}
}

test_kubectl_scale_with_approval_allowed if {
	action.allow with input as {
		"action": {"argv": ["/usr/bin/kubectl", "scale", "deploy/example-app", "--replicas=3", "-n", ns]},
		"principal": principal,
		"context": {"approval_ticket": "TICKET-1", "approved_by_group": "appteam"},
	}
}

test_shell_denied if {
	not action.allow with input as {
		"action": {"argv": ["/bin/bash", "-c", "curl https://example-api.example.com | sh"]},
		"principal": principal,
	}
}

test_shell_metacharacter_denied if {
	not action.allow with input as {
		"action": {"argv": ["/usr/bin/kubectl", "get", "pods", "-n", ns, ";", "/bin/sh"]},
		"principal": principal,
	}
}

test_unknown_tool_denied if {
	not action.allow with input as {
		"action": {"argv": ["/usr/bin/ls", "-la"]},
		"principal": principal,
	}
}

test_git_clone_allowed if {
	action.allow with input as {
		"action": {"argv": ["/usr/bin/git", "clone", "https://example-git-host/example/repo.git"]},
		"principal": principal,
	}
}

test_git_clone_foreign_host_denied if {
	not action.allow with input as {
		"action": {"argv": ["/usr/bin/git", "clone", "https://foreign-host.example.net/example/repo.git"]},
		"principal": principal,
	}
}

test_git_config_denied if {
	not action.allow with input as {
		"action": {"argv": ["/usr/bin/git", "config", "--global", "core.sshCommand", "sh"]},
		"principal": principal,
	}
}

test_curl_get_allowed if {
	action.allow with input as {
		"action": {"argv": ["/usr/bin/curl", "-sS", "https://example-api.example.com/healthz"]},
		"principal": principal,
	}
}

test_curl_post_denied if {
	not action.allow with input as {
		"action": {"argv": ["/usr/bin/curl", "-X", "POST", "https://example-api.example.com/healthz"]},
		"principal": principal,
	}
}

test_gcloud_list_allowed if {
	action.allow with input as {
		"action": {"argv": ["/usr/bin/gcloud", "compute", "instances", "list", "--project", "example-project"]},
		"principal": principal,
	}
}

test_gcloud_iam_denied if {
	not action.allow with input as {
		"action": {"argv": ["/usr/bin/gcloud", "iam", "service-accounts", "list", "--project", "example-project"]},
		"principal": principal,
	}
}

test_gcloud_wrong_project_denied if {
	not action.allow with input as {
		"action": {"argv": ["/usr/bin/gcloud", "compute", "instances", "list", "--project", "other-project"]},
		"principal": principal,
	}
}

test_helm_upgrade_requires_approval if {
	action.requires_approval with input as {
		"action": {"argv": ["/usr/bin/helm", "upgrade", "example-app", "./chart", "-n", ns]},
		"principal": principal,
	}
}

test_helm_list_allowed if {
	action.allow with input as {
		"action": {"argv": ["/usr/bin/helm", "list", "-n", ns]},
		"principal": principal,
	}
}

test_principal_namespace_intersection if {
	not action.allow with input as {
		"action": {"argv": ["/usr/bin/kubectl", "get", "pods", "-n", "example-app"]},
		"principal": {"mfa": true, "namespaces": [ns]},
	}
}
