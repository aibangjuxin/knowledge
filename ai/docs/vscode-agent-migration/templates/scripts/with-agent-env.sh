#!/usr/bin/env bash
# with-agent-env.sh
#
# Load a local credential/env file for ONE command, without ever printing values.
# The secret stays inside the child process; only the command output is visible.
#
# Usage:
#   bash with-agent-env.sh --env-file ~/.gcp-agent.env -- gcloud container clusters list
#   bash with-agent-env.sh --env-file ~/.gcp-agent.env --list-names
#   bash with-agent-env.sh --env-file ~/.gcp-agent.env -- kubectl get ns
#
# Options:
#   --env-file FILE   file to load (default: $AGENT_ENV_FILE or ~/.agent-env.sh)
#   --list-names      print only the VARIABLE NAMES defined in the file, then exit
#   --                end of options; the rest is the command to run
#
# Design rules (why this exists):
#   * .zshrc is NOT read by non-interactive shells, so the agent cannot rely on
#     inherited environment variables.
#   * Instead the agent explicitly loads the file at the moment it is needed.
#   * Values are expanded inside the child process and are never echoed, so they
#     do not enter the chat context / model prompt.
#
# The env file should contain plain export statements, e.g.
#   export GCP_TOKEN="..."
# and must be chmod 600.

set -euo pipefail

ENV_FILE="${AGENT_ENV_FILE:-$HOME/.agent-env.sh}"
LIST_ONLY=0

while [ $# -gt 0 ]; do
  case "$1" in
    --env-file) [ $# -ge 2 ] || { echo "error: --env-file needs a path" >&2; exit 2; }
                ENV_FILE="$2"; shift 2 ;;
    --list-names) LIST_ONLY=1; shift ;;
    --) shift; break ;;
    *) break ;;
  esac
done

if [ ! -f "$ENV_FILE" ]; then
  echo "error: env file not found: $ENV_FILE" >&2
  exit 1
fi

if [ "$LIST_ONLY" -eq 1 ]; then
  # names only, never values
  grep -E '^[[:space:]]*(export[[:space:]]+)?[A-Za-z_][A-Za-z0-9_]*=' "$ENV_FILE" 2>/dev/null |
    sed -E 's/^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=.*/\2/' |
    sort -u
  exit 0
fi

# syntax check without printing the file
if ! bash -n "$ENV_FILE" 2>/dev/null; then
  echo "error: env file has shell syntax errors: $ENV_FILE" >&2
  exit 1
fi

set -a
# shellcheck disable=SC1090
. "$ENV_FILE"
set +a

if [ $# -eq 0 ]; then
  echo "error: no command given (use: -- <command> [args...])" >&2
  exit 2
fi

exec "$@"
