#!/usr/bin/env bash
# Follow t3code-fork: when its sources.json names another rev, re-resolve what
# only the Android build pins. No-op while the revs match. CI runs each updater
# on a clean tree, so this catches up the hourly run after a t3code-fork bump
# lands.
#
#  - .expoTemplate: expo-template-bare-minimum at the sdk-<expo major> dist-tag,
#    what `expo prebuild` would otherwise download.
#  - .bundleResHash: the fixed-output hash of the JS bundle's images
#    (passthru.bundleResHash builds the bundle, a Metro run, and prints it).
#  - verification-metadata.xml: Gradle's own lockfile. passthru.lock runs the
#    native build online and has Gradle write it (half an hour on a warm
#    machine), and does nothing when the native source is still the one the
#    lockfile records: a TypeScript-only bump keeps it. node_modules need
#    nothing here: the pnpm backend reads the fork's pnpm-lock.yaml directly.
set -euo pipefail

sources=${1:-sources.json}
dir=$(dirname "$sources")
fork=$dir/../t3code-fork/sources.json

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

expo=$(curl -fsSL "https://raw.githubusercontent.com/$repo/$rev/apps/mobile/package.json" | jq -er .dependencies.expo)
tag=sdk-$(sed 's/^[^0-9]*//; s/\..*//' <<<"$expo")
template=$(curl -fsSL https://registry.npmjs.org/expo-template-bare-minimum | jq -er --arg t "$tag" '."dist-tags"[$t]')
if [ "$template" != "$(jq -r .expoTemplate.version "$sources")" ]; then
  url=https://registry.npmjs.org/expo-template-bare-minimum/-/expo-template-bare-minimum-$template.tgz
  set_field .expoTemplate.version "$template"
  set_field .expoTemplate.hash "$(nix store prefetch-file --json "$url" | jq -er .hash)"
fi
echo "  .expoTemplate: $(jq -c .expoTemplate "$sources")"

hash=$(cat "$(nix build --no-link --print-out-paths .#t3code-fork-android.bundleResHash)")
set_field .bundleResHash "$hash"
echo "  .bundleResHash: $hash"

"$(nix build --no-link --print-out-paths .#t3code-fork-android.lock)/bin/t3code-fork-android-lock" \
  "$dir/verification-metadata.xml"
