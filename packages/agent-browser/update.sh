#!/usr/bin/env bash
# Newest agent-browser on npm: the main tarball (skills) and each platform's
# @agent-browser/<package> (the native binary), all prefetched here so every
# arch's hash moves together. No-op when already current.
set -euo pipefail

sources=${1:-sources.json}
registry=https://registry.npmjs.org

latest=$(curl -fsSL "$registry/agent-browser/latest" | jq -er .version)
current=$(jq -er .version "$sources")
if [ "$latest" = "$current" ]; then
  echo "agent-browser is up to date at $current"
  exit 0
fi
echo "agent-browser: $current -> $latest"

hash=$(nix store prefetch-file --json "$registry/agent-browser/-/agent-browser-$latest.tgz" | jq -er .hash)
next=$(jq --arg v "$latest" --arg h "$hash" '.version = $v | .hash = $h' "$sources")
for system in $(jq -r '.native | keys[]' "$sources"); do
  package=$(jq -er --arg s "$system" '.native[$s].package' "$sources")
  hash=$(nix store prefetch-file --json "$registry/@agent-browser/$package/-/$package-$latest.tgz" | jq -er .hash)
  echo "  $system: $hash"
  next=$(jq --arg s "$system" --arg h "$hash" '.native[$s].hash = $h' <<<"$next")
done
printf '%s\n' "$next" >"$sources"
