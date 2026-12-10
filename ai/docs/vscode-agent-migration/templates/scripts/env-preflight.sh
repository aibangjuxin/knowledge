#!/usr/bin/env bash
# Environment preflight for running AI agents (VS Code Copilot harness) on macOS.
#
# Reports only whether things EXIST. It never prints secret values.
#
# Usage: bash env-preflight.sh

set -uo pipefail

ok()   { printf '  [ OK ]   %s\n' "$*"; }
warn() { printf '  [WARN]   %s\n' "$*"; }
bad()  { printf '  [FAIL]   %s\n' "$*"; }
info() { printf '  [INFO]   %s\n' "$*"; }

echo "== 1. Platform"
printf '  os: %s (%s)\n' "$(uname -s)" "$(uname -m)"
LOGIN_SHELL="$(dscl . -read "/Users/$(whoami)" UserShell 2>/dev/null | awk '{print $2}')"
printf '  login shell: %s\n' "${LOGIN_SHELL:-unknown}"

echo
echo "== 2. Shell profiles (which files every shell reads)"
for f in "$HOME/.zshenv" "$HOME/.zprofile" "$HOME/.zshrc" "$HOME/.bashenv" "$HOME/.bashrc" "$HOME/.profile"; do
  if [ -f "$f" ]; then
    perms="$(stat -f '%Sp' "$f" 2>/dev/null || stat -c '%A' "$f" 2>/dev/null)"
    ok "$f exists ($perms)"
  else
    info "$f absent"
  fi
done
info "zsh: .zshenv is read by EVERY zsh (incl. non-interactive) -> put agent-required vars here"
info "zsh: .zshrc is read only by interactive shells -> not visible to agent shell tools"

echo
echo "== 3. CLI availability (interactive shell vs non-interactive shell)"
for cli in gcloud kubectl; do
  if command -v "$cli" >/dev/null 2>&1; then
    ok "$cli found in interactive PATH: $(command -v "$cli")"
  else
    bad "$cli NOT in interactive PATH"
  fi
done
for shell in zsh bash; do
  if command -v "$shell" >/dev/null 2>&1; then
    out="$("$shell" -c 'command -v gcloud kubectl' 2>/dev/null | tr '\n' ' ')"
    if [ -n "$out" ]; then ok "$shell -c (non-interactive, ~agent shell) sees: $out"
    else warn "$shell -c (non-interactive, ~agent shell) sees NO gcloud/kubectl -> fix PATH in ~/.zshenv or ~/.bashenv"; fi
  fi
done

echo
echo "== 4. Environment variable NAMES present (values are never printed)"
present="$(
  printenv | cut -d= -f1 | grep -Ei 'token|key|secret|proxy|gcp|kube|google|anthropic|openai|aws' | sort | tr '\n' ' '
)"
if [ -n "$present" ]; then info "present: $present"; else info "none matching the sensitive/common patterns"; fi

echo
echo "== 5. Credential files (existence + permissions only)"
for f in "$HOME/.kube/config" "$HOME/.config/gcloud/credentials.db" "$HOME/.config/gcloud/application_default_credentials.json"; do
  if [ -f "$f" ]; then
    perms="$(stat -f '%Sp' "$f" 2>/dev/null || stat -c '%A' "$f" 2>/dev/null)"
    ok "$f exists ($perms)"
    case "$perms" in
      -rw-------) : ;;
      *) warn "$f is group/world readable -> chmod 600" ;;
    esac
  else
    info "$f absent"
  fi
done

echo
echo "== 6. Plaintext secrets in shell profiles (names only)"
for f in "$HOME/.zshenv" "$HOME/.bashenv" "$HOME/.zshrc" "$HOME/.bashrc"; do
  [ -f "$f" ] || continue
  names="$(
    grep -E '^[[:space:]]*export[[:space:]]+[A-Za-z_][A-Za-z0-9_]*=' "$f" 2>/dev/null |
    sed -E 's/^[[:space:]]*export[[:space:]]+([A-Za-z_][A-Za-z0-9_]*)=.*/\1/' |
    grep -Ei 'token|key|secret|password|passwd' | sort -u | tr '\n' ' '
  )"
  if [ -n "$names" ]; then
    warn "$f exports secret-looking variables: $names"
    warn "  -> prefer Keychain / gcloud auth / official CLI login; agent should not need them"
  else
    ok "$f has no secret-looking exports"
  fi
done

echo
echo "== 7. VS Code"
if command -v code >/dev/null 2>&1; then
  ok "code CLI: $(code --version 2>/dev/null | head -1)"
else
  info "code CLI not on PATH (fine if VS Code is running)"
fi

echo
echo "Done. Reminder: everything above is existence/permission info only - no secret values."
