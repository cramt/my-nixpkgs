# nit, keyboard-driven code review for GitHub pull requests. From upstream's
# release tarballs: they're static musl binaries with the web UI embedded, so no
# patchelf. A source build needs the Rust that rust-toolchain.toml pins (1.100),
# newer than nixpkgs', plus a bun/vite build of the UI. sources.json is
# rewritten by `nix run .#update -- nit`.
#
# The release build asks for a licence key for the AI features (nit Pro); the
# rest works without one.
{
  lib,
  stdenv,
  fetchurl,
  makeWrapper,
  versionCheckHook,
}: let
  sources = lib.importJSON ./sources.json;
  inherit (sources) version;
  system = stdenv.hostPlatform.system;
  file = sources.files.${system} or (throw "nit: no upstream build for ${system}");
in
  stdenv.mkDerivation {
    pname = "nit";
    inherit version;

    src = fetchurl {
      url = "https://github.com/sidwebworks/nit/releases/download/v${version}/${file}";
      hash = sources.hashes.${system};
    };

    # The tarball is flat, and packed on a Mac, so it carries ._* AppleDouble files.
    sourceRoot = ".";
    dontConfigure = true;
    dontBuild = true;

    nativeBuildInputs = [makeWrapper];

    installPhase = ''
      runHook preInstall
      install -Dm755 nit $out/libexec/nit
      # `nit update` would write over a read-only store path; sources.json bumps
      # it instead, so its newer-release nag has nothing to offer.
      makeWrapper $out/libexec/nit $out/bin/nit --set-default NIT_NO_UPDATE_CHECK 1
      install -Dm644 THIRD-PARTY-NOTICES.txt $out/share/doc/nit/THIRD-PARTY-NOTICES.txt
      runHook postInstall
    '';

    doInstallCheck = true;
    nativeInstallCheckInputs = [versionCheckHook];

    meta = {
      description = "Code review for power users: go to definition and search across the repository in any pull request";
      homepage = "https://nit.sidwebworks.com";
      license = lib.licenses.agpl3Only;
      platforms = builtins.attrNames sources.files;
      mainProgram = "nit";
      sourceProvenance = [lib.sourceTypes.binaryNativeCode];
    };
  }
