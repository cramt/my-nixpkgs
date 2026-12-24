#!/usr/bin/env bash
# Builds each bump from bump.sh on this machine's system, one patch at a time
# against a clean tree, and records "<name> ok|fail|skip <systems>" in
# $2/<system>. <systems> is every system the bumped package exists on, comma
# separated: commit.sh needs an ok from each, and any one leg can tell it which
# those are when another never ran. skip is a package this system can't build
# (steamlink on x86). Exits nonzero if anything failed, after trying the rest.
set -euo pipefail

bumps=$1
results=$2
mkdir -p "$results"
system=$(nix eval --raw --impure --expr builtins.currentSystem)
# A package's checks are the ones named after it (t3code-module for t3code):
# a bump that breaks nixosModules.t3code fails like a bump that breaks the build.
checks=$(nix eval --json ".#checks.$system" --apply builtins.attrNames)

status=0
for patch in "$bumps"/*.patch; do
  [ -e "$patch" ] || continue
  name=$(basename "$patch" .patch)
  git apply "$patch"
  if ! systems=$(nix eval --raw .#packages --apply \
    "ps: builtins.concatStringsSep \",\" (builtins.filter (s: ps.\${s} ? \"$name\") (builtins.attrNames ps))"); then
    # The bump broke evaluation, so it can't say where it belongs.
    systems=$system
    result=fail
    status=1
  elif [[ ",$systems," != *",$system,"* ]]; then
    result=skip
  elif nix build -L --no-link ".#packages.$system.$name" \
    $(jq -r --arg n "$name" --arg s "$system" '.[] | select(startswith($n + "-")) | ".#checks.\($s).\(.)"' <<<"$checks"); then
    result=ok
  else
    result=fail
    status=1
  fi
  git checkout -q -- .
  echo "$name $result $systems" | tee -a "$results/$system"
done
exit $status
