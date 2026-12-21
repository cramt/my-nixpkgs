#!/usr/bin/env bash
# Newest agentsview release, with every arch's tarball hash prefetched. nix-update
# only rewrote the hash for the arch it ran on, so aarch64's went stale at the
# first bump and every bump after that failed the arm verify leg.
# No-op when already current.
set -euo pipefail

sources=${1:-sources.json}
repo=kenn-io/agentsview

# Anonymous api.github.com is 60 requests/hour per IP, shared on CI runners.
auth=()
[ -z "${GITHUB_TOKEN:-}" ] || auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
latest=$(curl -fsSL "${auth[@]}" "https://api.github.com/repos/$repo/releases/latest" | jq -er .tag_name)
latest=${latest#v}
current=$(jq -er .version "$sources")
if [ "$latest" = "$current" ]; then
  echo "agentsview is up to date at $current"
  exit 0
fi
echo "agentsview: $current -> $latest"

# Keep in sync with default.nix's arch names.
declare -A arch=([x86_64-linux]=amd64 [aarch64-linux]=arm64)
next=$(jq --arg v "$latest" '.version = $v' "$sources")
for system in $(jq -r '.hashes | keys[]' "$sources"); do
  url=https://github.com/$repo/releases/download/v$latest/agentsview_${latest}_linux_${arch[$system]}.tar.gz
  hash=$(nix store prefetch-file --json "$url" | jq -er .hash)
  echo "  $system: $hash"
  next=$(jq --arg s "$system" --arg h "$hash" '.hashes[$s] = $h' <<<"$next")
done
printf '%s\n' "$next" >"$sources"
