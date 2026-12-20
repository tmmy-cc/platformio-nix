# Builds one environment of a PlatformIO project offline, from the packages of `lockedPackages` or `snapshot`.
# Every other attribute goes to stdenv.mkDerivation, so a project adds its own steps with the usual hooks (postInstall,
# for one); they see PLATFORMIO_CORE_DIR, PLATFORMIO_LIBDEPS_DIR and PLATFORMIO_BUILD_DIR.
{
  lib,
  stdenv,
  platformio-core,
}:
{
  pname,
  version,
  src,
  # What PlatformIO needs: `lockedPackages { … }` or `snapshot { … }`.
  deps,
  # The `pio run --environment`.
  environment,
  # The project directory, relative to src.
  projectDir ? ".",
  # Files of the environment's build directory that go to $out.
  installFiles ? [
    "firmware.bin"
    "firmware.elf"
  ],
  # Snapshot mode: the name of the project's libraries in the snapshot, as there: by default the last part of its
  # directory ("project" for ".").
  libdepsName ? (if projectDir == "." then "project" else baseNameOf projectDir),
  # Snapshot mode: another environment of the project whose libraries this one uses as its own.
  libdepsFrom ? null,
  # Snapshot mode: an ESP-IDF project, with the record of ESP-IDF's Python environment the platform expects
  # ({ version; deps; }, see lib/scripts/espidf-venv-record.py).
  espidf ? false,
  espidfVenvRecord ? null,
  ...
}@args:
let
  setupScript =
    if deps ? setupScriptFor then
      deps.setupScriptFor {
        project = libdepsName;
        inherit espidf espidfVenvRecord;
      }
    else
      deps.setupScript;
in
assert lib.assertMsg (
  !espidf || espidfVenvRecord != null
) "${pname}: an ESP-IDF build needs espidfVenvRecord";
stdenv.mkDerivation (
  removeAttrs args [
    "deps"
    "environment"
    "projectDir"
    "installFiles"
    "libdepsName"
    "libdepsFrom"
    "espidf"
    "espidfVenvRecord"
  ]
  // {
    nativeBuildInputs = [ platformio-core ] ++ deps.setupInputs or [ ] ++ args.nativeBuildInputs or [ ];
    buildInputs = deps.setupLibraries or [ ] ++ args.buildInputs or [ ];
    # A snapshot's setup patches the copied toolchains itself; they ship debuggers that link against more than a
    # build needs.
    autoPatchelfIgnoreMissingDeps = [ "*" ];
    dontAutoPatchelf = true;

    env = {
      PLATFORMIO_SETTING_ENABLE_TELEMETRY = "no";
      PLATFORMIO_SETTING_CHECK_PLATFORMIO_INTERVAL = "3650";
      PLATFORMIO_DISABLE_PROGRESSBAR = "true";
      PYTHONDONTWRITEBYTECODE = "1";
      # Everything comes from the lock file or the snapshot: a proxy that does not exist makes any download
      # PlatformIO still tries fail, also where builds are not sandboxed.
      http_proxy = "http://127.0.0.1:9";
      https_proxy = "http://127.0.0.1:9";
      HTTP_PROXY = "http://127.0.0.1:9";
      HTTPS_PROXY = "http://127.0.0.1:9";
    }
    // args.env or { };

    configurePhase = ''
      runHook preConfigure
      export HOME=$TMPDIR
      export PLATFORMIO_CORE_DIR=$TMPDIR/core
      export PLATFORMIO_LIBDEPS_DIR=$TMPDIR/libdeps
      export PLATFORMIO_BUILD_DIR=$TMPDIR/build
      ${setupScript}
      runHook postConfigure
    '';

    buildPhase = ''
      runHook preBuild
      ${lib.optionalString (libdepsFrom != null) ''
        chmod -R u+w $PLATFORMIO_LIBDEPS_DIR
        cp -r $PLATFORMIO_LIBDEPS_DIR/${libdepsFrom} $PLATFORMIO_LIBDEPS_DIR/${environment}
      ''}
      pio run --project-dir ${projectDir} --environment ${environment}
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      mkdir -p $out
      ${lib.concatMapStrings (file: ''
        cp $PLATFORMIO_BUILD_DIR/${environment}/${file} $out/
      '') installFiles}
      runHook postInstall
    '';

    dontFixup = args.dontFixup or true;

    passthru = (args.passthru or { }) // {
      inherit deps environment;
    };
  }
)
