#!/usr/bin/env python3
"""Validate Agent Skills (SKILL.md) against the VS Code / agentskills.io rules.

Usage:
    python3 validate_skills.py <skill-root> [<skill-root> ...] [--quiet] [--max-errors N]

Checks per skill:
  ERROR  frontmatter missing / unterminated
  ERROR  name missing, empty, > 64 chars, illegal characters, or != parent directory name
  ERROR  description missing, empty, or > 1024 chars
  WARN   leftover pi/OpenCode-only fields (mode, allowed-tools, ...)
  WARN   relative links in the body point to missing files
  WARN   description has no trigger hint ("use when" / "使用" / "触发")

Exit code: 0 = no ERROR, 1 = at least one ERROR.
"""

import argparse
import os
import re
import sys

NAME_RE = re.compile(r"^[a-z0-9]+(?:-[a-z0-9]+)*$")
LINK_RE = re.compile(r"\[[^\]]*\]\(([^)]+)\)")
FILELINK_RE = re.compile(r"#file:([^\s)]+)")
KNOWN_FIELDS = {
    "name", "description", "argument-hint", "user-invocable",
    "disable-model-invocation", "context", "license", "metadata",
    "allowed-tools", "tools",
}
FOREIGN_FIELDS = {"mode", "allowed-tools", "tools", "model", "color", "icon"}


def parse_frontmatter(text):
    """Return (fields, raw_lines, error). Minimal YAML subset."""
    stripped = text.lstrip()
    if not stripped.startswith("---"):
        return {}, [], "no frontmatter (file must start with ---)"
    end = text.find("\n---", 3)
    if end == -1:
        return {}, [], "unterminated frontmatter"
    block = text[3:end]
    fields, raw = {}, []
    key = None
    buf = []
    for line in block.splitlines():
        raw.append(line)
        m = re.match(r"^([A-Za-z0-9_-]+):\s*(.*)$", line)
        if m and not line.startswith((" ", "\t")):
            if key and buf:
                fields[key] = " ".join(x.strip() for x in buf).strip()
            key, buf = m.group(1), [m.group(2)]
        elif key is not None:
            buf.append(line.strip())
    if key:
        fields[key] = " ".join(x.strip() for x in buf).strip()
    for k, v in list(fields.items()):
        v = v.strip()
        if v.startswith(">") or v.startswith("|") or v.startswith(">"):
            v = v.lstrip(">|-").strip()
        if len(v) >= 2 and v[0] == v[-1] and v[0] in "\"'":
            v = v[1:-1]
        fields[k] = v.strip()
    return fields, raw, None


def find_skills(root):
    out = []
    if not os.path.isdir(root):
        return out
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = [d for d in dirnames if d not in {".git", "node_modules", "__pycache__"}]
        if "SKILL.md" in filenames:
            out.append(dirpath)
    return sorted(out)


def check_skill(skill_dir):
    errors, warns, infos = [], [], []
    path = os.path.join(skill_dir, "SKILL.md")
    dirname = os.path.basename(skill_dir.rstrip(os.sep))
    try:
        text = open(path, encoding="utf-8", errors="replace").read()
    except OSError as exc:
        return ["cannot read SKILL.md: %s" % exc], [], []

    fields, raw, err = parse_frontmatter(text)
    if err:
        errors.append(err)
        return errors, warns, infos

    name = fields.get("name", "").strip()
    desc = fields.get("description", "").strip()

    if not name:
        errors.append("frontmatter has no 'name'")
    else:
        if name != dirname:
            errors.append("name '%s' != directory name '%s' (VS Code silently skips)" % (name, dirname))
        if len(name) > 64:
            errors.append("name is %d chars (> 64)" % len(name))
        if not NAME_RE.match(name):
            errors.append("name '%s' has illegal characters (lowercase letters/digits/hyphen only)" % name)
        if "/" in name or ":" in name:
            errors.append("name '%s' contains a namespace prefix" % name)

    if not desc:
        errors.append("frontmatter has no 'description'")
    elif len(desc) > 1024:
        errors.append("description is %d chars (> 1024)" % len(desc))
    else:
        low = desc.lower()
        if not any(k in low for k in ("use when", "use this", "when the user", "使用", "触发", "适用于")):
            warns.append("description has no trigger hint (add 'Use when ...')")

    for line in raw:
        m = re.match(r"^([A-Za-z0-9_-]+):", line.strip())
        if m and m.group(1) in FOREIGN_FIELDS:
            warns.append("foreign field '%s:' present (pi/OpenCode only)" % m.group(1))
        if m and m.group(1) not in KNOWN_FIELDS and not line.startswith(" "):
            warns.append("unknown field '%s:' (not in the Agent Skills spec)" % m.group(1))

    body = text[text.find("\n---", 3):]
    # ignore fenced code blocks: their links are documentation examples, not dependencies
    body_nocode = re.sub(r"```.*?```", "", body, flags=re.S)
    for target in LINK_RE.findall(body_nocode) + FILELINK_RE.findall(body_nocode):
        t = target.strip()
        if not t or t.startswith(("http://", "https://", "#", "mailto:")):
            continue
        if t.endswith("/") or any(c.isspace() or ord(c) > 127 for c in t):
            continue  # directory link or documentation placeholder, not a real dependency
        if t.startswith("~"):
            p = os.path.expanduser(t)
        elif t.startswith("/"):
            p = t
        else:
            p = os.path.normpath(os.path.join(skill_dir, t))
        if not os.path.exists(p):
            warns.append("referenced file not found: %s" % t)

    return errors, warns, infos


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("roots", nargs="+")
    ap.add_argument("--quiet", action="store_true")
    ap.add_argument("--max-errors", type=int, default=50)
    args = ap.parse_args()

    total_e = total_w = 0
    for root in args.roots:
        skills = find_skills(os.path.expanduser(root))
        print("== %s : %d skill(s)" % (root, len(skills)))
        if not skills:
            print("   (no SKILL.md found)")
            continue
        for d in skills:
            errors, warns, _ = check_skill(d)
            total_e += len(errors)
            total_w += len(warns)
            if errors or warns:
                print("  - %s" % d)
                for e in errors[:args.max_errors]:
                    print("      ERROR  %s" % e)
                for w in warns[:args.max_errors]:
                    print("      WARN   %s" % w)
    print()
    print("SUMMARY: %d error(s), %d warning(s)" % (total_e, total_w))
    return 1 if total_e else 0


if __name__ == "__main__":
    sys.exit(main())
