{ pkgs }:

pkgs.stdenvNoCC.mkDerivation {
  pname = "agent-browser";
  version = "0.45.1";

  src = pkgs.fetchurl {
    url = "https://registry.npmjs.org/@agent-browser/cli-linux-x64-gnu/-/cli-linux-x64-gnu-0.45.1.tgz";
    hash = "sha256-HvLt2d8cVSLMybLWjONGnheBUgUCXKQZKa7mKRp096Y=";
  };
  sourceRoot = "package";
  nativeBuildInputs = [ pkgs.autoPatchelfHook ];

  installPhase = ''
    runHook preInstall

    install -Dm755 bin/agent-browser "$out/bin/agent-browser"

    runHook postInstall
  '';
}
