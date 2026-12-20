# Lock mode: the PlatformIO packages and libraries of a project, one store path per artefact, fetched from the URLs
# and hashes of a lock file (platformio-nix-lock writes it). Each artefact is fetched for the system it runs on, so one
# lock file serves every system it names.
{
  lib,
  stdenv,
  fetchurl,
  fetchgit,
  autoPatchelfHook,
  unzip,
  zlib,
  runCommand,
}:
{
  lockFile,
  name ? "platformio-packages",
}:
let
  lock = lib.importJSON lockFile;
  inherit (stdenv.hostPlatform) system;

  sourceOf =
    path: entry:
    let
      source =
        entry.src.universal or entry.src.systems.${system}
          or (throw "${lockFile}: ${path} has no archive for ${system}");
    in
    if source.type == "git" then
      fetchgit {
        inherit (source) url rev hash;
        fetchSubmodules = source.fetchSubmodules or false;
      }
    else
      fetchurl {
        inherit (source) url hash;
        name = builtins.baseNameOf source.url;
        # The PlatformIO registry only serves its archives to PlatformIO clients.
        curlOptsList = [
          "--user-agent"
          "PlatformIO/6.1"
        ];
      };

  # Libraries are sources the build compiles; platforms and tools may carry prebuilt programs.
  hasPrograms = path: !(lib.hasPrefix "libdeps/" path);

  artefact =
    path: entry:
    stdenv.mkDerivation {
      pname = "platformio-${entry.manifest.name}";
      inherit (entry.manifest) version;
      src = sourceOf path entry;

      nativeBuildInputs = [
        unzip
      ]
      ++ lib.optionals (stdenv.hostPlatform.isLinux && hasPrograms path) [ autoPatchelfHook ];
      # Runtime libraries of the prebuilt toolchains; their debuggers link against more than a build needs.
      buildInputs = lib.optionals stdenv.hostPlatform.isLinux [
        stdenv.cc.cc.lib
        zlib
      ];
      autoPatchelfIgnoreMissingDeps = [ "*" ];

      # PlatformIO takes the directory that holds the package's manifest as its root; an archive that wraps
      # everything in one directory (a GitHub archive, for one) is unwrapped like that.
      unpackPhase = ''
        runHook preUnpack
        mkdir unpacked
        if [ -d "$src" ]; then
          cp -r "$src"/. unpacked/
        else
          case "$src" in
            *.zip) unzip -q "$src" -d unpacked ;;
            *) tar -xf "$src" -C unpacked ;;
          esac
        fi
        root=unpacked
        while [ "$(ls -A "$root" | wc -l)" -eq 1 ] && [ -d "$root/$(ls -A "$root")" ] \
          && ! ls "$root" | grep -qE '^(package|library|platform)\.json$|^library\.properties$'; do
          root="$root/$(ls -A "$root")"
        done
        sourceRoot="$root"
        runHook postUnpack
      '';

      dontConfigure = true;
      dontBuild = true;

      installPhase = ''
        runHook preInstall
        cp -r . "$out"
        chmod -R u+w "$out"
        printf '%s' ${lib.escapeShellArg (builtins.toJSON entry.manifest)} > "$out/.piopm"
        runHook postInstall
      '';

      # The cross toolchains' target libraries must stay as they are, and their scripts run with the build's tools.
      dontStrip = true;
      dontPatchShebangs = true;
    };

  artefacts = lib.mapAttrs artefact lock.packages;
in
assert lib.assertMsg (
  lock.version == 1
) "${lockFile}: unsupported lock file version ${toString lock.version}";
runCommand name
  {
    passthru = {
      packages = artefacts;
      # Puts the packages where PlatformIO looks for them: platforms and tools as links into the store, libraries as
      # writable copies, since PlatformIO records its build state next to them.
      setupScript = ''
        mkdir -p "$PLATFORMIO_CORE_DIR" "$PLATFORMIO_LIBDEPS_DIR"
        ${lib.concatStrings (
          lib.mapAttrsToList (
            path: drv:
            if lib.hasPrefix "libdeps/" path then
              ''
                mkdir -p "$PLATFORMIO_LIBDEPS_DIR/${dirOf (lib.removePrefix "libdeps/" path)}"
                cp -r ${drv} "$PLATFORMIO_LIBDEPS_DIR/${lib.removePrefix "libdeps/" path}"
                chmod -R u+w "$PLATFORMIO_LIBDEPS_DIR/${lib.removePrefix "libdeps/" path}"
              ''
            else
              ''
                mkdir -p "$PLATFORMIO_CORE_DIR/${dirOf path}"
                ln -s ${drv} "$PLATFORMIO_CORE_DIR/${path}"
              ''
          ) artefacts
        )}
      '';
    };
  }
  ''
    mkdir -p "$out"
    ${lib.concatStrings (
      lib.mapAttrsToList (path: drv: ''
        mkdir -p "$out/${dirOf path}"
        ln -s ${drv} "$out/${path}"
      '') artefacts
    )}
  ''
