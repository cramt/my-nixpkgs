#!/usr/bin/env bash
# Follow t3code-fork: when its sources.json names another rev, re-resolve what
# only the Android build pins. No-op while the revs match. CI runs each updater
# on a clean tree, so this catches up the hourly run after a t3code-fork bump
# lands.
#
#  - .expoTemplate: expo-template-bare-minimum at the sdk-<expo major> dist-tag,
#    what `expo prebuild` would otherwise download, and .gradle, the Gradle
#    its wrapper names.
#  - .jsResHash: the fixed-output hash of the JS bundle's images, by building
#    with a fake hash (a Metro run, minutes).
#  - verification-metadata.xml and .lockedNativeSrc: Gradle's own lockfile,
#    and the nativeSrc it was recorded at. passthru.lock runs the native build
#    online and has Gradle write it (half an hour on a warm machine), so only
#    when nativeSrc moved: a TypeScript-only bump keeps the old one.
#    node_modules need nothing here: the pnpm backend reads the fork's
#    pnpm-lock.yaml directly.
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

expo=$(curl -fsSL "https://raw.githubusercontent.com/$repo/$rev/apps/mobile/package.json" | jq -er .dependencies.expo)
tag=sdk-$(sed 's/^[^0-9]*//; s/\..*//' <<<"$expo")
template=$(curl -fsSL https://registry.npmjs.org/expo-template-bare-minimum | jq -er --arg t "$tag" '."dist-tags"[$t]')
if [ "$template" != "$(jq -r .expoTemplate.version "$sources")" ]; then
  url=https://registry.npmjs.org/expo-template-bare-minimum/-/expo-template-bare-minimum-$template.tgz
  set_field .expoTemplate.version "$template"
  set_field .expoTemplate.hash "$(nix store prefetch-file --json "$url" | jq -er .hash)"

  # The Gradle the template's wrapper names (default.nix says why that one).
  # chief-artificer's gradle backend carries every release's hash itself.
  gradle=$(curl -fsSL "$url" | tar -xzO package/android/gradle/wrapper/gradle-wrapper.properties |
    sed -n 's|^distributionUrl=.*/gradle-\(.*\)-bin\.zip$|\1|p')
  set_field .gradle.version "$gradle"
fi
echo "  .expoTemplate: $(jq -c .expoTemplate "$sources")"
echo "  .gradle: $(jq -c .gradle "$sources")"

fake=sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
set_field .jsResHash "$fake"
got=$(nix build --no-link .#t3code-fork-android.jsRes 2>&1 | grep -oP 'got:\s+\Ksha256-\S+' || true)
if [ -z "$got" ]; then
  echo "could not resolve .jsResHash" >&2
  exit 1
fi
set_field .jsResHash "$got"
echo "  .jsResHash: $got"

nativeSrc=$(basename "$(nix eval --raw .#t3code-fork-android.nativeSrc)")
if [ "$nativeSrc" = "$(jq -r '.lockedNativeSrc // ""' "$sources")" ]; then
  echo "  verification-metadata.xml: nativeSrc unchanged ($nativeSrc), keeping it"
  exit 0
fi
echo "  verification-metadata.xml: nativeSrc moved, recording the Gradle build"
"$(nix build --no-link --print-out-paths .#t3code-fork-android.lock)/bin/t3code-fork-android-lock" \
  "$dir/verification-metadata.xml"
set_field .lockedNativeSrc "$nativeSrc"
