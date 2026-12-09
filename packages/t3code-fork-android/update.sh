#!/usr/bin/env bash
# Follow t3code-fork: when its sources.json names another rev, re-resolve what
# only the Android build pins. No-op while the revs match. CI runs each updater
# on a clean tree, so this catches up the hourly run after a t3code-fork bump
# lands.
#
#  - .expoTemplate: expo-template-bare-minimum at the sdk-<expo major> dist-tag,
#    what `expo prebuild` would otherwise download, and .gradle, the Gradle
#    its wrapper names.
#  - .pnpmDepsHash, .nativeSrcHash, .jsResHash: fixed-output hashes (the
#    mobile workspace's deps, the native build's cut of the source, the JS
#    bundle's images), each by building with a fake hash.
#  - deps.json: Gradle's lockfile. mitmCache.updateScript runs the release
#    build with network through a recording proxy and writes every file it
#    fetched. A full native build (near two hours), so only when one of its
#    inputs moved: the native source, the pnpm deps, the template or Gradle.
#    A TypeScript-only bump keeps the old one.
set -euo pipefail

sources=${1:-sources.json}
dir=$(dirname "$sources")
fork=$dir/../t3code-fork/sources.json
fake=sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=

rev=$(jq -er .rev "$fork")
repo=$(jq -r '"\(.owner)/\(.repo)"' "$fork")
current=$(jq -er .rev "$sources")
if [ "$rev" = "$current" ]; then
  echo "t3code-fork-android is up to date at $current"
  exit 0
fi
echo "t3code-fork-android: $current -> $rev"

set_field() {
  local next
  next=$(jq --arg v "$2" "$1 = \$v" "$sources")
  printf '%s\n' "$next" >"$sources"
}

set_field .rev "$rev"
before=$(jq -c '{pnpmDepsHash, nativeSrcHash, expoTemplate, gradle}' "$sources")

expo=$(curl -fsSL "https://raw.githubusercontent.com/$repo/$rev/apps/mobile/package.json" | jq -er .dependencies.expo)
tag=sdk-$(sed 's/^[^0-9]*//; s/\..*//' <<<"$expo")
template=$(curl -fsSL https://registry.npmjs.org/expo-template-bare-minimum | jq -er --arg t "$tag" '."dist-tags"[$t]')
if [ "$template" != "$(jq -r .expoTemplate.version "$sources")" ]; then
  url=https://registry.npmjs.org/expo-template-bare-minimum/-/expo-template-bare-minimum-$template.tgz
  set_field .expoTemplate.version "$template"
  set_field .expoTemplate.hash "$(nix store prefetch-file --json "$url" | jq -er .hash)"

  # The Gradle the template's wrapper names (default.nix says why that one).
  gradle=$(curl -fsSL "$url" | tar -xzO package/android/gradle/wrapper/gradle-wrapper.properties |
    sed -n 's|^distributionUrl=.*/gradle-\(.*\)-bin\.zip$|\1|p')
  if [ "$gradle" != "$(jq -r .gradle.version "$sources")" ]; then
    set_field .gradle.version "$gradle"
    set_field .gradle.hash "$(nix store prefetch-file --json \
      "https://services.gradle.org/distributions/gradle-$gradle-bin.zip" | jq -er .hash)"
  fi
fi
echo "  .expoTemplate: $(jq -c .expoTemplate "$sources")"
echo "  .gradle: $(jq -c .gradle "$sources")"

# Builds attr with a fake hash in field and takes the one Nix reports.
resolve_hash() {
  local field=$1 attr=$2 got
  set_field "$field" "$fake"
  got=$(nix build --no-link ".#t3code-fork-android.$attr" 2>&1 | grep -oP 'got:\s+\Ksha256-\S+' || true)
  if [ -z "$got" ]; then
    echo "could not resolve $field" >&2
    exit 1
  fi
  echo "  $field: $got"
  set_field "$field" "$got"
}

resolve_hash .pnpmDepsHash pnpmDeps
resolve_hash .nativeSrcHash nativeSrc
# Builds the JS bundle, which checks nativeSrcHash, so after it.
resolve_hash .jsResHash jsRes

if [ "$(jq -c '{pnpmDepsHash, nativeSrcHash, expoTemplate, gradle}' "$sources")" = "$before" ]; then
  echo "  deps.json: native inputs unchanged, keeping it"
  exit 0
fi
# Writes packages/t3code-fork-android/deps.json, relative to the repo root
# (the flake's update app runs from there).
echo "  deps.json: recording the Gradle build"
"$(nix build --no-link --print-out-paths .#t3code-fork-android.mitmCache.updateScript)"
