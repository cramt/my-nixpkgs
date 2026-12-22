# The fork's Android app, under T3 Code's own identity
# (com.t3tools.t3code, FORK.md's "Car mode" in cramt/t3code), so it replaces
# the official app on the phone; Android only lets it in once that one is
# uninstalled, since it's signed with a different key. Same build
# as the fork's `vp run fork:android` (scripts/fork/build-android.ts): expo
# prebuild with T3CODE_FORK_BUILD=1, then a release assembly for arm64-v8a,
# signed with the debug key. The package is the APK itself, as microg-re.
#
# Built with chief-artificer (cramt/pnpm2nix), from the fork's own lockfiles:
#
#  - node_modules come from the fork's pnpm-lock.yaml through the pnpm
#    backend: one fetch and one cell per package, so a dependency bump
#    rebuilds that package's cells and not a whole pnpmDeps blob. The app
#    builds with them materialized (a real node_modules/.pnpm), since expo's
#    settings.gradle includes Gradle plugins from require.resolve'd paths
#    and Gradle writes into those.
#  - Gradle's dependencies come from verification-metadata.xml here, the
#    lockfile Gradle writes itself, through the android backend: one
#    fetchurl per artifact, an offline Maven repo, Gradle --offline.
#
# Built in three parts so a commit that only touches TypeScript, which is
# nearly every commit, costs minutes instead of the half-hour Gradle build:
#
#  - `native`: Gradle's assembleRelease without the JS bundle (fifty modules of
#    Kotlin, C++ and R8), from `nativeSrc` and expo prebuild's output
#    (`prebuilt`, from nativeSrc too). nativeSrc is a filtered builtins.path,
#    addressed by its content: a TypeScript-only commit gives the same path,
#    and native stays cached.
#  - `bundle`: what RN's createBundleReleaseJsAndAssets and expo-updates'
#    createReleaseUpdatesResources would have produced (Metro, then hermesc),
#    run without Gradle from `mobileSrc`: the mobile app's closure, not the
#    repo, so other apps' commits don't touch it either.
#  - this package: the native APK with the bundle's assets added, realigned
#    and re-signed. Seconds.
#
# The bundle's images are Android resources, which only a Gradle build can
# link, so they reach `native` as `jsRes`, a fixed-output copy: same images,
# same path, no native rebuild. A fixed-output path whose hash went stale is
# reused silently, so this package recomputes it and fails on a mismatch
# rather than ship old images. `prebuilt` (expo prebuild's android/) and
# `lockTree` are what the lock step runs Gradle in.
#
# Source and version are t3code-fork's, so `nix run .#update -- t3code-fork`
# moves this too. update.sh re-resolves the expo template, jsResHash, and
# re-records the Gradle lockfile when `nativeSrc` moved.
{
  lib,
  stdenv,
  fetchurl,
  runCommand,
  writeShellApplication,
  zip,
  jdk17,
  chief-artificer,
  t3code-fork,
}: let
  sources = lib.importJSON ./sources.json;
  # pnpm and node too: the lockfile is the fork's, so is the pnpm that reads it.
  inherit (t3code-fork) src version pnpm nodejs;

  # expo prebuild downloads expo-template-bare-minimum@sdk-<expo major> from npm
  # unless handed a tarball. update.sh resolves the dist-tag.
  expoTemplate = fetchurl {
    url = "https://registry.npmjs.org/expo-template-bare-minimum/-/expo-template-bare-minimum-${sources.expoTemplate.version}.tgz";
    inherit (sources.expoTemplate) hash;
  };

  # The fork's devShells.android set (its flake.nix). 36 stays alongside 37 for
  # libraries that pin their own SDK (react-native-menu asks for build-tools
  # 36.0.0 in release builds). The first build-tools entry supplies aapt2.
  sdk = {
    # The SDK is unfree and under Google's license; accepted for this build
    # as nixpkgs' android_sdk.accept_license is in this flake.
    acceptAndroidSdkLicense = true;
    platforms = ["37" "36"];
    buildTools = ["37.0.0" "36.0.0"];
    ndk = ["27.1.12297006"];
    cmake = ["3.22.1"];
  };

  # build-android.ts' environment. No Clerk or relay keys: FORK.md says the
  # fork build goes without T3 Connect.
  appEnv = {
    T3CODE_FORK_BUILD = "1";
    APP_VARIANT = "production";
    MOBILE_VERSION_POLICY = "appVersion";
    T3CODE_IOS_PERSONAL_TEAM = "0";
    EXPO_NO_GIT_STATUS = "1";
    EXPO_OFFLINE = "1";
    CI = "1";
    NODE_ENV = "production";
    JAVA_HOME = jdk17.home;
  };

  prebuildLines = ''
    cd apps/mobile
    node_modules/.bin/expo prebuild --clean --platform android --no-install --template ${expoTemplate}
    # Prebuild copies the template's debug key, the same public one React
    # Native has shipped for years. Pinned here so a template that ever
    # changes it can't change the signer, which Android would refuse as an
    # upgrade of the installed app.
    install -m644 ${./debug.keystore} android/app/debug.keystore
  '';

  workspace = chief-artificer.pnpm.mkWorkspace {
    workspace = src;
    inherit nodejs pnpm;
    # Root files a build reads: the workspace manifest and the tsconfigs the
    # mobile config extends. An allowlist, so a README or another app's
    # config at the root moves nothing here.
    rootSrc = ["package.json" "pnpm-workspace.yaml" "tsconfig.base.json" "tsconfig.effect.json" "third-party-licenses.config.json"];
    appSrc = _: mobileSrc;
    # pnpm install --offline never ran the root's `prepare` (vp config) here.
    prepareWorkspacePackages = false;
    apps = [
      {
        name = "t3code-fork-android";
        inherit version;
        path = "apps/mobile";
        materializeNodeModules = true;
        buildEnv = appEnv;
      }
    ];
  };

  # What only the bundle reads from outside the mobile closure: the
  # third-party license generator metro.config.js loads
  # (scripts/lib/third-party-licenses.ts, third-party-licenses.config.json)
  # with the SPDX templates and the device tool versions it stamps notices
  # with, and the iOS speech engine fingerprint.config.js adds to the
  # expo-updates fingerprint. nativeSrc never sees them.
  bundleInputs = [
    "scripts/lib/third-party-licenses.ts"
    "third-party-licenses"
    "third-party-licenses.config.json"
    "apps/server/src/device/deviceToolVersions.json"
    "native/apple-speech/AppleSpeechEngine.swift"
  ];

  # The mobile app's closure: apps/mobile, the workspace packages it reaches
  # (srcFor follows its workspace: deps' runtime deps), and what it reads
  # from outside it: two scripts/lib helpers its app config imports (node
  # builtins only), the brand icons at the root, and libghostty-vt's headers. Nothing else in the repo, so a
  # change to apps/web or apps/desktop builds nothing here. nativeSrc is cut
  # from this; the bundle's source adds bundleInputs on top.
  closureSrc = include:
    workspace.srcFor {
      path = "apps/mobile";
      # libghostty-vt's headers: modules/t3-terminal's CMakeLists.txt reaches
      # them at the repo root from the module's in-repo path.
      include = ["scripts/lib/brand-assets.ts" "scripts/lib/public-config.ts" "assets" "native/libghostty-vt"] ++ include;
    };
  # A file the bundle reads and this leaves out fails the build outright
  # (ENOENT); add it to bundleInputs or the list above. The root config file
  # comes in through rootSrc.
  mobileSrc = closureSrc (lib.remove "third-party-licenses.config.json" bundleInputs);

  app = workspace.apps.t3code-fork-android;

  # expo prebuild's android/, from nativeSrc: prebuild reads the app config,
  # its plugins and the native modules, never the app's TypeScript, so this
  # stays cached across TypeScript-only commits. native, bundle and the lock
  # step all start from it rather than prebuilding again.
  prebuilt = app.overrideAttrs {
    pname = "t3code-fork-android-prebuilt";
    version = "0";
    src = nativeSrc;
    buildPhase = ''
      runHook preBuild
      ${prebuildLines}
      runHook postBuild
    '';
    installPhase = ''
      cp -r android $out
    '';
  };

  # Drops prebuilt's android/ into apps/mobile and turns off the two tasks
  # `bundle` replaces. Disabled rather than excluded with -x: their outputs
  # are registered as generated source directories, and AGP fails querying a
  # task that isn't in the graph at all, where a skipped one just leaves its
  # directory empty. Leaves the shell in apps/mobile/android.
  nativeSetupLines = ''
    cp -r --no-preserve=mode ${prebuilt} apps/mobile/android
    cat >> apps/mobile/android/app/build.gradle <<'EOF'

    tasks.configureEach {
      if (it.name in ["createBundleReleaseJsAndAssets", "createReleaseUpdatesResources"]) it.enabled = false
    }
    EOF
    cd apps/mobile/android
  '';

  # What native builds in, with its materialized node_modules, for the lock
  # step to run Gradle online in. From nativeSrc too, so update.sh only
  # re-records the lockfile when nativeSrc moved. Only `lock` builds it.
  lockTree = app.overrideAttrs {
    pname = "t3code-fork-android-lock-tree";
    version = "0";
    src = nativeSrc;
    buildPhase = ''
      runHook preBuild
      ${nativeSetupLines}
      runHook postBuild
    '';
    installPhase = ''
      cd "$NIX_BUILD_TOP/source"
      cp -a . $out
    '';
  };

  gradleEnv = chief-artificer.android.mkGradleEnv {
    src = prebuilt;
    # The Gradle the template's wrapper names, pinned in sources.json rather
    # than read from `prebuilt`, which would run a prebuild at eval time. A
    # newer Gradle embeds a newer Kotlin stdlib, which the React Native and
    # Expo settings plugins (included builds, compiled with their own Kotlin)
    # can't read.
    gradle = chief-artificer.gradle.mkGradle {
      inherit (sources.gradle) version;
      jdk = jdk17;
    };
    verificationMetadata = ./verification-metadata.xml;
    inherit sdk;
    tasks = ["app:assembleRelease"];
    flags = [
      "-PreactNativeArchitectures=arm64-v8a"
      # The Kotlin compile daemon spins a core in its Timer thread under a
      # sandbox and takes minutes per tiny plugin; it's one build either way,
      # so compile inside Gradle's own JVM. No upstream issue found; try
      # dropping it (and the jvmargs bump) when the Kotlin Gradle plugin moves
      # past 2.2.
      "-Pkotlin.compiler.execution.strategy=in-process"
      # In-process Kotlin compiles every module inside Gradle's JVM, which
      # outgrows the app's 1 GiB metaspace cap.
      "-Dorg.gradle.jvmargs=-Xmx8g -XX:MaxMetaspaceSize=4g"
      # Release lint (lintVital*, which assembleRelease runs in every module)
      # reads Google's live indexes: the Play SDK Index
      # (dl.google.com/play-sdk/index/snapshot.gz) and Google Maven's
      # master-index and group-index files. Unversioned URLs that change under
      # any recorded hash, so no lockfile can pin them. Lint adds nothing to
      # the APK; the fork's own builds still run it.
      "-x"
      "lintVitalAnalyzeRelease"
      "-x"
      "lintVitalReportRelease"
      "-x"
      "lintVitalRelease"
    ];
    # Gradle's bundle task runs expo, which reads the app config.
    env = appEnv // {ANDROID_NDK_ROOT = "${(chief-artificer.android.mkSdk sdk).root}/ndk/27.1.12297006";};
    # Autolinking, codegen and the JS bundle run node.
    lockInputs = [nodejs];
    # Expo ships its modules precompiled, as a local-maven-repo inside each
    # expo-* package; Gradle reads those from node_modules, no remote has them.
    localArtifacts = a: a.group == "host.exp.exponent" || lib.hasPrefix "expo.modules." a.group;
  };

  # The mobile closure cut down to what the native build reads: everything
  # but the app's own TypeScript (src/, bar src/widgets, whose Android layout
  # expo-widgets bundles from inside Gradle), the workspace packages' src/,
  # tests, and bundleInputs. Every package.json stays (pnpm resolves the workspace from
  # them), and so do the app config, its plugins, assets and the native
  # modules under apps/mobile/modules (TypeScript included, codegen reads
  # their specs). A filtered builtins.path is addressed by its content, so a
  # commit outside this cut leaves the path, and `native`, as they were. A
  # file the native build needs and this drops fails that build outright
  # (prebuild or Gradle can't find it); add it to the keep side here.
  nativeSrc = let
    # The closure without bundleInputs; rootSrc's license config is the one
    # root file the native build never reads.
    nativeClosure = builtins.path {
      path = closureSrc [];
      name = "t3code-fork-android-native-closure";
      filter = path: _: baseNameOf path != "third-party-licenses.config.json";
    };
    under = dir: rel: rel == dir || lib.hasPrefix "${dir}/" rel;
    isTypeScriptSrc = rel:
      (under "apps/mobile/src" rel && !(under "apps/mobile/src/widgets" rel))
      || builtins.match "packages/[^/]+/src(/.*)?" rel != null;
    isTest = rel: builtins.match ".*\\.test\\.(ts|tsx|mjs|js)" rel != null;
  in
    builtins.path {
      path = nativeClosure;
      name = "t3code-fork-android-native-src";
      filter = path: type: let
        rel = lib.removePrefix "${toString nativeClosure}/" (toString path);
      in
        type == "directory"
        || baseNameOf rel == "package.json"
        || !(isTypeScriptSrc rel || isTest rel);
    };

  # The bundle's images: see the header for why they're fixed-output.
  jsRes = runCommand "t3code-fork-android-js-res" {
    outputHashMode = "recursive";
    outputHashAlgo = "sha256";
    outputHash = sources.jsResHash;
  } "cp -r ${bundle}/res $out";

  # Named without the version, from nativeSrc: a rev in the name or a path
  # from the full source would move this on every commit.
  native = app.overrideAttrs (old: {
    pname = "t3code-fork-android-native";
    version = "0";
    src = nativeSrc;
    nativeBuildInputs = old.nativeBuildInputs ++ [gradleEnv.offlineGradle];

    buildPhase = ''
      runHook preBuild
      ${nativeSetupLines}
      cp -r --no-preserve=mode ${jsRes}/. app/src/main/res/
      gradle app:assembleRelease
      runHook postBuild
    '';

    installPhase = ''
      cp app/build/outputs/apk/release/app-release.apk $out
    '';
  });

  bundle = app.overrideAttrs {
    pname = "t3code-fork-android-bundle";

    # RN's BundleHermesCTask and expo-updates' CreateUpdatesResourcesTask, with
    # the arguments the template's react {} block gives them. A config plugin
    # that sets any of those knobs would change these commands, so that's an
    # error until it's mirrored here.
    buildPhase = ''
      runHook preBuild
      cp -r --no-preserve=mode ${prebuilt} apps/mobile/android
      cd apps/mobile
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
  };

  buildTools = "${gradleEnv.sdk.root}/build-tools/37.0.0";

  # Re-records verification-metadata.xml: runs the release build online in a
  # writable copy of lockTree. Usage: lock <path to write the lockfile to>.
  lock = writeShellApplication {
    name = "t3code-fork-android-lock";
    text = ''
      dest=$(realpath "''${1:?usage: t3code-fork-android-lock <verification-metadata.xml>}")
      work=$(mktemp -d)
      trap 'chmod -R u+w "$work"; rm -rf "$work"' EXIT
      cp -a ${lockTree}/. "$work"
      chmod -R u+w "$work"
      cd "$work/apps/mobile/android"
      ${gradleEnv.lock}/bin/gradle-lock
      cp gradle/verification-metadata.xml "$dest"
      echo "wrote $dest"
    '';
  };
in
  stdenv.mkDerivation {
    pname = "t3code-fork-android";
    inherit version;
    dontUnpack = true;

    nativeBuildInputs = [zip jdk17];

    buildPhase = ''
      runHook preBuild
      # verification-metadata.xml and jsResHash were recorded at sources.json's
      # rev; a t3code-fork bump without this package's update would build new
      # code against them. Checked here rather than with an eval-time assert,
      # which would take the flake's whole package set (and so `nix run
      # .#update`, which mends it) down with it.
      if [[ ${lib.escapeShellArg sources.rev} != ${lib.escapeShellArg src.rev} ]]; then
        echo "error: sources.json is for ${sources.rev}, t3code-fork is at ${src.rev}; run nix run .#update -- t3code-fork-android" >&2
        exit 1
      fi
      # The Gradle lockfile is only good for the nativeSrc it was recorded at.
      if [[ ${lib.escapeShellArg (sources.lockedNativeSrc or "")} != ${lib.escapeShellArg (baseNameOf nativeSrc)} ]]; then
        echo "error: verification-metadata.xml was recorded at nativeSrc ${sources.lockedNativeSrc or "(none)"}, it's now ${baseNameOf nativeSrc}; run nix run .#update -- t3code-fork-android" >&2
        exit 1
      fi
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
      inherit expoTemplate prebuilt lockTree lock gradleEnv workspace native bundle nativeSrc jsRes;
      inherit (gradleEnv) sdk;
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
