# Snapshot mode: everything the builds of some PlatformIO projects need from the network, as one fixed-output
# derivation per system. It installs the packages of every project online once with `pio pkg install`, so no toolchain
# runs and nothing a build produces ends up in it; the platform's Python environment is left out and set up again by
# each build. This covers platforms that install more than registry packages (pioarduino's Python packages and ESP-IDF
# tools); the price is one hash per system, which only a build on that system can tell.
#
# After a change, set the system's hash to "" and put the hash the build reports there.
{
  lib,
  stdenv,
  platformio-core,
  uv,
  cacert,
  rsync,
  autoPatchelfHook,
  zlib,
}:
{
  pname,
  version,
  # The project configurations; installing reads nothing else, so code changes leave the snapshot alone.
  src,
  # [ { projectDir; environment; libdepsName ? …; } ]: projectDir relative to src; the project's libraries are kept
  # under libdepsName, by default the last part of projectDir ("project" for ".")
  projects,
  # { <system> = "sha256-…"; }; a missing or empty one fails with the hash to put there
  hashes,
  # Python packages of the platform's environment (pioarduino), pinned with hashes as `uv pip compile
  # --generate-hashes` writes them; installed before the platform asks for them, so it installs nothing.
  pythonRequirements ? null,
  # Left to the platform: esptool comes from its tool-esptoolpy.
  pythonExcludes ? [ "esptool" ],
  # Installed editable into the platform's environment from the snapshot's packages.
  editablePythonPackages ? [ "tool-esptoolpy" ],
  # Python packages of ESP-IDF's own environment, for ESP-IDF projects.
  espidfPythonRequirements ? null,
  # pioarduino installs a tool with idf_tools.py only after a run before fetched its stub; a second round installs
  # what the first left as a stub.
  installRounds ? 1,
}:
let
  inherit (stdenv.hostPlatform) system;
  hash = hashes.${system} or "";
  inherit (platformio-core) python;
  libdepsName =
    project:
    project.libdepsName
      or (if project.projectDir == "." then "project" else baseNameOf project.projectDir);

  # Python paths of PlatformIO, which the platform's build scripts import.
  platformioPath = [
    "${platformio-core}/${python.sitePackages}"
  ]
  ++ map (package: "${package}/${python.sitePackages}") (
    python.pkgs.requiredPythonModules (
      platformio-core.propagatedBuildInputs ++ [ python.pkgs.setuptools ]
    )
  );

  snapshot = stdenv.mkDerivation {
    inherit pname version src;

    nativeBuildInputs = [
      platformio-core
      rsync
    ];

    env = {
      SSL_CERT_FILE = "${cacert}/etc/ssl/certs/ca-bundle.crt";
      PLATFORMIO_SETTING_ENABLE_TELEMETRY = "no";
      PLATFORMIO_SETTING_CHECK_PLATFORMIO_INTERVAL = "3650";
      PLATFORMIO_DISABLE_PROGRESSBAR = "true";
      PYTHONDONTWRITEBYTECODE = "1";
    };

    outputHashMode = "recursive";
    outputHashAlgo = "sha256";
    outputHash = if hash == "" then lib.fakeHash else hash;

    buildPhase = ''
      runHook preBuild

      # Everything the snapshot is made of lives below one directory whose name occurs nowhere else, so that the
      # paths in the snapshot can be normalized without touching other text.
      export WORK_DIR=$TMPDIR/platformio-snapshot-work
      mkdir -p $WORK_DIR
      export HOME=$WORK_DIR
      export PLATFORMIO_CORE_DIR=$WORK_DIR/core

      ${lib.optionalString (pythonRequirements != null) ''
        # The platform's Python environment, with uv from Nix: the one the platform would install is a prebuilt
        # binary. Installed at the pinned versions first, the packages satisfy the platform, which then installs
        # nothing from PyPI.
        ${python.interpreter} -m venv $PLATFORMIO_CORE_DIR/penv
        ln -s ${uv}/bin/uv $PLATFORMIO_CORE_DIR/penv/bin/uv
        printf '%s\n' ${lib.escapeShellArgs pythonExcludes} > $TMPDIR/python-excludes.txt
        ${uv}/bin/uv pip install --quiet --python $PLATFORMIO_CORE_DIR/penv/bin/python \
          --require-hashes --no-deps --excludes $TMPDIR/python-excludes.txt \
          -r ${pythonRequirements}
      ''}
      ${lib.optionalString (espidfPythonRequirements != null) ''
        ${uv}/bin/uv pip install --quiet --python $PLATFORMIO_CORE_DIR/penv/bin/python \
          --require-hashes --no-deps --target $WORK_DIR/python-deps-espidf \
          -r ${espidfPythonRequirements}
      ''}

      for round in $(seq ${toString installRounds}); do
      ${lib.concatMapStrings (project: ''
        PLATFORMIO_LIBDEPS_DIR=$WORK_DIR/libdeps/${libdepsName project} \
          pio pkg install --project-dir ${project.projectDir} --environment ${project.environment}
      '') projects}
      done

      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall

      mkdir -p $out
      rsync -a \
        --exclude /penv --exclude /dist --exclude /.cache --exclude /appstate.json \
        --exclude __pycache__ --exclude '*.egg-info' \
        $PLATFORMIO_CORE_DIR/ $out/core/
      # Git clones keep their commit only; their .git refers to the store.
      if [ -d $WORK_DIR/libdeps ]; then
        rsync -a --exclude __pycache__ --exclude .git $WORK_DIR/libdeps/ $out/libdeps/
      fi
      ${lib.optionalString (pythonRequirements != null) ''
        # The Python packages of the environment, apart from pip, the excluded ones and those installed editable.
        rsync -a \
          --exclude __pycache__ --exclude 'pip' --exclude 'pip-*' --exclude '__editable__*' \
          ${
            lib.concatMapStringsSep " " (name: "--exclude '${name}*' --exclude '_${name}*'") pythonExcludes
          } \
          $PLATFORMIO_CORE_DIR/penv/lib/python*/site-packages/ $out/python-deps/
      ''}
      ${lib.optionalString (espidfPythonRequirements != null) ''
        rsync -a --exclude __pycache__ --exclude 'bin' $WORK_DIR/python-deps-espidf/ $out/python-deps-espidf/
      ''}

      # pip's RECORD files list the installed files with paths that depend on the build sandbox; the builds only add
      # the packages to a search path and never read them.
      if [ -d $out/python-deps ] || [ -d $out/python-deps-espidf ]; then
        find $out/python-deps* -path '*.dist-info/RECORD' -delete
      fi

      # Where the snapshot was made varies between builds; builds put their own core directory back.
      { grep -rlI --null "$PLATFORMIO_CORE_DIR" $out || true; } | xargs -0 --no-run-if-empty \
        sed -i "s|$PLATFORMIO_CORE_DIR|@PLATFORMIO_CORE_DIR@|g"
      { grep -rlI --null "$WORK_DIR" $out || true; } | xargs -0 --no-run-if-empty \
        sed -i "s|$WORK_DIR|@WORK_DIR@|g"

      # A fixed-output snapshot may not refer to the store; name what does.
      if grep -rlaF ${builtins.storeDir}/ $out > $TMPDIR/store-refs; then
        echo "The snapshot refers to the store:" >&2
        while read -r file; do
          echo "  $file: $(grep -oaE '${builtins.storeDir}/[a-z0-9]{32}-[^/"'"'"' ]*' "$file" | sort -u | tr '\n' ' ')" >&2
        done < $TMPDIR/store-refs
        exit 1
      fi

      runHook postInstall
    '';

    dontFixup = true;

    meta.description = "PlatformIO packages, libraries and Python packages of ${pname}";
  };
in
snapshot.overrideAttrs (old: {
  passthru = (old.passthru or { }) // {
    # Builds call this with the project's libraries' name and whether it is an ESP-IDF project, and get the shell
    # that sets up PLATFORMIO_CORE_DIR and PLATFORMIO_LIBDEPS_DIR from the snapshot.
    setupScriptFor =
      {
        project,
        espidf ? false,
        espidfVenvRecord ? null,
      }:
      ''
        cp -r ${snapshot}/core $PLATFORMIO_CORE_DIR
        # A project without libraries has none in the snapshot.
        if [ -d ${snapshot}/libdeps/${project} ]; then
          cp -r ${snapshot}/libdeps/${project} $PLATFORMIO_LIBDEPS_DIR
        else
          mkdir -p $PLATFORMIO_LIBDEPS_DIR
        fi
        chmod -R u+w $PLATFORMIO_CORE_DIR $PLATFORMIO_LIBDEPS_DIR
        { grep -rlI --null @PLATFORMIO_CORE_DIR@ $PLATFORMIO_CORE_DIR || true; } | xargs -0 --no-run-if-empty \
          sed -i "s|@PLATFORMIO_CORE_DIR@|$PLATFORMIO_CORE_DIR|g"

        # The snapshot keeps the tools the platform installs in tools/ and only stubs of them in packages/; the
        # builds find them in packages/ with the package manager's record of where they came from.
        if [ -d $PLATFORMIO_CORE_DIR/tools ]; then
          ${python.interpreter} ${./scripts/materialize-tools.py} $PLATFORMIO_CORE_DIR
        fi

        ${lib.optionalString (pythonRequirements != null) ''
          # The platform's Python environment, of the Python PlatformIO runs on so the platform keeps it.
          cp -r ${snapshot}/python-deps $TMPDIR/python-deps
          chmod -R u+w $TMPDIR/python-deps
          penv=$PLATFORMIO_CORE_DIR/penv
          ${python.interpreter} -m venv $penv
          printf '%s\n' $TMPDIR/python-deps ${lib.escapeShellArgs platformioPath} \
            > $penv/${python.sitePackages}/platformio-nix.pth
          ln -s ${uv}/bin/uv $penv/bin/uv
          ${lib.concatMapStrings (package: ''
            $penv/bin/python -m pip install --quiet --no-index --no-deps --no-build-isolation \
              --editable $PLATFORMIO_CORE_DIR/packages/${package}
          '') editablePythonPackages}
        ''}

        ${lib.optionalString espidf ''
          # ESP-IDF's own environment (.espidf-<version>) with the snapshot's packages. The record of the packages
          # it was made with matches what the platform expects, and .pio_skip_pypackages keeps it from installing
          # any; otherwise it would make the environment again from the network.
          cp -r ${snapshot}/python-deps-espidf $TMPDIR/python-deps-espidf
          chmod -R u+w $TMPDIR/python-deps-espidf
          idf=$PLATFORMIO_CORE_DIR/packages/framework-espidf
          idfVersion=$(sed -nE 's/^set\(IDF_VERSION_(MAJOR|MINOR|PATCH) ([0-9]+)\)/\2/p' \
            $idf/tools/cmake/version.cmake | paste -sd.)
          idfEnv=$penv/.espidf-$idfVersion
          ${python.interpreter} -m venv $idfEnv
          echo $TMPDIR/python-deps-espidf > $idfEnv/${python.sitePackages}/platformio-nix.pth
          touch $idf/.pio_skip_pypackages
          $idfEnv/bin/python ${./scripts/espidf-venv-record.py} \
            ${lib.escapeShellArg (builtins.toJSON espidfVenvRecord)} > $idfEnv/pio-idf-venv.json
        ''}

        ${lib.optionalString stdenv.hostPlatform.isLinux ''
          autoPatchelf $PLATFORMIO_CORE_DIR/packages \
            $(test -d $PLATFORMIO_CORE_DIR/tools && echo $PLATFORMIO_CORE_DIR/tools) \
            ${lib.optionalString (pythonRequirements != null) "$TMPDIR/python-deps"} \
            ${lib.optionalString espidf "$TMPDIR/python-deps-espidf"}
        ''}
      '';
    # What the builds need on Linux to patch the prebuilt toolchains in the copied snapshot.
    setupInputs = lib.optionals stdenv.hostPlatform.isLinux [ autoPatchelfHook ];
    setupLibraries = lib.optionals stdenv.hostPlatform.isLinux [
      stdenv.cc.cc.lib
      zlib
    ];
  };
})
