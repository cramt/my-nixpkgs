#!/usr/bin/env bash
# Point sources.json at the newest t3code nightly, or, when sources.json names a
# `branch` (t3code-fork), at that branch's head. No-op when already current.
#
# The src hash comes from prefetching the ref. The other hashes are fixed-output
# derivations whose hash only falls out of fetching them, so each is reset to
# the fake hash and built: the mismatch error reports the real one. Resetting
# (rather than trying the old hash) matters because a FOD whose hash didn't
# change is never refetched, so a stale hash would silently keep old content.
set -euo pipefail

sources=${1:-sources.json}
# The flake attr is the package dir's name: t3code or t3code-fork.
pkg=$(basename "$(dirname "$(realpath "$sources")")")
fake=sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
repo=$(jq -r '"\(.owner // "pingdotgg")/\(.repo // "t3code")"' "$sources")
branch=$(jq -r '.branch // ""' "$sources")

if [ -n "$branch" ]; then
  current=$(jq -er .rev "$sources")
  heads=$(git ls-remote "https://github.com/$repo" "refs/heads/$branch")
  ref=$(cut -f1 <<<"$heads")
  if [ -z "$ref" ]; then
    echo "no branch $branch on $repo" >&2
    exit 1
  fi
  if [ "$ref" = "$current" ]; then
    echo "$pkg is up to date at $current"
    exit 0
  fi
  base=$(curl -fsSL "https://raw.githubusercontent.com/$repo/$ref/apps/server/package.json" | jq -er .version)
  latest="$base-fork.${ref:0:10}"
else
  current=$(jq -er .version "$sources")
  # Captured whole, not piped to head: head closing early would SIGPIPE
  # ls-remote, which pipefail turns into a silent exit.
  tags=$(git ls-remote --tags --refs --sort=-v:refname "https://github.com/$repo" 'v*-nightly.*')
  latest=$(sed -n '1s|.*refs/tags/v||p' <<<"$tags")
  ref=v$latest
  if [ -z "$latest" ]; then
    echo "no nightly tags found on $repo" >&2
    exit 1
  fi
  if [ "$latest" = "$current" ]; then
    echo "$pkg is up to date at $current"
    exit 0
  fi
fi
echo "$pkg: $current -> $latest"

set_field() {
  local next
  next=$(jq --arg v "$2" "$1 = \$v" "$sources")
  printf '%s\n' "$next" >"$sources"
}

# Build a FOD with its hash set to $fake and write the hash nix reports.
resolve() {
  local field=$1 attr=$2 got
  set_field "$field" "$fake"
  got=$(nix build --no-link ".#$attr" 2>&1 | grep -oP 'got:\s+\Ksha256-\S+' || true)
  if [ -z "$got" ]; then
    echo "could not resolve $field from .#$attr" >&2
    exit 1
  fi
  echo "  $field: $got"
  set_field "$field" "$got"
}

set_field .version "$latest"
[ -n "$branch" ] && set_field .rev "$ref"
src=$(nix flake prefetch --json "github:$repo/$ref" | jq -er .hash)
echo "  .hash: $src"
set_field .hash "$src"

spdx=$(curl -fsSL "https://raw.githubusercontent.com/$repo/$ref/scripts/lib/third-party-licenses.ts" |
  sed -n 's/^const SPDX_LICENSE_LIST_REVISION = "\(.*\)";/\1/p')
if [ "$spdx" != "$(jq -er .spdx.rev "$sources")" ]; then
  set_field .spdx.rev "$spdx"
  resolve .spdx.hash "$pkg.spdxLicenses"
fi

# The preview browser pin is upstream's own: version plus each zip's sha256,
# which fetchurl takes verbatim, so there is nothing to resolve.
browser=$(curl -fsSL "https://raw.githubusercontent.com/$repo/$ref/apps/server/src/preview/PreviewBrowser.ts")
browser_pin() {
  awk -v key="$1" '
    $0 ~ "^  \"?" key "\"?: \\{" { found = 1 }
    found && /sha256:/ { gsub(/[^0-9a-f]/, "", $2); print $2; exit }
  ' <<<"$browser"
}
set_field .headlessShell.version "$(sed -n 's/^\(export \)\{0,1\}const VERSION = "\(.*\)";/\2/p' <<<"$browser")"
for platform in linux64 linux-arm64; do
  sha=$(browser_pin "$platform")
  if [ -z "$sha" ]; then
    echo "could not read the $platform headless shell sha256" >&2
    exit 1
  fi
  set_field ".headlessShell[\"$platform\"]" "$sha"
done
echo "  .headlessShell: $(jq -c .headlessShell "$sources")"

# The pnpm that reads the lockfile is upstream's (package.json's
# packageManager, default.nix says why), so it moves with them. Before
# pnpmDeps, which it fetches.
manager=$(curl -fsSL "https://raw.githubusercontent.com/$repo/$ref/package.json" | jq -er .packageManager)
pnpm_version=${manager#pnpm@}
pnpm_version=${pnpm_version%%+*}
if [ "$manager" = "$pnpm_version" ]; then
  echo "packageManager is $manager, not pnpm" >&2
  exit 1
fi
if [ "$pnpm_version" != "$(jq -r .pnpm.version "$sources")" ]; then
  set_field .pnpm.version "$pnpm_version"
  resolve .pnpm.srcHash "$pkg.pnpm.src"
  resolve .pnpm.cargoHash "$pkg.pnpm.cargoDeps"
fi
echo "  .pnpm: $(jq -c .pnpm "$sources")"

resolve .pnpmDepsHash "$pkg.pnpmDeps"
resolve .cargoHash "$pkg.resourceMonitor.cargoDeps"

# The Device panel's npm tools (device-tools.nix) are pinned by
# deviceToolVersions.json at the tag. Their lockfiles are regenerated only when
# a pin moves, so a bump that doesn't touch them leaves them byte-identical.
tools_dir=$(dirname "$sources")/device-tools
pins=$(curl -fsSL "https://raw.githubusercontent.com/$repo/$ref/apps/server/src/device/deviceToolVersions.json")
for name in $(jq -r 'keys[]' <<<"$pins"); do
  want=$(jq -er --arg n "$name" '.[$n]' <<<"$pins")
  dir=$tools_dir/$name
  have=$(jq -r --arg n "$name" '.dependencies[$n] // ""' "$dir/package.json" 2>/dev/null || true)
  [ "$have" = "$want" ] && continue
  echo "  device-tools $name: ${have:-none} -> $want"
  mkdir -p "$dir"
  jq -n --arg n "$name" --arg v "$want" '{private: true, dependencies: {($n): $v}}' >"$dir/package.json"
  rm -f "$dir/package-lock.json"
  (cd "$dir" && npm install --package-lock-only --ignore-scripts --no-fund --no-audit >/dev/null)
done
