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
#  - `prebuilt`: expo prebuild's android/ (the Gradle root), on its own so the
#    lock step and the build agree on it.
#  - this package: prebuild's android/ dropped into the app, then Gradle's
#    assembleRelease, which bundles the JS (Metro, hermesc) itself.
#
# Source and version are t3code-fork's, so `nix run .#update -- t3code-fork`
# moves this too. update.sh re-resolves the expo template and re-records the
# Gradle lockfile (lock.sh) when the native side moved.
{
  lib,
  fetchurl,
  writeShellApplication,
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
    # The app config and its plugins import from outside apps/mobile
    # (scripts/lib), so the build sees the whole repo.
    appSrc = _: src;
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
  app = workspace.apps.t3code-fork-android;

  # expo prebuild's android/: the Gradle root the lock step and the build share.
  prebuilt = app.overrideAttrs {
    pname = "t3code-fork-android-prebuilt";
    buildPhase = ''
      runHook preBuild
      ${prebuildLines}
      runHook postBuild
    '';
    installPhase = ''
      cp -r android $out
    '';
  };

  # The prebuilt repo with its materialized node_modules, for the lock step to
  # run Gradle online in. Only `lock` builds it.
  lockTree = app.overrideAttrs {
    pname = "t3code-fork-android-lock-tree";
    buildPhase = ''
      runHook preBuild
      ${prebuildLines}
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
  app.overrideAttrs (old: {
    nativeBuildInputs = old.nativeBuildInputs ++ [gradleEnv.offlineGradle];

    buildPhase = ''
      runHook preBuild
      # verification-metadata.xml was recorded at sources.json's rev; a
      # t3code-fork bump without this package's update would build new code
      # against the old lockfile. Checked here rather than with an eval-time
      # assert, which would take the flake's whole package set (and so `nix
      # run .#update`, which mends it) down with it.
      if [[ ${lib.escapeShellArg sources.rev} != ${lib.escapeShellArg src.rev} ]]; then
        echo "error: sources.json is for ${sources.rev}, t3code-fork is at ${src.rev}; run nix run .#update -- t3code-fork-android" >&2
        exit 1
      fi
      ${prebuildLines}
      cd android
      gradle app:assembleRelease
      runHook postBuild
    '';

    installPhase = ''
      cp app/build/outputs/apk/release/app-release.apk $out
    '';

    passthru =
      old.passthru
      // {
        packageName = "com.t3tools.t3code";
        inherit expoTemplate prebuilt lockTree lock gradleEnv workspace;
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
  })
