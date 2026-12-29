package sandbox.common.safety

import rego.v1
import data.sandbox.common.normalize as norm

# 沙箱内禁止出现的二进制：解释器、任意执行封装、提权/逃逸/观测工具。
denied_binaries := {
	"sh", "bash", "zsh", "dash", "ksh", "csh", "fish", "ash",
	"python", "python2", "python3", "perl", "ruby", "node", "php", "java", "lua",
	"awk", "gawk", "mawk", "sed", "busybox",
	"env", "xargs", "find", "timeout", "nohup", "setsid", "nice", "ionice", "stdbuf",
	"sudo", "su", "doas", "pkexec", "setpriv", "capsh",
	"chroot", "unshare", "nsenter", "mount", "umount", "pivot_root",
	"strace", "ltrace", "gdb", "perf", "bpftool", "sysctl", "dmesg",
	"dd", "mkfs", "fdisk", "tar", "zip", "unzip", "7z",
	"nc", "ncat", "netcat", "socat", "telnet", "ftp", "tftp", "ssh", "scp", "sftp", "rsync",
	"less", "more", "vi", "vim", "nano", "emacs", "man", "crontab", "at",
	"systemctl", "service", "insmod", "modprobe", "kexec", "kexec-load",
	"docker", "podman", "ctr", "crictl", "nerdctl",
	"wget", "openssl", "gpg", "ssh-keygen",
}

# shell 元字符：execve 不经过 shell，出现这些字符通常意味着有人在试图拼接命令。
shell_metacharacters := [";", "|", "&", "\n", "\r", "$("]

deny_reasons contains msg if {
	norm.bin_name in denied_binaries
	msg := sprintf("binary is not allowed inside the sandbox: %v", [norm.bin_name])
}

deny_reasons contains msg if {
	count(norm.argv) > 0
	not startswith(norm.bin_path, "/")
	msg := "argv[0] must be an absolute path"
}

deny_reasons contains msg if {
	some tok in norm.argv
	some c in shell_metacharacters
	contains(tok, c)
	msg := sprintf("shell metacharacter is not allowed in arguments: %v", [tok])
}

deny_reasons contains msg if {
	some tok in norm.argv
	contains(tok, "\u0060")
	msg := sprintf("shell metacharacter is not allowed in arguments: %v", [tok])
}

deny_reasons contains msg if {
	norm.tool == "unknown"
	msg := sprintf("tool is not permitted in the sandbox: %v", [norm.bin_name])
}

deny_reasons contains msg if {
	declared := object.get(object.get(input, "action", {}), "tool", "")
	declared != ""
	declared != norm.tool
	msg := "declared tool does not match the executed binary"
}

deny_reasons contains msg if {
	some tok in norm.argv
	startswith(tok, "--exec=")
	msg := "--exec is not allowed"
}
