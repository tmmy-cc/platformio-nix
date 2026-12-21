# The Python environments pioarduino (platform-espressif32) builds in, from Nix instead of PyPI: the packages
# nixpkgs lacks, or has in versions pioarduino refuses, as an extension of a Python package set, and the lists of what
# goes into the platform's environment and into ESP-IDF's.
rec {
  # An extension of the package set of PlatformIO's Python (python.override { packageOverrides = …; }).
  packageOverrides = final: prev: {
    # pioarduino lists ecdsa, which nixpkgs marks insecure for a timing side channel in its signing (CVE-2024-23342).
    # The builds sign nothing; it is in the environment so that the platform finds what it lists.
    ecdsa = prev.ecdsa.overridePythonAttrs (old: {
      meta = old.meta // {
        knownVulnerabilities = [ ];
      };
    });

    # pioarduino asks for marshmallow 3 and starlette below 1.
    marshmallow = final.buildPythonPackage rec {
      pname = "marshmallow";
      version = "3.26.2";
      pyproject = true;
      src = final.fetchPypi {
        inherit pname version;
        hash = "sha256-u+KttaA+bjVxtXP0JSfG/pJuF0Z4M2YL69EVk6uN/Vc=";
      };
      build-system = [ final.flit-core ];
      dependencies = [ final.packaging ];
      pythonImportsCheck = [ "marshmallow" ];
    };

    starlette = final.buildPythonPackage rec {
      pname = "starlette";
      version = "0.52.1";
      pyproject = true;
      src = final.fetchPypi {
        inherit pname version;
        hash = "sha256-g07dGwojFnaUKS6U9Zd3O8P4nzYr5u/+4ZgWWjXWKTM=";
      };
      build-system = [ final.hatchling ];
      dependencies = [
        final.anyio
        final.typing-extensions
      ];
      pythonImportsCheck = [ "starlette" ];
    };

    # PlatformIO Core as pioarduino ships it; the platform's build scripts import it from its environment.
    pioarduino = final.buildPythonPackage rec {
      pname = "pioarduino";
      version = "6.2.0";
      pyproject = true;
      src = final.fetchPypi {
        inherit pname version;
        hash = "sha256-gqD4l4aqMwRXeVO/Xfq3WAKyR08WQnWpT/5oxGER0K0=";
      };
      build-system = [ final.setuptools ];
      dependencies = with final; [
        ajsonrpc
        bottle
        certifi
        chardet
        click
        colorama
        intelhex
        marshmallow
        pyelftools
        pyserial
        requests
        rich-click
        semantic-version
        starlette
        tabulate
        uvicorn
        wsproto
      ];
      pythonRelaxDeps = true;
      pythonImportsCheck = [ "platformio" ];
    };

    littlefs-python = final.buildPythonPackage rec {
      pname = "littlefs-python";
      version = "0.19.0";
      pyproject = true;
      src = final.fetchPypi {
        pname = "littlefs_python";
        inherit version;
        hash = "sha256-TOjG7usnA6uvjLYPLatiSxevQrE989vGxC1BQrrXmlk=";
      };
      build-system = with final; [
        setuptools
        setuptools-scm
        wheel
        cython
      ];
      pythonImportsCheck = [ "littlefs" ];
    };

    fatfs-ng = final.buildPythonPackage rec {
      pname = "fatfs-ng";
      version = "0.1.15";
      pyproject = true;
      src = final.fetchPypi {
        pname = "fatfs_ng";
        inherit version;
        hash = "sha256-qwSMf3s8+IxVi6mHEWr8vYa6/bMUXcaGWhULUMaADAs=";
      };
      build-system = with final; [
        setuptools
        cython
      ];
      pythonImportsCheck = [ "fatfs" ];
    };

    esp-pylib = final.buildPythonPackage rec {
      pname = "esp-pylib";
      version = "1.2.0";
      pyproject = true;
      src = final.fetchPypi {
        pname = "esp_pylib";
        inherit version;
        hash = "sha256-UfDESg96kv3e2cq1S96SRBsitGT31oTtF5r7VwAL7XA=";
      };
      build-system = with final; [
        setuptools
        wheel
      ];
      dependencies = [ final.rich ];
      pythonImportsCheck = [ "esp_pylib" ];
    };

    esp-coredump = final.buildPythonPackage rec {
      pname = "esp-coredump";
      version = "1.17.2";
      pyproject = true;
      src = final.fetchPypi {
        pname = "esp_coredump";
        inherit version;
        hash = "sha256-fA6zJATI+SvlCvDoOyuxSjPuxIC2ysdqhngw1WQHSmo=";
      };
      build-system = [ final.setuptools ];
      dependencies = with final; [
        click
        construct
        esp-pylib
        pygdbmi
        rich
        rich-click
      ];
      # esptool comes from the platform's tool-esptoolpy, so esp_coredump only imports in the platform's environment.
      pythonRemoveDeps = [ "esptool" ];
      pythonRelaxDeps = true;
    };

    idf-component-manager = final.buildPythonPackage rec {
      pname = "idf-component-manager";
      version = "2.4.11";
      pyproject = true;
      src = final.fetchPypi {
        pname = "idf_component_manager";
        inherit version;
        hash = "sha256-gGeiA5R/JMFtP4ltwvpK8nQ0ff9bwLqcrfUAASnwW8s=";
      };
      build-system = [ final.setuptools ];
      dependencies = with final; [
        click
        colorama
        jsonref
        psutil
        pydantic
        pydantic-core
        pydantic-settings
        pyparsing
        requests
        requests-file
        requests-toolbelt
        ruamel-yaml
        tqdm
        truststore
      ];
      pythonRelaxDeps = true;
      pythonImportsCheck = [ "idf_component_manager" ];
    };

    esp-idf-kconfig = final.buildPythonPackage rec {
      pname = "esp-idf-kconfig";
      version = "3.7.0";
      pyproject = true;
      src = final.fetchPypi {
        pname = "esp_idf_kconfig";
        inherit version;
        hash = "sha256-V8xdiwN0HB1tn7Pq2sXJJVJ3l7YSB82ke25AfhN2/5U=";
      };
      build-system = [ final.setuptools ];
      dependencies = with final; [
        pyparsing
        rich
      ];
      pythonImportsCheck = [ "kconfgen" ];
    };
  };

  # What builder/penv_setup.py of platform-espressif32 55.03.x lists for its environment, and what esptool of its
  # tool-esptoolpy needs (esptool itself comes from that package).
  pioarduinoPythonPackages =
    ps: with ps; [
      bitstring
      certifi
      click
      cryptography
      ecdsa
      esp-coredump
      esp-idf-size
      fatfs-ng
      intelhex
      littlefs-python
      pioarduino
      pyelftools
      pyserial
      pyyaml
      reedsolo
      rich
      rich-click
      zopfli
    ];

  # What builder/frameworks/espidf.py of platform-espressif32 55.03.x lists for ESP-IDF's environment, with the
  # record (espidfVenvRecord) the platform keeps of it.
  pioarduinoEspidfPythonPackages =
    ps: with ps; [
      cryptography
      esp-idf-kconfig
      idf-component-manager
      pyparsing
    ];

  pioarduinoEspidfVenvRecord = {
    version = "1.0.0";
    deps = {
      cryptography = "~=44.0.0";
      pyparsing = ">=3.1.0,<4";
      idf-component-manager = "~=2.4.11";
      esp-idf-kconfig = "~=3.7.0";
    };
  };

  # The Python of `platformio-core` with these packages, and an environment of the packages `packages` picks.
  pythonFor = platformio-core: platformio-core.python.override { inherit packageOverrides; };
  environment = platformio-core: packages: (pythonFor platformio-core).withPackages packages;
}
