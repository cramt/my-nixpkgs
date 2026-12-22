# The fork's Android app, under T3 Code's own identity
# (com.t3tools.t3code, FORK.md's "Car mode" in cramt/t3code), so it replaces
# the official app on the phone; Android only lets it in once that one is
# uninstalled, since it's signed with a different key. Same build
# as the fork's `vp run fork:android` (scripts/fork/build-android.ts): expo
# prebuild with T3CODE_FORK_BUILD=1, then a release assembly for arm64-v8a,
# signed with the debug key. The package is the APK itself, as microg-re.
#
# Built by chief-artificer's react-native backend (cramt/chief-artificer)
# from the fork's own lockfiles: node_modules from its pnpm-lock.yaml, one
# fetch and one cell per package; Gradle's dependencies from
# verification-metadata.xml here, Gradle's own lockfile, one fetchurl per
# artifact. The native build only sees the mobile app's closure minus its
# TypeScript, so a TypeScript-only commit, nearly every commit, rebuilds the
# JS bundle (minutes) and not the half-hour Gradle build.
#
# Source and version are t3code-fork's, so `nix run .#update -- t3code-fork`
# moves this too. update.sh re-resolves the expo template and bundleResHash,
# and re-takes the Gradle lockfile when the native source moved.
{
  lib,
  fetchurl,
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

  under = dir: rel: rel == dir || lib.hasPrefix "${dir}/" rel;

  apk = chief-artificer.react-native.mkAndroidApp {
    pname = "t3code-fork-android";
    inherit version src pnpm nodejs;
    appPath = "apps/mobile";
    workspace = {
      # Root files a build reads: the workspace manifest and the tsconfigs the
      # mobile config extends. An allowlist, so a README or another app's
      # config at the root moves nothing here.
      rootSrc = ["package.json" "pnpm-workspace.yaml" "tsconfig.base.json" "tsconfig.effect.json" "third-party-licenses.config.json"];
      # pnpm install --offline never ran the root's `prepare` (vp config) here.
      prepareWorkspacePackages = false;
    };
    # What the app reads from outside its workspace closure: two scripts/lib
    # helpers its app config imports (node builtins only), the brand icons at
    # the root, and libghostty-vt's headers, which modules/t3-terminal's
    # CMakeLists.txt reaches at the repo root.
    include = ["scripts/lib/brand-assets.ts" "scripts/lib/public-config.ts" "assets" "native/libghostty-vt"];
    # What only the bundle reads: the third-party license generator
    # metro.config.js loads, with the SPDX templates and the device tool
    # versions it stamps notices with (its config,
    # third-party-licenses.config.json, comes through rootSrc), and the iOS
    # speech engine fingerprint.config.js adds to the expo-updates
    # fingerprint. A file the bundle reads and neither list has fails it
    # outright (ENOENT).
    bundleInclude = [
      "scripts/lib/third-party-licenses.ts"
      "third-party-licenses"
      "apps/server/src/device/deviceToolVersions.json"
      "native/apple-speech/AppleSpeechEngine.swift"
    ];
    # The app's own TypeScript (src/, bar src/widgets, whose Android layout
    # expo-widgets bundles from inside Gradle), the workspace packages' src/
    # and the license config. Native modules under apps/mobile/modules stay:
    # codegen reads their specs.
    isJsOnly = rel:
      (under "apps/mobile/src" rel && !(under "apps/mobile/src/widgets" rel))
      || builtins.match "packages/[^/]+/src(/.*)?" rel != null
      || rel == "third-party-licenses.config.json";

    # build-android.ts' environment. No Clerk or relay keys: FORK.md says the
    # fork build goes without T3 Connect.
    env = {
      T3CODE_FORK_BUILD = "1";
      APP_VARIANT = "production";
      MOBILE_VERSION_POLICY = "appVersion";
      T3CODE_IOS_PERSONAL_TEAM = "0";
      NODE_ENV = "production";
      JAVA_HOME = jdk17.home;
    };
    expo.template = expoTemplate;

    # The fork's devShells.android set (its flake.nix). 36 stays alongside 37
    # for libraries that pin their own SDK (react-native-menu asks for
    # build-tools 36.0.0 in release builds). The first build-tools entry
    # supplies aapt2, zipalign and apksigner.
    sdk = {
      # The SDK is unfree and under Google's license; accepted for this build
      # as nixpkgs' android_sdk.accept_license is in this flake.
      acceptAndroidSdkLicense = true;
      platforms = ["37" "36"];
      buildTools = ["37.0.0" "36.0.0"];
      ndk = ["27.1.12297006"];
      cmake = ["3.22.1"];
    };
    gradle = {
      # JDK 17, which React Native's Android setup docs call for, and what
      # this package has built with since before chief-artificer.
      jdk = jdk17;
      flags = [
        # The Kotlin compile daemon spins a core in its Timer thread under a
        # sandbox and takes minutes per tiny plugin; it's one build either
        # way, so compile inside Gradle's own JVM. No upstream issue found;
        # try dropping it (and the jvmargs bump) when the Kotlin Gradle plugin
        # moves past 2.2.
        "-Pkotlin.compiler.execution.strategy=in-process"
        # In-process Kotlin compiles every module inside Gradle's JVM, which
        # outgrows the app's 1 GiB metaspace cap.
        "-Dorg.gradle.jvmargs=-Xmx8g -XX:MaxMetaspaceSize=4g"
        # Release lint (lintVital*, which assembleRelease runs in every
        # module) reads Google's live indexes: the Play SDK Index
        # (dl.google.com/play-sdk/index/snapshot.gz) and Google Maven's
        # master-index and group-index files. Unversioned URLs that change
        # under any recorded hash, so no lockfile can pin them. Lint adds
        # nothing to the APK; the fork's own builds still run it.
        "-x"
        "lintVitalAnalyzeRelease"
        "-x"
        "lintVitalReportRelease"
        "-x"
        "lintVitalRelease"
      ];
    };
    verificationMetadata = ./verification-metadata.xml;
    inherit (sources) bundleResHash;
    # The template's debug key, the same public one React Native has shipped
    # for years. Pinned here so a template that ever changes it can't change
    # the signer, which Android would refuse as an upgrade of the installed
    # app.
    signing.keystore = ./debug.keystore;

    passthru = {
      packageName = "com.t3tools.t3code";
      inherit expoTemplate;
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
  };
in
  # bundleResHash and the expo template were resolved at sources.json's rev; a
  # t3code-fork bump without this package's update would build new code
  # against them. Checked in the build rather than with an eval-time assert,
  # which would take the flake's whole package set (and so `nix run .#update`,
  # which mends it) down with it.
  apk.overrideAttrs (old: {
    buildPhase =
      ''
        if [[ ${lib.escapeShellArg sources.rev} != ${lib.escapeShellArg src.rev} ]]; then
          echo "error: sources.json is for ${sources.rev}, t3code-fork is at ${src.rev}; run nix run .#update -- t3code-fork-android" >&2
          exit 1
        fi
      ''
      + old.buildPhase;
  })
