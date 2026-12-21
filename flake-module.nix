# The flake-parts module: platformio-nix's functions bound to a nixpkgs, and firmwares declared as options, each of
# which becomes a package and a check.
{ lib, flake-parts-lib, ... }:
let
  inherit (lib) mkOption types;
in
{
  options.perSystem = flake-parts-lib.mkPerSystemOption (
    { config, pkgs, ... }:
    let
      cfg = config.platformio;

      firmwareModule =
        { name, ... }:
        {
          options = {
            src = mkOption {
              type = types.path;
              description = "The sources the build sees; the project directory is relative to them.";
            };
            projectDir = mkOption {
              type = types.str;
              default = ".";
              description = "The PlatformIO project directory, relative to src.";
            };
            environment = mkOption {
              type = types.str;
              description = "The environment of platformio.ini to build.";
            };
            version = mkOption {
              type = types.str;
              default = "0";
              description = "The version of the package.";
            };
            lockFile = mkOption {
              type = types.nullOr types.path;
              default = null;
              description = "Lock mode: the lock file `platformio-nix lock` wrote for the project.";
            };
            deps = mkOption {
              type = types.nullOr types.package;
              default = null;
              description = "What PlatformIO needs, when not from lockFile: a `platformio.lib.snapshot { … }`.";
            };
            installFiles = mkOption {
              type = types.listOf types.str;
              default = [
                "firmware.bin"
                "firmware.elf"
              ];
              description = "Files of the environment's build directory that go to the package.";
            };
            buildArgs = mkOption {
              type = types.attrsOf types.raw;
              default = { };
              description = "More arguments of platformio.lib.buildFirmware: its own options or derivation attributes.";
            };
            check = mkOption {
              type = types.bool;
              default = true;
              description = "Whether `nix flake check` builds the firmware.";
            };
          };
          config.buildArgs.pname = lib.mkDefault name;
        };

      build =
        name: firmware:
        cfg.lib.buildFirmware (
          {
            inherit (firmware)
              src
              projectDir
              environment
              version
              installFiles
              ;
            deps =
              if firmware.deps != null then
                firmware.deps
              else if firmware.lockFile != null then
                cfg.lib.lockedPackages {
                  inherit (firmware) lockFile;
                  name = "${name}-platformio-packages";
                }
              else
                throw "platformio.firmwares.${name}: set lockFile or deps";
          }
          // firmware.buildArgs
        );
    in
    {
      options.platformio = {
        pkgs = mkOption {
          type = types.raw;
          default = pkgs;
          defaultText = lib.literalExpression "pkgs";
          description = "The nixpkgs PlatformIO, the fetchers and esptool come from.";
        };
        lib = mkOption {
          type = types.raw;
          readOnly = true;
          description = "platformio-nix's functions for platformio.pkgs: lockedPackages, snapshot, buildFirmware and the flash programs.";
        };
        cli = mkOption {
          type = types.package;
          readOnly = true;
          description = "The platformio-nix command (lock, update) with the PlatformIO of platformio.pkgs.";
        };
        firmwares = mkOption {
          type = types.attrsOf (types.submodule firmwareModule);
          default = { };
          description = "Firmwares to build; each becomes the package of its name.";
        };
      };

      config = {
        platformio.lib = import ./lib cfg.pkgs;
        platformio.cli = cfg.pkgs.callPackage ./tools/platformio-nix/package.nix { };
        packages = lib.mapAttrs build cfg.firmwares;
        checks = lib.mapAttrs' (name: _: lib.nameValuePair "firmware-${name}" config.packages.${name}) (
          lib.filterAttrs (_: firmware: firmware.check) cfg.firmwares
        );
      };
    }
  );
}
