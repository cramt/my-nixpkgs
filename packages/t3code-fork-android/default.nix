# The fork's Android app, under T3 Code's own identity
# (com.t3tools.t3code, FORK.md's "Car mode" in cramt/t3code), so it replaces
# the official app on the phone; Android only lets it in once that one is
# uninstalled, since it's signed with a different key. Same build
# as the fork's `vp run fork:android` (scripts/fork/build-android.ts): expo
# prebuild with T3CODE_FORK_BUILD=1, then a release assembly for arm64-v8a,
# signed with the debug key. The package is the APK itself, as microg-re.
#
# Built in three parts so a commit that only touches TypeScript, which is
# nearly every commit, costs minutes instead of the two-hour Gradle build:
#
#  - `native`: Gradle's assembleRelease without the JS bundle (fifty modules of
#    Kotlin, C++ and R8). Its source is `nativeSrc`, the repo minus the
#    JS-only trees, and its inputs are fixed-output, so its store path only
#    moves when something native does.
#  - `bundle`: what RN's createBundleReleaseJsAndAssets and expo-updates'
#    createReleaseUpdatesResources would have produced (Metro, then hermesc),
#    run without Gradle from the whole source.
#  - this package: the native APK with the bundle's assets added, realigned
#    and re-signed. Seconds.
#
# The bundle's images are Android resources, which only a Gradle build can
# link, so they reach `native` as `jsRes`, a fixed-output copy: same images,
# same path, no native rebuild. `nativeSrc` and `jsRes` are fixed-output for
# the same reason, and a fixed-output path whose hash went stale is reused
# silently, so `bundle` and this package recompute both and fail on a
# mismatch rather than ship old native code or images.
#
# Source and version are t3code-fork's, so `nix run .#update -- t3code-fork`
# moves this too. What only this build needs is pinned here and refreshed by
# `nix run .#update -- t3code-fork-android` (update.sh): sources.json (the
# mobile pnpm deps hash, the expo prebuild template and its Gradle, the
# nativeSrc and jsRes hashes) and deps.json, Gradle's lockfile for mitm-cache,
# which update.sh only re-records when nativeSrc or the deps moved.
{
  lib,
  stdenv,
  fetchurl,
  fetchPnpmDeps,
  pnpmConfigHook,
  gradle-packages,
  jdk17,
  androidenv,
  runtimeShell,
  writeShellScript,
  runCommand,
  zip,
  t3code-fork,
}: let
  sources = lib.importJSON ./sources.json;
  # pnpm and node too: the lockfile is the fork's, so is the pnpm that reads it.
  inherit (t3code-fork) src version pnpm nodejs;
  # The Gradle the template's wrapper names, not nixpkgs' gradle_9: a newer
  # Gradle embeds a newer Kotlin stdlib, which the React Native and Expo
  # settings plugins (included builds, compiled here with their own Kotlin)
  # can't read. The prebuild step checks the two still agree.
  gradle =
    (gradle-packages.mkGradle {
      inherit (sources.gradle) version hash;
      defaultJava = jdk17;
    }).wrapped;

  # The fork's devShells.android set (its flake.nix). 36 stays alongside 37 for
  # libraries that pin their own SDK (react-native-menu asks for build-tools
  # 36.0.0 in release builds).
  android = androidenv.composeAndroidPackages {
    platformVersions = ["36" "37"];
    buildToolsVersions = ["36.0.0" "37.0.0"];
    includeNDK = true;
    ndkVersions = ["27.1.12297006"];
    cmakeVersions = ["3.22.1"];
  };
  sdkRoot = "${android.androidsdk}/libexec/android-sdk";
  buildTools = "${sdkRoot}/build-tools/37.0.0";

  # expo prebuild downloads expo-template-bare-minimum@sdk-<expo major> from npm
  # unless handed a tarball. update.sh resolves the dist-tag.
  expoTemplate = fetchurl {
    url = "https://registry.npmjs.org/expo-template-bare-minimum/-/expo-template-bare-minimum-${sources.expoTemplate.version}.tgz";
    inherit (sources.expoTemplate) hash;
  };

  pnpmWorkspaces = ["@t3tools/mobile..."];

  # Named without the version: a fixed-output path is its name plus its hash,
  # and a rev in the name would move it, and `native` with it, on every
  # commit.
  pnpmDeps = fetchPnpmDeps {
    inherit pnpm src pnpmWorkspaces;
    pname = "t3code-fork-android";
    version = "mobile";
    fetcherVersion = 4;
    hash = sources.pnpmDepsHash;
  };

  # Cuts a writable copy of the repo down to what the native build reads.
  # What goes: the other apps, the mobile app's own TypeScript, the workspace
  # packages' sources, docs, tests, and the
  # vendored and tooling trees. What stays: every package.json (pnpm
  # resolves the workspace from them), the app config and its plugins and
  # scripts/lib imports, assets, the native modules under apps/mobile/modules
  # (TypeScript included, codegen reads their specs), and src/widgets, whose
  # Android layout expo-widgets bundles from inside Gradle. A file the native
  # build needs and this drops fails that build outright (Metro, prebuild or
  # Gradle can't find it); add it to the keep side here.
  stripToNative = writeShellScript "strip-to-native" ''
    set -euo pipefail
    cd "$1"
    mv apps/mobile/src/widgets widgets.keep
    for dir in apps/desktop apps/marketing apps/server apps/web apps/mobile/src \
      docs evals skills infra third-party-licenses packages/*/src; do
      [ -d "$dir" ] || continue
      find "$dir" -type f ! -name package.json -delete
      find "$dir" -depth -type d -empty -delete
    done
    mkdir -p apps/mobile/src
    mv widgets.keep apps/mobile/src/widgets
    find . -type f \( -name '*.test.ts' -o -name '*.test.tsx' -o -name '*.test.mjs' -o -name '*.test.js' \) -delete
    rm -f ./*.md
    # Vendored references and tooling config, outside the workspace.
    rm -rf .repos .github .agents .claude .cursor .devcontainer .macroscope .vscode \
      .vite-hooks .coderabbit.config.ts .task-cache.json .vercelignore
  '';

  nativeSrc = runCommand "t3code-fork-android-native-src" {
    outputHashMode = "recursive";
    outputHashAlgo = "sha256";
    outputHash = sources.nativeSrcHash;
  } ''
    cp -r ${src} $out
    chmod -R u+w $out
    ${stripToNative} $out
  '';

  # The bundle's images: see the header for why they're fixed-output.
  jsRes = runCommand "t3code-fork-android-js-res" {
    outputHashMode = "recursive";
    outputHashAlgo = "sha256";
    outputHash = sources.jsResHash;
  } "cp -r ${bundle}/res $out";

  # What the native and bundle builds share: the pnpm install, build-android.ts'
  # environment and expo prebuild, leaving the shell in apps/mobile.
  common = {
    inherit pnpmDeps pnpmWorkspaces;

    nativeBuildInputs = [
      nodejs
      pnpm
      pnpmConfigHook
    ];

    env = {
      ANDROID_HOME = sdkRoot;
      ANDROID_SDK_ROOT = sdkRoot;
      ANDROID_NDK_ROOT = "${sdkRoot}/ndk/27.1.12297006";
      JAVA_HOME = jdk17.home;
      # No Clerk or relay keys: FORK.md says the fork build goes without T3
      # Connect.
      T3CODE_FORK_BUILD = "1";
      APP_VARIANT = "production";
      MOBILE_VERSION_POLICY = "appVersion";
      T3CODE_IOS_PERSONAL_TEAM = "0";
      EXPO_NO_GIT_STATUS = "1";
      EXPO_OFFLINE = "1";
      CI = "1";
      NODE_ENV = "production";
    };

    home = ''
      export HOME=$(mktemp -d)
      # Java takes user.home from passwd, which the update script's bwrap lacks.
      export ANDROID_USER_HOME=$HOME/.android
    '';

    prebuild = ''
      export pnpm_config_verify_deps_before_run=false
      # pnpmConfigHook only patches the root's.
      patchShebangs apps/mobile/node_modules/.bin

      cd apps/mobile
      node_modules/.bin/expo prebuild --clean --platform android --no-install --template ${expoTemplate}

      if ! grep -q 'gradle-${gradle.version}-bin.zip' android/gradle/wrapper/gradle-wrapper.properties; then
        echo "error: the prebuild template wants another Gradle than ${gradle.version}, rerun update.sh" >&2
        exit 1
      fi
    '';
  };

  native = stdenv.mkDerivation (finalAttrs: {
    pname = "t3code-fork-android-native";
    version = "0";
    src = nativeSrc;
    inherit (common) pnpmDeps pnpmWorkspaces env;

    mitmCache = gradle.fetchDeps {
      pkg = finalAttrs.finalPackage;
      data = ./deps.json;
      # Ninja runs every CMake step through /bin/sh, which the build sandbox
      # has and the update script's bwrap doesn't. Drop once nixpkgs'
      # gradle/update-deps.nix binds /bin/sh itself.
      bwrapFlags = ''--ro-bind "$PWD" "$PWD" --ro-bind ${runtimeShell} /bin/sh'';
    };
    # Recorded by running the real build, not nixpkgs' default nixDownloadDeps:
    # AGP and the RN plugin resolve tools (R8, prefab, hermes) inside task
    # actions, which resolving configurations up front misses.
    gradleUpdateTask = finalAttrs.gradleBuildTask;
    gradleBuildTask = "app:assembleRelease";
    gradleFlags = [
      "-PreactNativeArchitectures=arm64-v8a"
      # AGP's aapt2 comes from Maven as a generic-linux binary that can't run
      # here; the SDK's is patched. Same override as the fork's dev shell.
      "-Pandroid.aapt2FromMavenOverride=${buildTools}/aapt2"
      # The Kotlin compile daemon spins a core in its Timer thread under the
      # update script's bwrap and takes minutes per tiny plugin; it's one
      # build either way, so compile inside Gradle's own JVM. No upstream issue
      # found; try dropping it (and the jvmargs bump in preConfigure) when the
      # Kotlin Gradle plugin moves past 2.2.
      "-Pkotlin.compiler.execution.strategy=in-process"
      # Release lint (lintVital*, which assembleRelease runs in every module)
      # reads Google's live indexes: the Play SDK Index
      # (dl.google.com/play-sdk/index/snapshot.gz) and Google Maven's
      # master-index and group-index files. Unversioned URLs that change under
      # their recorded hashes, so deps.json went stale with no upstream change.
      # Lint adds nothing to the APK; the fork's own builds still run it.
      "-x"
      "lintVitalAnalyzeRelease"
      "-x"
      "lintVitalReportRelease"
      "-x"
      "lintVitalRelease"
    ];

    nativeBuildInputs = common.nativeBuildInputs ++ [gradle jdk17];

    preConfigure = ''
      ${common.home}
      # In-process Kotlin (see gradleFlags) compiles every module inside
      # Gradle's JVM, which outgrows the app's 1 GiB metaspace cap.
      gradleFlagsArray+=("-Dorg.gradle.jvmargs=-Xmx8g -XX:MaxMetaspaceSize=4g")
    '';

    preBuild = ''
      ${common.prebuild}
      # Prebuild copies the template's debug key, the same public one React
      # Native has shipped for years. Pinned here so a template that ever
      # changes it can't change the signer, which Android would refuse as
      # an upgrade of the installed app.
      install -m644 ${./debug.keystore} android/app/debug.keystore
      cp -r --no-preserve=mode ${jsRes}/. android/app/src/main/res/
      # `bundle` makes what these two would, from the whole source. Disabled
      # rather than excluded with -x: their outputs are registered as generated
      # source directories, and AGP fails querying a task that isn't in the
      # graph at all, where a skipped one just leaves its directory empty.
      cat >> android/app/build.gradle <<'EOF'

      tasks.configureEach {
        if (it.name in ["createBundleReleaseJsAndAssets", "createReleaseUpdatesResources"]) it.enabled = false
      }
      EOF
      cd android
    '';

    installPhase = ''
      runHook preInstall
      cp app/build/outputs/apk/release/app-release.apk $out
      runHook postInstall
    '';

    dontFixup = true;
  });

  bundle = stdenv.mkDerivation {
    pname = "t3code-fork-android-bundle";
    inherit version src;
    inherit (common) pnpmDeps pnpmWorkspaces env nativeBuildInputs;

    preConfigure = common.home;

    # sources.json's hashes are only right for the rev they were resolved at,
    # and a fixed-output path with a stale hash is reused silently: a
    # t3code-fork bump without this package's update would build old deps
    # against new code. Checked here rather than with an eval-time assert,
    # which would take the flake's whole package set (and so `nix run
    # .#update`, which mends it) down with it.
    postPatch = ''
      if [[ ${lib.escapeShellArg sources.rev} != ${lib.escapeShellArg src.rev} ]]; then
        echo "error: sources.json is for ${sources.rev}, t3code-fork is at ${src.rev}; run nix run .#update -- t3code-fork-android" >&2
        exit 1
      fi
      cp -r ${src} "$NIX_BUILD_TOP/native-src"
      chmod -R u+w "$NIX_BUILD_TOP/native-src"
      ${stripToNative} "$NIX_BUILD_TOP/native-src"
      if ! diff -r "$NIX_BUILD_TOP/native-src" ${nativeSrc} >&2; then
        echo "error: nativeSrcHash is stale; run nix run .#update -- t3code-fork-android" >&2
        exit 1
      fi
      rm -rf "$NIX_BUILD_TOP/native-src"
    '';

    # RN's BundleHermesCTask and expo-updates' CreateUpdatesResourcesTask, with
    # the arguments the template's react {} block gives them. A config plugin
    # that sets any of those knobs would change these commands, so that's an
    # error until it's mirrored here.
    buildPhase = ''
      runHook preBuild
      ${common.prebuild}
      if grep -nE '^\s*(hermesFlags|extraPackagerArgs|bundleAssetName|bundleConfig|nodeExecutableAndArgs|debuggableVariants|entryFile|enableBundleCompression)\s*=' android/app/build.gradle |
        grep -vE 'resolveAppEntry|android.enableBundleCompression'; then
        echo "error: android/app/build.gradle sets a bundling knob above; mirror it in the bundle build" >&2
        exit 1
      fi

      entry=$(node -e "require('expo/scripts/resolveAppEntry')" "$PWD" android absolute)
      cli=$(node --print "require.resolve('@expo/cli', { paths: [require.resolve('expo/package.json')] })")
      hermesc=$(dirname "$(node --print "require.resolve('hermes-compiler/package.json', { paths: [require.resolve('react-native/package.json')] })")")/hermesc/linux64-bin/hermesc
      updates=$(node -e "console.log(require('path').dirname(require.resolve('expo-updates/package.json')))")

      mkdir -p build/assets build/res build/maps
      node "$cli" export:embed --platform android --dev false --reset-cache \
        --entry-file "$entry" \
        --bundle-output build/assets/index.android.bundle \
        --assets-dest build/res \
        --sourcemap-output build/maps/index.android.bundle.packager.map \
        --minify false --verbose
      "$hermesc" -w -emit-binary -max-diagnostic-width=80 \
        -out build/index.android.bundle.hbc build/assets/index.android.bundle -O -output-source-map
      mv build/index.android.bundle.hbc build/assets/index.android.bundle

      node "$updates/utils/build/createUpdatesResources.js" android "$PWD" "$PWD/build/assets" all "$entry" production
      runHook postBuild
    '';

    installPhase = ''
      mkdir -p $out
      cp -r build/assets build/res $out/
    '';

    dontFixup = true;
  };
in
  stdenv.mkDerivation {
    pname = "t3code-fork-android";
    inherit version;
    dontUnpack = true;

    nativeBuildInputs = [zip jdk17];

    buildPhase = ''
      runHook preBuild
      if ! diff -r ${bundle}/res ${jsRes} >&2; then
        echo "error: jsResHash is stale; run nix run .#update -- t3code-fork-android" >&2
        exit 1
      fi

      cp ${native} unsigned.apk
      chmod u+w unsigned.apk
      cp -r --no-preserve=mode ${bundle}/assets assets
      find assets -exec touch -d @315532800 {} +
      # RN keeps the bundle stored (the template's enableBundleCompression
      # defaults off) so Hermes can map it in place; the rest deflates as AGP
      # would.
      zip -X -0 unsigned.apk assets/*.bundle
      zip -X -r unsigned.apk assets -x 'assets/*.bundle'

      # Page-aligns the uncompressed .so files (16 KiB pages) as AGP does.
      ${buildTools}/zipalign -P 16 -f 4 unsigned.apk aligned.apk
      ${buildTools}/apksigner sign \
        --ks ${./debug.keystore} --ks-key-alias androiddebugkey \
        --ks-pass pass:android --key-pass pass:android \
        --out signed.apk aligned.apk
      ${buildTools}/apksigner verify signed.apk
      runHook postBuild
    '';

    installPhase = ''
      cp signed.apk $out
    '';

    dontFixup = true;

    passthru = {
      packageName = "com.t3tools.t3code";
      inherit android expoTemplate native bundle nativeSrc jsRes pnpmDeps;
      inherit (native) mitmCache;
    };

    meta = {
      description = "T3 Code's Android app as Alex's fork builds it, with car mode for Android Auto";
      homepage = "https://github.com/cramt/t3code/blob/main/FORK.md";
      license = lib.licenses.mit;
      sourceProvenance = with lib.sourceTypes; [
        fromSource
        binaryBytecode # Gradle's Maven deps
        binaryNativeCode # hermesc (prebuilt in node_modules), the NDK
      ];
      # The APK is arm64 whatever builds it; the toolchain is x86_64-only
      # (the Android SDK's build-tools and NDK).
      platforms = ["x86_64-linux"];
    };
  }
