# Rhystic Tracker — MTG Arena tracker that tails Player.log into a local SQLite
# DB. Finds the log inside Steam's Proton compatdata on its own, so MTGA under
# Proton needs no extra wiring.
#
# Upstream only ships a prebuilt tarball plus an install.sh that scatters files
# into ~/.local, so we build from source. The frontend is its own derivation
# because tauri-build embeds ../dist at compile time — the vite output has to
# exist before cargo runs.
#
# Avatar extraction (Settings -> "extract avatars from MTGA client") shells out
# to a bundled python script that wants UnityPy. Nothing in that stack is in
# nixpkgs, so ./python packages it and the wrapper puts a python holding it on
# the app's PATH — the rust side just runs `python3` and takes what it finds.
{
  nix-update-script,
  lib,
  fetchFromGitHub,
  rustPlatform,
  buildNpmPackage,
  callPackage,
  python3,
  makeDesktopItem,
  copyDesktopItems,
  pkg-config,
  wrapGAppsHook3,
  gtk3,
  webkitgtk_4_1,
  libsoup_3,
  glib-networking,
  openssl,
  sqlite,
  libayatana-appindicator,
  xdotool,
}: let
  version = "1.10.1";

  unityPython = python3.withPackages (_: [
    (callPackage ./python {}).unitypy
  ]);

  src = fetchFromGitHub {
    owner = "Balthazzahr";
    repo = "Rhystic-Tracker";
    tag = "v${version}";
    hash = "sha256-KSgXx43EwiR0g1NkqaWVTrlS0RgbMi7oFqHGTqjKdu8=";
  };

  frontend = buildNpmPackage {
    pname = "rhystic-tracker-ui";
    inherit version src;
    npmDepsHash = "sha256-yplDN6t1nkh3OewmzBMXbUneNBeiAYSDEyWop4jV7oY=";
    installPhase = ''
      runHook preInstall
      cp -r dist $out
      runHook postInstall
    '';
  };
in
  rustPlatform.buildRustPackage {
    pname = "rhystic-tracker";
    inherit version src;

    cargoRoot = "src-tauri";
    buildAndTestSubdir = "src-tauri";
    cargoHash = "sha256-Hf5TJAxZAPAz9tCEsOMmvmf238rYQHgytAq+hg0B0r4=";

    # production-env is the feature upstream's release workflow builds with: it
    # selects the real DB instead of the dev one. custom-protocol is what
    # `cargo tauri build` would have passed — without it tauri's build script
    # compiles the app in dev mode and the window tries to load the vite dev
    # server on localhost:5173 instead of the embedded frontend.
    buildFeatures = [
      "production-env"
      "tauri/custom-protocol"
    ];

    # --hidden is ours: the user service starts the tracker at login and it has
    # to come up in the tray, not on screen. Tauri builds the window from
    # tauri.conf.json before setup() runs, so hiding it in setup would flash it
    # first — build it hidden instead and show it in setup unless --hidden was
    # passed. The desktop entry still opens a visible window, and upstream's
    # single-instance plugin makes it raise the background instance rather than
    # start a second one.
    postPatch = ''
      cp -r ${frontend} dist

      substituteInPlace src-tauri/tauri.conf.json \
        --replace-fail '"fullscreen": false,' '"fullscreen": false, "visible": false,'

      substituteInPlace src-tauri/src/main.rs \
        --replace-fail 'let is_prod = db::DatabaseManager::resolve_env().to_lowercase() == "production";' \
                       'let is_prod = db::DatabaseManager::resolve_env().to_lowercase() == "production";
      if !std::env::args().any(|a| a == "--hidden") { if let Some(w) = app.get_webview_window("main") { let _ = w.show(); } }'

      # matches.rs's test fixture opens a whole pool on sqlite::memory:, and
      # every pooled connection is its own empty database, so the seeding
      # INSERT fails with "no such table: cards_cache" whenever it lands on a
      # second connection. One connection, as card_db.rs and db.rs's fixtures
      # already do. Not reported upstream as of v1.9.3 (2026-11-14); drop once
      # the fixture stops calling SqlitePool::connect("sqlite::memory:").
      substituteInPlace src-tauri/src/commands/matches.rs \
        --replace-fail 'sqlx::SqlitePool::connect("sqlite::memory:")' \
                       'sqlx::sqlite::SqlitePoolOptions::new().max_connections(1).connect("sqlite::memory:")'
    '';

    # sqlx 0.7's sqlite feature turns on libsqlite3-sys's `bundled`, so cargo
    # compiles SQLite 3.44 from source: 122 s on Callisto, all of it on the
    # build's critical path. This env var makes libsqlite3-sys's build.rs take
    # its pkg-config branch whatever the features say, linking nixpkgs' sqlite
    # instead. That sqlite is built with SQLITE_ENABLE_UNLOCK_NOTIFY, the one
    # extra that sqlx asks of it.
    env.LIBSQLITE3_SYS_USE_PKG_CONFIG = "1";

    nativeBuildInputs = [
      pkg-config
      wrapGAppsHook3
      copyDesktopItems
    ];

    buildInputs = [
      gtk3
      webkitgtk_4_1
      libsoup_3
      glib-networking
      openssl
      sqlite
      libayatana-appindicator
      xdotool
    ];

    # tauri's tray-icon feature dlopens libayatana-appindicator3 rather than
    # linking it, so buildInputs alone leaves it unfindable at runtime. The PATH
    # entry is what the avatar extractor finds when it shells out to `python3`;
    # without it the app reports "Python 3 is required" on a NixOS session,
    # where there is no python on PATH at all.
    preFixup = ''
      gappsWrapperArgs+=(--prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath [libayatana-appindicator]}")
      gappsWrapperArgs+=(--prefix PATH : "${unityPython}/bin")
    '';

    postInstall = ''
      for size in 32x32 64x64 128x128; do
        install -Dm644 src-tauri/icons/$size.png \
          $out/share/icons/hicolor/$size/apps/rhystic-tracker.png
      done
    '';

    desktopItems = [
      (makeDesktopItem {
        name = "rhystic-tracker";
        exec = "rhystic-tracker";
        icon = "rhystic-tracker";
        desktopName = "Rhystic Tracker";
        comment = "MTG Arena match tracker and deck analysis";
        categories = ["Game"];
      })
    ];

    # frontend is exposed so nix-update can reach its npmDepsHash; left to
    # itself it only refreshes this derivation's src and cargoHash.
    passthru = {
      inherit frontend;
      updateScript = nix-update-script {extraArgs = ["--subpackage" "frontend"];};
    };

    meta = {
      description = "Native MTG Arena match tracker, live HUD and deck analysis with local-only storage";
      homepage = "https://github.com/Balthazzahr/Rhystic-Tracker";
      license = lib.licenses.mit;
      platforms = lib.platforms.linux;
      mainProgram = "rhystic-tracker";
    };
  }
