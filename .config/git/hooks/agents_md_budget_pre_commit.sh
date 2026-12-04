#!/bin/bash
set -euo pipefail

# AGENTS.md is injected into every agent prompt on every machine, alongside
# per-host rule files this repo cannot see. Cap its size here so growth fails
# at commit time and in CI instead of silently crowding out those other rules.
#
# Budget: 10,500 bytes. Raise it only together with an equal cut elsewhere in
# the always-on rules.
readonly max_bytes=10500
readonly file='AGENTS.md'

# This hook is registered in the global git config, so it runs in every
# repository. Only the dotfiles repository owns the always-on AGENTS.md.
origin=$(git remote get-url origin 2>/dev/null || true)
case "${origin%.git}" in
  */personal_dotfiles | *:personal_dotfiles) ;;
  *) exit 0 ;;
esac

# Git normally executes pre-commit hooks from the root of the repository.
# However, this explicitly ensures the CWD is the repo root.
cd "$(git rev-parse --show-toplevel)"

# Measure the staged copy: that is what the commit records. In CI nothing is
# staged, so the index matches the checked-out commit.
bytes=$(git show ":$file" | wc -c | tr -d '[:space:]')

if (( bytes > max_bytes )); then
  echo "❌ Error: $file is $bytes bytes; the budget is $max_bytes." >&2
  echo "Cut $(( bytes - max_bytes )) bytes: move task-specific detail into the" >&2
  echo "skill that owns it and leave a one-line pointer." >&2
  exit 1
fi

echo "✅ $file: $bytes / $max_bytes bytes."
