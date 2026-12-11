{
  lib,
  stdenv,
  fetchFromGitHub,
  fetchPnpmDeps,
  pnpmConfigHook,
  pnpm_10,
  nodejs_24,
  esbuild,
  nix-update-script,
  # Where this instance is served, e.g. "https://fink.example.com". Upstream's push
  # message names fink.inlang.com and credits a co-author that never saw the commit;
  # with this set it names the real origin instead. null keeps upstream's message.
  publicUrl ? null,
}:
# Fink, inlang's translation editor, self-hosted. Upstream ships it as a Cloudflare
# Worker that serves the app and proxies GitHub for it. Here the app is $out/dist for a
# web server to serve, and the worker's /api handler is $out/server.mjs for Node (needs
# PORT, optional HOST), see ./server.mjs. Used by re-zip's fleet (fink.re-zip.com).
stdenv.mkDerivation (finalAttrs: {
  pname = "fink";
  # Upstream tags no releases; nix-update follows main's head.
  version = "0-unstable-2026-11-22";

  src = fetchFromGitHub {
    owner = "opral";
    repo = "inlang-fink";
    rev = "227177bbba45d8f3e4b5593d2d526f5e284b964e";
    hash = "sha256-jnIHnHK4lu5wWfdzWPpwsCZH79c8MfBho6iX93ol/N8=";
  };

  pnpmDeps = fetchPnpmDeps {
    inherit (finalAttrs) pname version src;
    pnpm = pnpm_10;
    fetcherVersion = 4;
    hash = "sha256-d40aid5hMrvJRGitS/cnRVKx0wPvxWA+8QZfBd2tn+c=";
  };

  nativeBuildInputs = [nodejs_24 pnpm_10 pnpmConfigHook esbuild];

  # Fink's own sign-in only works against a GitHub App (it asks for no scope, so an OAuth
  # app's token couldn't even read a private repo). This lets an auth proxy in front
  # (oauth2-proxy) hand it the user's token as X-Forwarded-Access-Token; the
  # sealed-cookie session still works if anything ever creates one. --replace-fail, so
  # an upstream change breaks the build rather than quietly dropping the patch.
  postPatch =
    ''
      substituteInPlace worker/auth.ts --replace-fail \
        '  if (!cookie(request, "fink_session")) return undefined;' \
        '  const forwarded = request.headers.get("X-Forwarded-Access-Token"); if (forwarded) return forwarded;
        if (!cookie(request, "fink_session")) return undefined;'
    ''
    + lib.optionalString (publicUrl != null) ''
      substituteInPlace src/App.tsx --replace-fail \
        'Pushed via https://fink.inlang.com\n\nCo-authored-by: Fink <hello@inlang.com>' \
        ${lib.escapeShellArg "Pushed via ${publicUrl}"}
    '';

  # vite.config.ts stamps the commit into the app version, via git or this
  env.GITHUB_SHA = finalAttrs.src.rev;

  buildPhase = ''
    runHook preBuild
    pnpm run build
    cp ${./server.mjs} server.mjs
    esbuild server.mjs --bundle --platform=node --format=esm --target=node24 --outfile=server.bundle.mjs
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p $out
    cp -r dist $out/dist
    cp server.bundle.mjs $out/server.mjs
    runHook postInstall
  '';

  passthru.updateScript = nix-update-script {extraArgs = ["--version=branch"];};

  meta = {
    description = "Translation editor for inlang projects in GitHub repositories";
    homepage = "https://fink.inlang.com";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
})
