# The platformio-nix command (lock, update), with the PlatformIO it installs the packages with.
{
  lib,
  python3,
  platformio-core,
  git,
  nix-prefetch-git,
  makeWrapper,
  stdenvNoCC,
}:
stdenvNoCC.mkDerivation {
  pname = "platformio-nix";
  version = "1";

  src = ./platformio_nix.py;
  dontUnpack = true;

  nativeBuildInputs = [ makeWrapper ];

  installPhase = ''
    runHook preInstall
    install -Dm444 $src $out/share/platformio-nix/platformio_nix.py
    makeWrapper ${python3.interpreter} $out/bin/platformio-nix \
      --add-flags $out/share/platformio-nix/platformio_nix.py \
      --prefix PATH : ${
        lib.makeBinPath [
          platformio-core
          git
          nix-prefetch-git
        ]
      }
    runHook postInstall
  '';

  meta = {
    description = "Writes and updates the lock file of platformio-nix's lock mode";
    license = lib.licenses.mit;
    mainProgram = "platformio-nix";
  };
}
