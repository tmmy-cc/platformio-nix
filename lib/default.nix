# The library, for one nixpkgs: platformio-nix.lib.mkPlatformio pkgs. PlatformIO itself comes from that nixpkgs.
pkgs:
let
  # Each file is a function of the nixpkgs attributes it names that returns the function the library offers.
  load = file: import file (builtins.intersectAttrs (builtins.functionArgs (import file)) pkgs);
  flash = load ./flash.nix;
in
{
  lockedPackages = load ./locked-packages.nix;
  snapshot = load ./snapshot.nix;
  buildFirmware = load ./build-firmware.nix;
  inherit (flash) writeEsptoolFlash writeEspotaFlash;
  # The Python environments of pioarduino: the package set extension and what goes into each environment.
  python = import ./python.nix;
}
