# The lock file generator of lock mode, with the PlatformIO it installs the packages with.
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
  pname = "platformio-nix-lock";
  version = "1";

  src = ./platformio_nix_lock.py;
  dontUnpack = true;

  nativeBuildInputs = [ makeWrapper ];

  installPhase = ''
    runHook preInstall
    install -Dm444 $src $out/share/platformio-nix-lock/platformio_nix_lock.py
    makeWrapper ${python3.interpreter} $out/bin/platformio-nix-lock \
      --add-flags $out/share/platformio-nix-lock/platformio_nix_lock.py \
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
    description = "Writes the lock file of platformio-nix's lock mode";
    license = lib.licenses.mit;
    mainProgram = "platformio-nix-lock";
  };
}
