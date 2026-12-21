# Snapshot mode: everything the builds of some PlatformIO projects need from the PlatformIO registry, as one
# fixed-output derivation per system. It installs the packages of every project online once with `pio pkg install`,
# so no toolchain runs and nothing a build produces ends up in it. This covers platforms that install more than
# registry packages (pioarduino's ESP-IDF tools); the price is one hash per system, which only a build on that system
# can tell.
#
# Python packages a platform wants in its own environment (pioarduino's penv) and in ESP-IDF's come from Nix
# (pythonPackages, espidfPythonPackages): they are not in the snapshot, and nothing installs them from PyPI.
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
  # ps: [ … ]: the packages of the platform's environment (penv), from the package set of PlatformIO's Python
  # extended by lib/python.nix; pioarduino: platformio.lib.python.pioarduinoPythonPackages.
  pythonPackages ? null,
  # ps: [ … ]: the packages of ESP-IDF's environment, for ESP-IDF projects; pioarduino:
  # platformio.lib.python.pioarduinoEspidfPythonPackages.
  espidfPythonPackages ? null,
  # The package whose esptool the platform's environment uses.
  esptoolPackage ? "tool-esptoolpy",
  # pioarduino installs a tool with idf_tools.py only after a run before fetched its stub; a second round installs
  # what the first left as a stub.
  installRounds ? 1,
}:
let
  inherit (stdenv.hostPlatform) system;
  hash = hashes.${system} or "";
  inherit (platformio-core) python;
  pythonLib = import ./python.nix;
  platformEnv = pythonLib.environment platformio-core pythonPackages;
  espidfEnv = pythonLib.environment platformio-core espidfPythonPackages;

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

  # The platform's environment, a virtual environment of PlatformIO's Python as the platform expects it. The packages
  # of the Nix environment are linked into it, so that the platform's `uv pip list` finds them installed and installs
  # nothing; their metadata (*.dist-info) is copied, since uv does not follow links to directories. PlatformIO's own
  # path comes after them.
  makePenv = ''
    penv=$PLATFORMIO_CORE_DIR/penv
    ${python.interpreter} -m venv --without-pip $penv
    for entry in ${platformEnv}/${python.sitePackages}/*; do
      case "$entry" in
        *.dist-info) cp -rL "$entry" $penv/${python.sitePackages}/ ;;
        *) ln -s "$entry" $penv/${python.sitePackages}/ ;;
      esac
    done
    chmod -R u+w $penv/${python.sitePackages}
    printf '%s\n' ${lib.escapeShellArgs platformioPath} > $penv/${python.sitePackages}/platformio-nix.pth
    ln -s ${uv}/bin/uv $penv/bin/uv
  '';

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

      ${lib.optionalString (pythonPackages != null) makePenv}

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

    meta.description = "PlatformIO packages and libraries of ${pname}";
  };
in
snapshot.overrideAttrs (old: {
  passthru = (old.passthru or { }) // {
    inherit platformEnv espidfEnv;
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

        ${lib.optionalString (pythonPackages != null) ''
          ${makePenv}
          # esptool from the platform's package, as the platform checks: imported from that directory, with the
          # programs its setup.py declares.
          esptool=$PLATFORMIO_CORE_DIR/packages/${esptoolPackage}
          echo $esptool >> $penv/${python.sitePackages}/platformio-nix.pth
          for entry in esptool:esptool:_main espsecure:espsecure:_main espefuse:espefuse:_main \
              esp_rfc2217_server:esp_rfc2217_server:main; do
            IFS=: read -r program module function <<< "$entry"
            printf '#!%s\nimport sys\nfrom %s import %s\nsys.exit(%s())\n' \
              $penv/bin/python $module $function $function > $penv/bin/$program
            chmod +x $penv/bin/$program
          done
        ''}

        ${lib.optionalString espidf ''
          # ESP-IDF's own environment (.espidf-<version>) with the packages of espidfPythonPackages. The record of
          # the packages it was made with matches what the platform expects, and .pio_skip_pypackages keeps it from
          # installing any; otherwise it would make the environment again from the network.
          idf=$PLATFORMIO_CORE_DIR/packages/framework-espidf
          idfVersion=$(sed -nE 's/^set\(IDF_VERSION_(MAJOR|MINOR|PATCH) ([0-9]+)\)/\2/p' \
            $idf/tools/cmake/version.cmake | paste -sd.)
          idfEnv=$penv/.espidf-$idfVersion
          ${python.interpreter} -m venv --without-pip $idfEnv
          echo ${espidfEnv}/${python.sitePackages} > $idfEnv/${python.sitePackages}/platformio-nix.pth
          touch $idf/.pio_skip_pypackages
          $idfEnv/bin/python ${./scripts/espidf-venv-record.py} \
            ${lib.escapeShellArg (builtins.toJSON espidfVenvRecord)} > $idfEnv/pio-idf-venv.json
        ''}

        ${lib.optionalString stdenv.hostPlatform.isLinux ''
          autoPatchelf $PLATFORMIO_CORE_DIR/packages \
            $(test -d $PLATFORMIO_CORE_DIR/tools && echo $PLATFORMIO_CORE_DIR/tools)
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
