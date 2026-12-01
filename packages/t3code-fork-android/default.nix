# The fork's Android app, under T3 Code's own identity
# (com.t3tools.t3code, FORK.md's "Car mode" in cramt/t3code), so it replaces
# the official app on the phone; Android only lets it in once that one is
# uninstalled, since it's signed with a different key. Same build
# as the fork's `vp run fork:android` (scripts/fork/build-android.ts): expo
# prebuild with T3CODE_FORK_BUILD=1, then a release assembly for arm64-v8a,
# signed with the debug key. The package is the APK itself, as microg-re.
#
# Source and version are t3code-fork's, so `nix run .#update -- t3code-fork`
# moves this too. What only this build needs is pinned here and refreshed by
# `nix run .#update -- t3code-fork-android` (update.sh), which runs after
# t3code-fork in CI's sweep: sources.json (the mobile pnpm deps hash, the expo
# prebuild template and its Gradle) and deps.json, Gradle's lockfile for
# mitm-cache.
{
  lib,
  stdenv,
  fetchurl,
  fetchPnpmDeps,
  pnpm_11,
  pnpmConfigHook,
  nodejs_24,
  gradle-packages,
  jdk17,
  androidenv,
  runtimeShell,
  t3code-fork,
}: let
  sources = lib.importJSON ./sources.json;
  inherit (t3code-fork) src version;
  pnpm = pnpm_11;
  # The Gradle the template's wrapper names, not nixpkgs' gradle_9: a newer
  # Gradle embeds a newer Kotlin stdlib, which the React Native and Expo
  # settings plugins (included builds, compiled here with their own Kotlin)
  # can't read. preBuild checks the two still agree.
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

  # expo prebuild downloads expo-template-bare-minimum@sdk-<expo major> from npm
  # unless handed a tarball. update.sh resolves the dist-tag.
  expoTemplate = fetchurl {
    url = "https://registry.npmjs.org/expo-template-bare-minimum/-/expo-template-bare-minimum-${sources.expoTemplate.version}.tgz";
    inherit (sources.expoTemplate) hash;
  };

  pnpmWorkspaces = ["@t3tools/mobile..."];
in
  stdenv.mkDerivation (finalAttrs: {
    pname = "t3code-fork-android";
    inherit version src pnpmWorkspaces;

    pnpmDeps = fetchPnpmDeps {
      inherit pnpm version src pnpmWorkspaces;
      inherit (finalAttrs) pname;
      fetcherVersion = 4;
      hash = sources.pnpmDepsHash;
    };

    mitmCache = gradle.fetchDeps {
      pkg = finalAttrs.finalPackage;
      data = ./deps.json;
      # Ninja runs every CMake step through /bin/sh, which the build sandbox
      # has and the update script's bwrap doesn't. Drop once nixpkgs'
      # gradle/update-deps.nix binds /bin/sh itself.
      bwrapFlags = ''--ro-bind "$PWD" "$PWD" --ro-bind ${runtimeShell} /bin/sh'';
    };
    # Recorded by running the real build, not nixpkgs' default nixDownloadDeps:
    # AGP and the RN plugin resolve tools (R8, lint, prefab, hermes) inside
    # task actions, which resolving configurations up front misses.
    gradleUpdateTask = finalAttrs.gradleBuildTask;
    gradleBuildTask = "app:assembleRelease";
    gradleFlags = [
      "-PreactNativeArchitectures=arm64-v8a"
      # AGP's aapt2 comes from Maven as a generic-linux binary that can't run
      # here; the SDK's is patched. Same override as the fork's dev shell.
      "-Pandroid.aapt2FromMavenOverride=${sdkRoot}/build-tools/37.0.0/aapt2"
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

    nativeBuildInputs = [
      gradle
      jdk17
      nodejs_24
      pnpm
      pnpmConfigHook
    ];

    env = {
      ANDROID_HOME = sdkRoot;
      ANDROID_SDK_ROOT = sdkRoot;
      ANDROID_NDK_ROOT = "${sdkRoot}/ndk/27.1.12297006";
      JAVA_HOME = jdk17.home;
      # build-android.ts' environment. No Clerk or relay keys: FORK.md says the
      # fork build goes without T3 Connect.
      T3CODE_FORK_BUILD = "1";
      APP_VARIANT = "production";
      MOBILE_VERSION_POLICY = "appVersion";
      T3CODE_IOS_PERSONAL_TEAM = "0";
      EXPO_NO_GIT_STATUS = "1";
      EXPO_OFFLINE = "1";
      CI = "1";
      NODE_ENV = "production";
    };

    # sources.json's hashes are only right for the rev they were resolved at,
    # and a fixed-output path with a stale hash is reused silently: a
    # t3code-fork bump without this package's update would build old deps
    # against new code. Checked here rather than with an eval-time assert,
    # which would take the flake's whole package set (and so `nix run
    # .#update`, which mends it) down with it.
    preConfigure = ''
      if [[ ${lib.escapeShellArg sources.rev} != ${lib.escapeShellArg src.rev} ]]; then
        echo "error: sources.json is for ${sources.rev}, t3code-fork is at ${src.rev}; run nix run .#update -- t3code-fork-android" >&2
        exit 1
      fi

      export HOME=$(mktemp -d)
      # Java takes user.home from passwd, which the update script's bwrap lacks.
      export ANDROID_USER_HOME=$HOME/.android

      # In-process Kotlin (see gradleFlags) compiles every module inside
      # Gradle's JVM, which outgrows the app's 1 GiB metaspace cap.
      gradleFlagsArray+=("-Dorg.gradle.jvmargs=-Xmx8g -XX:MaxMetaspaceSize=4g")
    '';

    preBuild = ''
      export pnpm_config_verify_deps_before_run=false
      # pnpmConfigHook only patches the root's.
      patchShebangs apps/mobile/node_modules/.bin

      pushd apps/mobile
      node_modules/.bin/expo prebuild --clean --platform android --no-install --template ${expoTemplate}
      popd

      # Prebuild copies the template's debug key, the same public one React
      # Native has shipped for years. Pinned here so a template that ever
      # changes it can't change the signer, which Android would refuse as
      # an upgrade of the installed app.
      install -m644 ${./debug.keystore} apps/mobile/android/app/debug.keystore
      cd apps/mobile/android

      if ! grep -q 'gradle-${gradle.version}-bin.zip' gradle/wrapper/gradle-wrapper.properties; then
        echo "error: the prebuild template wants another Gradle than ${gradle.version}, rerun update.sh" >&2
        exit 1
      fi
    '';

    installPhase = ''
      runHook preInstall
      cp app/build/outputs/apk/release/app-release.apk $out
      runHook postInstall
    '';

    # The output is a file, nothing in it to patch or strip.
    dontFixup = true;

    passthru = {
      packageName = "com.t3tools.t3code";
      inherit android expoTemplate;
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
  })
