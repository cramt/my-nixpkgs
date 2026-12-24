#!/usr/bin/env bash
# Commits each bump that built on every system its package exists on, one commit
# per package. The others stay out until a later run gets them green.
#
# A verify leg that died leaves its verdicts missing, which holds back only the
# packages that system builds. It used to stop every bump: macOS runners that
# never got scheduled kept Linux-only packages stale for two days (2026-12-22).
set -euo pipefail

bumps=$1
results=$2

verdict() { # <system> <name>
  [ -f "$results/$1" ] || return 0
  awk -v n="$2" '$1 == n { v = $2 } END { print v }' "$results/$1"
}

for patch in "$bumps"/*.patch; do
  [ -e "$patch" ] || continue
  name=$(basename "$patch" .patch)
  wanted=$(find "$results" -type f -exec awk -v n="$name" '$1 == n { print $3 }' {} + | tr ',' '\n' | sort -u)

  missing=()
  for system in $wanted; do
    v=$(verdict "$system" "$name")
    [ "$v" = ok ] || missing+=("$system=${v:-no result}")
  done
  if [ -z "$wanted" ] || [ ${#missing[@]} -gt 0 ]; then
    echo "::warning::holding back $name: ${missing[*]:-no verify leg reported on it}"
    continue
  fi

  git apply "$patch"
  git commit -qam "$(cat "$bumps/$name.msg")"
  git log --oneline -1
done
