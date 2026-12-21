# platformio-nix

Builds [PlatformIO](https://platformio.org/) firmware with Nix: offline, from pinned packages, on Linux and macOS. A
build that would download anything fails instead; the same project gives the same image on every system.

PlatformIO installs its platforms, toolchains and libraries from the network on first use and has no lock file. This
flake pins them in one of two ways:

| | Lock mode | Snapshot mode |
|---|---|---|
| Pins | every package and library: URL and SHA-256, per system where the package is a program | everything `pio pkg install` puts down, as one fixed-output derivation per system |
| Made with | `platformio-nix lock`, which reads the hashes of every system from the PlatformIO registry | a build on each system, which reports the hash to put in |
| Covers | registry packages, registry, git and URL libraries | also what a platform installs besides, such as pioarduino's ESP-IDF tools |
| Fits | classic platforms (espressif8266, atmelavr, ststm32, raspberrypi, …) | pioarduino (ESP32 with Arduino or ESP-IDF) and anything else |

Both modes build with the same function, and the same packages give the same image in either mode.

## With flake-parts

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    flake-parts.url = "github:hercules-ci/flake-parts";
    platformio-nix.url = "github:tmmy-cc/platformio-nix";
  };

  outputs =
    inputs@{ flake-parts, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" ];
      imports = [ inputs.platformio-nix.flakeModules.default ];
      perSystem =
        { config, lib, ... }:
        {
          # packages.firmware, and checks.firmware-firmware for `nix flake check`
          platformio.firmwares.firmware = {
            src = ./.;
            environment = "d1_mini";
            lockFile = ./platformio-nix.lock;
          };
          apps.flash.program = lib.getExe (
            config.platformio.lib.writeEsptoolFlash {
              name = "flash";
              chip = "esp8266";
              images = [ { offset = "0x0"; file = "${config.packages.firmware}/firmware.bin"; } ];
            }
          );
        };
    };
}
```

The module's options, per system:

| Option | |
|---|---|
| `platformio.pkgs` | the nixpkgs PlatformIO, the fetchers and esptool come from (default: the flake's `pkgs`) |
| `platformio.firmwares.<name>` | a firmware to build: `src`, `projectDir`, `environment`, `version`, `lockFile` or `deps`, `installFiles`, `buildArgs`, `check` |
| `platformio.lib` | the functions below, for `platformio.pkgs` (read only) |
| `platformio.cli` | the `platformio-nix` command with the PlatformIO of `platformio.pkgs` (read only) |

## The functions

Without flake-parts: `platformio-nix.lib.mkPlatformio pkgs` gives the same functions.

- `lockedPackages { lockFile; }`: the packages of a lock file, one store path each.
- `snapshot { pname; version; src; projects; hashes; … }`: the snapshot of some projects. `projects` lists
  `{ projectDir; environment; }`, `hashes` the hash of each system. For pioarduino it takes `pythonPackages` and
  `espidfPythonPackages` (the packages of the platform's and of ESP-IDF's Python environment, from Nix) and
  `installRounds = 2` (pioarduino installs its ESP-IDF tools in a second round).
- `python`: what pioarduino's Python environments need: `pioarduinoPythonPackages`,
  `pioarduinoEspidfPythonPackages`, `pioarduinoEspidfVenvRecord`, and `packageOverrides`, the packages nixpkgs lacks
  or has in versions pioarduino refuses.
- `buildFirmware { pname; version; src; deps; environment; projectDir ? "."; installFiles ? [ … ]; … }`: runs
  `pio run` offline and copies `installFiles` from the environment's build directory. Other attributes go to
  `stdenv.mkDerivation`, so hooks such as `postInstall` add a project's own steps; they see `PLATFORMIO_CORE_DIR`,
  `PLATFORMIO_LIBDEPS_DIR` and `PLATFORMIO_BUILD_DIR`. ESP-IDF projects in snapshot mode pass `espidf = true` and
  `espidfVenvRecord`, the record of ESP-IDF's Python environment the platform version expects.
- `writeEsptoolFlash { name; chip; images; baud ? null; }`: a program that flashes the images over USB; its arguments
  go to esptool (`--port`, for one).
- `writeEspotaFlash { name; espota; file; defaultHost; … }`: a program that flashes over WiFi with ArduinoOTA's
  `espota.py`.

## Lock mode

```sh
nix run github:tmmy-cc/platformio-nix -- lock -e d1_mini
```

writes `platformio-nix.lock`. It installs the environments' packages once into a temporary directory and pins each:
a registry package with the registry's URL and SHA-256 of every system, a git library with its commit and the hash of
fetchgit, an archive with its hash.

The file is laid out like a `flake.lock`: a `root` node whose inputs map each install path (`platforms/…`,
`packages/…`, `libdeps/<environment>/…`) to a node, and nodes with `original` (what was asked for), `locked` (what is
pinned) and `manifest` (PlatformIO's record of the package). A package that is a program, such as a toolchain, has a
node per system; equal nodes are shared. As with `nix flake lock` and `nix flake update`, `platformio-nix lock` keeps
the nodes of packages whose version did not change and pins only what is new, and `platformio-nix update [name …]`
pins everything again, or the packages it names.

Which versions a project gets is up to `platformio.ini`: pin the platform (`platform = espressif8266@4.2.1`) and the
libraries there, so that the lock file and the project agree. A platform that installs tools outside the registry is
refused: it needs snapshot mode. The registry only serves its archives to PlatformIO clients, so the packages cannot be
flake inputs; the build fetches them with `fetchurl` and PlatformIO's user agent.

## Snapshot mode

Put an empty hash for a system, build, and put the hash the build reports in its place. A snapshot changes with
everything it installs, so a new platform or library version needs new hashes on every system; the build of each
system reports its own.

A platform with its own Python environment (pioarduino's `penv`, and ESP-IDF's) gets it from Nix: the packages of
`pythonPackages` come from nixpkgs, those nixpkgs lacks or has in versions the platform refuses from
`python.packageOverrides` (built from their PyPI sources), and they are linked into the environment, so that the
platform finds them installed and installs nothing. esptool comes from the platform's `tool-esptoolpy`, as the
platform checks. The Python packages are not part of the snapshot, so its hash does not change with PyPI.

pioarduino lists `ecdsa`, which nixpkgs marks insecure for a timing side channel in its signing (CVE-2024-23342);
`packageOverrides` lets it in, since the builds sign nothing.

## Linux and macOS

The prebuilt toolchains are patched with `autoPatchelf` on Linux. On macOS, where the Nix sandbox is often off, a
proxy that does not exist keeps PlatformIO from downloading anything a lock file or snapshot lacks; the build fails
with `HTTPClientError` then.

## Checks

`nix flake check` builds `examples/esp8266` (an ESP8266 project with a registry library) in both modes.

## Related

[platformio2nix](https://github.com/nathanregner/platformio2nix) also locks PlatformIO dependencies for Nix. Snapshot
mode grew out of the firmware builds of a private project.

## Licence

[MIT](LICENSE)
