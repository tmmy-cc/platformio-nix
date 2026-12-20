# The examples, built as checks with the flake-parts module itself: the same project in lock mode and in snapshot mode.
{
  perSystem =
    { config, lib, ... }:
    {
      platformio.firmwares = {
        example-esp8266 = {
          src = ./esp8266;
          environment = "d1_mini";
          lockFile = ./esp8266/platformio-lock.json;
        };
        example-esp8266-snapshot = {
          src = ./esp8266;
          environment = "d1_mini";
          deps = config.platformio.lib.snapshot {
            pname = "example-esp8266-snapshot";
            version = "1";
            src = lib.fileset.toSource {
              root = ./esp8266;
              fileset = ./esp8266/platformio.ini;
            };
            projects = [
              {
                projectDir = ".";
                environment = "d1_mini";
              }
            ];
            hashes = builtins.fromJSON (builtins.readFile ./esp8266/snapshot-hashes.json);
          };
        };
      };
    };
}
