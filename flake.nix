{
  description = "Build PlatformIO firmware with Nix, offline and reproducibly";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{ flake-parts, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];

      flake.lib.mkPlatformio = import ./lib;

      perSystem =
        { pkgs, ... }:
        {
          checks.nixfmt = pkgs.runCommand "platformio-nix-nixfmt" { nativeBuildInputs = [ pkgs.nixfmt ]; } ''
            cd ${./.}
            nixfmt --check $(find . -name '*.nix')
            touch $out
          '';

          formatter = pkgs.nixfmt-tree;
        };
    };
}
