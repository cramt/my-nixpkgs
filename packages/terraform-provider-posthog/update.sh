#!/usr/bin/env bash
# Newest terraform-provider-posthog release, plus the go its go.mod asks for.
# Upstream raises the `go` line often and ahead of nixpkgs' go_latest, and
# nix-update can't see that, so 1.1.13 sat behind a "requires go >= 1.27.5"
# build failure. No-op when already current.
set -euo pipefail

sources=${1:-sources.json}
repo=PostHog/terraform-provider-posthog

# Anonymous api.github.com is 60 requests/hour per IP, shared on CI runners.
auth=()
[ -z "${GITHUB_TOKEN:-}" ] || auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
tag=$(curl -fsSL "${auth[@]}" "https://api.github.com/repos/$repo/releases/latest" | jq -er .tag_name)
latest=${tag#v}
current=$(jq -er .version "$sources")
if [ "$latest" = "$current" ]; then
  echo "terraform-provider-posthog is up to date at $current"
  exit 0
fi
echo "terraform-provider-posthog: $current -> $latest"

hash=$(nix flake prefetch --json "github:$repo/$tag" | jq -er .hash)
go=$(curl -fsSL "https://raw.githubusercontent.com/$repo/$tag/go.mod" | sed -n 's/^go \([0-9.]*\)$/\1/p')
[ -n "$go" ] || { echo "no go line in $tag's go.mod" >&2; exit 1; }
next=$(jq --arg v "$latest" --arg h "$hash" '.version = $v | .hash = $h' "$sources")
if [ "$go" != "$(jq -r .go.version <<<"$next")" ]; then
  gohash=$(nix store prefetch-file --json "https://go.dev/dl/go$go.src.tar.gz" | jq -er .hash)
  next=$(jq --arg v "$go" --arg h "$gohash" '.go = {version: $v, hash: $h}' <<<"$next")
fi
echo "  go: $(jq -c .go <<<"$next")"
printf '%s\n' "$next" >"$sources"
