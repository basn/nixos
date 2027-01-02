{
  lib,
  fetchurl,
  cmake,
  ninja,
  cudaPackages_12_9,
  autoAddDriverRunpath,
  makeWrapper,
  python3,
}:
let
  # Strata's q4_lite CUDA CI covers CUDA 12.9, sm_75 and the 128-row window.
  inherit (cudaPackages_12_9)
    backendStdenv
    cccl
    cuda_cuobjdump
    cuda_cudart
    cuda_nvcc
    libcublas
    ;

  rev = "d339af10f7739b49ffcf49349250d7aef39a45a3";
  python = python3.withPackages (
    ps: with ps; [
      numpy
      jinja2
      regex
      pyyaml
      tqdm
      requests
      pillow
      psutil
      zstandard
      truststore
      textual
    ]
  );
in
backendStdenv.mkDerivation (finalAttrs: {
  pname = "strata";
  version = "0.2.46";

  src = fetchurl {
    name = "strata-${finalAttrs.version}-source.tar.gz";
    url = "https://codeload.github.com/Niko1221/Strata/tar.gz/${rev}";
    hash = "sha256-0Ucjw/bP/jOPBJghimSIy8nGPWgi18VOzH4wmEgk0yk=";
  };

  strictDeps = true;

  nativeBuildInputs = [
    autoAddDriverRunpath
    cmake
    cuda_nvcc
    makeWrapper
    ninja
  ];

  buildInputs = [
    cccl
    cuda_cudart # Headers, shared CUDA runtime, and the link-time driver stub.
    libcublas # cuBLAS and cuBLASLt; FP16 prefill is part of the CUDA target.
  ];

  cmakeDir = "../engine";
  cmakeFlags = [
    (lib.cmakeBool "STRATA_ENABLE_CUDA" true)
    (lib.cmakeBool "STRATA_BUILD_TESTS" false)
    (lib.cmakeBool "STRATA_PORTABLE" true)
    (lib.cmakeBool "STRATA_NATIVE_EXPERTS" true)
    (lib.cmakeBool "STRATA_Q6K_EXPERTS" true)
    (lib.cmakeFeature "STRATA_GEOMETRY" "q4_lite")
    (lib.cmakeFeature "STRATA_WINDOW_MAX_T" "128")
    (lib.cmakeFeature "CMAKE_CUDA_ARCHITECTURES" "75-real")
    (lib.cmakeFeature "CMAKE_CUDA_RUNTIME_LIBRARY" "Shared")
  ];
  ninjaFlags = [ "strata" ];

  installPhase = ''
    runHook preInstall

    install -Dm755 strata "$out/bin/strata"

    terminal="$out/share/strata/terminal"
    mkdir -p "$terminal"
    cp -R ../terminal/. "$terminal"
    # Keep the terminal modules and runtime data; omit upstream model/test GGUFs.
    find "$terminal" -type f -name '*.gguf' -delete
    mkdir -p "$terminal/docs" "$terminal/third_party"
    cp ../docs/{MANAGEMENT_PROTOCOL,TERMINAL_LAUNCH}.md "$terminal/docs/"
    cp -R ../engine/third_party/strata-gguf-py "$terminal/third_party/"
    printf '%s\n' '${finalAttrs.version}' > "$terminal/VERSION"
    printf '%s\n' '${rev}' > "$terminal/COMMIT"

    makeWrapper ${python}/bin/python3 "$out/bin/strata-python" \
      --prefix PYTHONPATH : "$terminal" \
      --set PYTHONNOUSERSITE 1 \
      --set PYTHONDONTWRITEBYTECODE 1
    wrapProgram "$terminal/bin/strata" \
      --set-default STRATA_PYTHON "$out/bin/strata-python"

    licenses="$out/share/licenses/strata"
    install -Dm644 ../LICENSE "$licenses/LICENSE"
    cp -R ../notices "$licenses/"
    install -Dm644 -t "$licenses" \
      ../tools/packaging/notices/{nvidia-cuda-runtime,strata-static-components}.txt
    install -Dm644 ../engine/third_party/ggml/LICENSE "$licenses/ggml/LICENSE"
    install -Dm644 ../engine/third_party/stb/LICENSE "$licenses/stb/LICENSE"
    install -Dm644 ../engine/third_party/zstd-dec/LICENSE "$licenses/zstd-dec/LICENSE"

    runHook postInstall
  '';

  doInstallCheck = true;
  nativeInstallCheckInputs = [ cuda_cuobjdump ];
  installCheckPhase = ''
    runHook preInstallCheck

    cuobjdump --list-elf "$out/bin/strata" > strata-cubins.txt
    architectures="$(sed -nE 's/.*\.sm_([0-9]+[a-z]?)\.cubin.*/\1/p' strata-cubins.txt | sort -u)"
    if [ "$architectures" != 75 ]; then
      cat strata-cubins.txt >&2
      echo "Expected only sm_75 CUDA machine code in bin/strata" >&2
      exit 1
    fi

    # These engine commands return before initializing CUDA. The driver stub
    # only satisfies the loader in the sandbox; the runtime uses the host driver.
    (
      export LD_LIBRARY_PATH="${lib.getLib cuda_cudart}/lib/stubs"
      test "$("$out/bin/strata" --geometry)" = q4_lite
      test "$("$out/bin/strata" --expert-support 14,14,2048,512)" = supported
      "$out/bin/strata" --build-info > strata-build-info.json
    )

    "$out/bin/strata-python" - <<'PY'
    import json
    from pathlib import Path

    import jinja2, numpy, PIL, psutil, regex, requests, textual, tqdm, truststore, yaml, zstandard
    import serve.server
    import strata_cli.cli
    import strata_control.qwen4_family
    from tools import _paths

    info = json.loads(Path("strata-build-info.json").read_text())
    assert info["backend"] == "cuda" and info["window_max_t"] == info["verify_max_t"] == 128, info
    assert _paths.gguf_py().endswith("/third_party/strata-gguf-py")
    PY
    "$out/bin/strata-python" -m serve.server --help >/dev/null

    runHook postInstallCheck
  '';

  meta = {
    description = "Strata inference engine and Python server for Qwen4 on CUDA Turing GPUs";
    homepage = "https://github.com/Niko1221/Strata";
    license = lib.licenses.mit;
    mainProgram = "strata";
    platforms = [ "x86_64-linux" ];
  };
})
