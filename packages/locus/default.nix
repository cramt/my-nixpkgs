{
  lib,
  stdenv,
  fetchFromGitHub,
  cmake,
  ninja,
  coreutils,
  nix-update-script,
  # Vulkan is on by default: it's the one GPU backend that covers the whole
  # fleet (RDNA3 through RADV, Intel iGPUs, NVIDIA) and its deps are plain
  # cached nixpkgs. With no Vulkan device at runtime locus runs on the CPU.
  vulkanSupport ? true,
  vulkan-loader,
  vulkan-headers,
  shaderc,
}:
stdenv.mkDerivation (finalAttrs: {
  pname = "locus";
  # Upstream has no tags or releases; CMake's project() still says 0.1.0.
  version = "0-unstable-2027-01-01";

  src = fetchFromGitHub {
    owner = "garana";
    repo = "locus";
    rev = "150c9605716929c86f297e3a00a089f5b33c2fec";
    hash = "sha256-XxXyJKOVJbhJtEUf++D2sqWr1oNjkddRo9ijgw+goZU=";
  };

  # Upstream only wires --remote-experts into locus-run, a one-shot CLI, so
  # an expert-parallel model can't be served over the API. This adds it to
  # locus-server, behind a lock, since the server also runs forwards on its
  # HTTP workers and an ExpertClient's sockets can't take interleaved calls.
  # Not sent upstream: the repo only takes issues and PRs from collaborators.
  # Drop it once locus-server takes --remote-experts on its own.
  patches = [./server-remote-experts.patch];

  # test_video.cpp runs /usr/bin/true, which the build sandbox doesn't have.
  postPatch = ''
    substituteInPlace tests/test_video.cpp \
      --replace-fail '"/usr/bin/true"' '"${coreutils}/bin/true"'
  '';

  nativeBuildInputs =
    [cmake ninja]
    # FindVulkan and the shader step look for glslc on PATH, and it lives in
    # shaderc's bin output.
    ++ lib.optionals vulkanSupport [(lib.getBin shaderc)];

  buildInputs = lib.optionals vulkanSupport [vulkan-loader vulkan-headers];

  # The CPU kernels need no -march: each SIMD variant is its own source file
  # built with its own flags, and locus picks one at runtime from cpuid.
  cmakeFlags = [
    (lib.cmakeBool "LOCUS_FRAME_POINTERS" true)
  ];

  # Vulkan is find_package(QUIET), so a missing dependency would silently
  # build a CPU-only locus. Fail the build instead.
  preBuild = lib.optionalString vulkanSupport ''
    grep -q 'LOCUS_HAS_VULKAN=1' build.ninja \
      || { echo "locus: vulkanSupport is on but CMake did not find Vulkan" >&2; exit 1; }
  '';

  doCheck = true;
  checkPhase = ''
    runHook preCheck
    ./tests/locus_tests
    runHook postCheck
  '';

  # No install() rules upstream: every tool is an add_executable linking the
  # static liblocus, so the binaries are all there is to ship.
  installPhase = ''
    runHook preInstall
    install -Dm755 -t $out/bin locus-*
    runHook postInstall
  '';

  passthru.updateScript = nix-update-script {extraArgs = ["--version=branch"];};

  meta = {
    homepage = "https://github.com/garana/locus";
    description = "C/C++ LLM inference server with cross-host pipeline and expert parallelism";
    longDescription = ''
      Runs GGUF models on the CPU, Vulkan, CUDA or Metal, streams weights
      larger than RAM from disk, and serves the OpenAI and Anthropic APIs.
      `locus-experts` serves a range of a MoE model's experts to a
      `locus-run --remote-experts` host, so a model's experts can be spread
      across machines on a LAN.
    '';
    # The repo has no license file, so by default it's all rights reserved.
    # Switch this once upstream picks a license.
    license = lib.licenses.unfree;
    platforms = lib.platforms.linux;
    mainProgram = "locus-server";
  };
})
