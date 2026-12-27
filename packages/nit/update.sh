#!/usr/bin/env bash
# Point sources.json at the newest nit release, every platform's hash
# prefetched from the exact file default.nix fetches. No-op when already current.
set -euo pipefail

sources=${1:-sources.json}
repo=sidwebworks/nit

# Anonymous api.github.com is 60 requests/hour per IP, shared on CI runners.
auth=()
[ -z "${GITHUB_TOKEN:-}" ] || auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
latest=$(curl -fsSL "${auth[@]}" "https://api.github.com/repos/$repo/releases/latest" | jq -er .tag_name)
latest=${latest#v}
current=$(jq -er .version "$sources")
if [ "$latest" = "$current" ]; then
  echo "nit is up to date at $current"
  exit 0
fi

echo "nit: $current -> $latest"
next=$(jq --arg v "$latest" '.version = $v' "$sources")
for system in $(jq -r '.files | keys[]' "$sources"); do
  file=$(jq -er --arg s "$system" '.files[$s]' "$sources")
  hash=$(nix store prefetch-file --json "https://github.com/$repo/releases/download/v$latest/$file" | jq -er .hash)
  echo "  $system: $hash"
  next=$(jq --arg s "$system" --arg h "$hash" '.hashes[$s] = $h' <<<"$next")
done
printf '%s\n' "$next" >"$sources"
