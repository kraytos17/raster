#!/usr/bin/env bash
# Point git at .githooks. An unrelated core.hooksPath is left alone.
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
current_path="$(git config --local --get core.hooksPath || true)"

case "$current_path" in
"" | .githooks | "$repo_root/.githooks") ;;
*)
    echo "core.hooksPath is already set to '$current_path'; leaving it unchanged." >&2
    exit 1
    ;;
esac

git config --local core.hooksPath .githooks
echo "Installed the pre-commit hook (core.hooksPath=.githooks)."
