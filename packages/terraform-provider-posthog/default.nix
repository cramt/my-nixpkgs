{
  lib,
  buildGoLatestModule,
  go_latest,
  fetchurl,
  fetchFromGitHub,
}: let
  # Version, source hash and the go that go.mod asks for, all written by
  # update.sh. go.mod's go line tends to run ahead of nixpkgs' go_latest; the
  # override stops once nixpkgs catches up.
  sources = lib.importJSON ./sources.json;
  go =
    if lib.versionAtLeast go_latest.version sources.go.version
    then go_latest
    else
      go_latest.overrideAttrs {
        inherit (sources.go) version;
        src = fetchurl {
          url = "https://go.dev/dl/go${sources.go.version}.src.tar.gz";
          inherit (sources.go) hash;
        };
      };
in
  # The layout nixpkgs' terraform-providers.mkProvider produces, so
  # opentofu.withPlugins takes it. Not mkProvider itself, so the version and go
  # pin stay in this repo's sources.json.
  (buildGoLatestModule.override {inherit go;}) (finalAttrs: {
    pname = "terraform-provider-posthog";
    inherit (sources) version;

    src = fetchFromGitHub {
      owner = "PostHog";
      repo = "terraform-provider-posthog";
      tag = "v${finalAttrs.version}";
      inherit (sources) hash;
    };

    # The repo commits its vendor/ directory.
    vendorHash = null;

    subPackages = ["."];
    doCheck = false;
    # Registry builds disable cgo, and so does mkProvider.
    env.CGO_ENABLED = 0;
    ldflags = ["-s" "-w" "-X main.version=${finalAttrs.version}"];

    postInstall = ''
      dir=$out/libexec/terraform-providers/${finalAttrs.passthru.provider-source-address}/${finalAttrs.version}/''${GOOS}_''${GOARCH}
      mkdir -p "$dir"
      mv $out/bin/* "$dir/terraform-provider-posthog_${finalAttrs.version}"
      rmdir $out/bin
    '';

    passthru.provider-source-address = "registry.terraform.io/PostHog/posthog";

    meta = {
      homepage = "https://registry.terraform.io/providers/PostHog/posthog";
      license = lib.licenses.mpl20;
      platforms = lib.platforms.linux ++ lib.platforms.darwin;
    };
  })
