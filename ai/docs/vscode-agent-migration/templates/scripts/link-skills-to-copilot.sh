#!/usr/bin/env bash
# Build a symlink farm that exposes skills from one or more source roots inside a
# VS Code Copilot harness skill directory (default: ~/.copilot/skills).
#
# Usage:
#   link-skills-to-copilot.sh --from SRC [--from SRC ...] [--to DEST]
#                            [--include NAME ...] [--exclude NAME ...]
#                            [--copy] [--force] [--prune] [--dry-run]
#
# Examples:
#   link-skills-to-copilot.sh --from ~/.pi/agent/skills --dry-run
#   link-skills-to-copilot.sh --from ~/.pi/agent/skills --to ~/.copilot/skills
#   link-skills-to-copilot.sh --from ~/git/knowledge/skills/.agents/skills \
#       --include gcloud --include gke-observability
#
# Notes:
#   * default mode is symlink (source stays the single source of truth)
#   * --copy is the fallback if the editor does not follow directory symlinks
#   * source directories are never modified

set -euo pipefail

FROM=()
TO="$HOME/.copilot/skills"
INCLUDE=()
EXCLUDE=()
MODE="link"
DRY_RUN=0
FORCE=0
PRUNE=0

die() { printf 'error: %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
  case "$1" in
    --from) [ $# -ge 2 ] || die "--from needs a directory"; FROM+=("$2"); shift 2 ;;
    --to)   [ $# -ge 2 ] || die "--to needs a directory"; TO="$2"; shift 2 ;;
    --include) [ $# -ge 2 ] || die "--include needs a name"; INCLUDE+=("$2"); shift 2 ;;
    --exclude) [ $# -ge 2 ] || die "--exclude needs a name"; EXCLUDE+=("$2"); shift 2 ;;
    --copy) MODE="copy"; shift ;;
    --force) FORCE=1; shift ;;
    --prune) PRUNE=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
done

if [ ${#FROM[@]} -eq 0 ]; then die "at least one --from is required"; fi

has() {
  local needle="$1"; shift
  local item
  for item in "$@"; do [ "$item" = "$needle" ] && return 0; done
  return 1
}

for src in "${FROM[@]}"; do
  [ -d "$src" ] || { printf 'skip (missing): %s\n' "$src"; continue; }
  find "$src" -name SKILL.md -not -path '*/.git/*' -not -path '*/node_modules/*' 2>/dev/null |
  while read -r skill_md; do
    dir="$(dirname "$skill_md")"
    name="$(basename "$dir")"
    if [ ${#INCLUDE[@]} -gt 0 ] && ! has "$name" "${INCLUDE[@]}"; then continue; fi
    if [ ${#EXCLUDE[@]} -gt 0 ] && has "$name" "${EXCLUDE[@]}"; then continue; fi

    target="$TO/$name"
    if [ -e "$target" ] || [ -L "$target" ]; then
      if [ "$FORCE" -eq 0 ]; then
        printf 'exists (skip): %s\n' "$target"
        continue
      fi
      if [ "$DRY_RUN" -eq 0 ]; then rm -rf "$target"; fi
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
      printf 'plan  %-8s %s -> %s\n' "$MODE" "$dir" "$target"
      continue
    fi
    mkdir -p "$TO"
    if [ "$MODE" = "copy" ]; then
      cp -R "$dir" "$target"
      printf 'copy  %s -> %s\n' "$dir" "$target"
    else
      ln -s "$dir" "$target"
      printf 'link  %s -> %s\n' "$dir" "$target"
    fi
  done
done

if [ "$PRUNE" -eq 1 ] && [ "$DRY_RUN" -eq 0 ] && [ -d "$TO" ]; then
  find "$TO" -maxdepth 1 -type l ! -exec test -e {} \; -print -delete | sed 's/^/prune broken: /'
fi

printf 'done. target=%s mode=%s\n' "$TO" "$MODE"
