# Programs that write a built firmware to a board.
{
  lib,
  writeShellApplication,
  esptool,
  python3,
}:
{
  # Over USB with esptool. Arguments to the program go to esptool before write-flash (--port, for one); without a
  # port esptool takes the serial port it finds.
  writeEsptoolFlash =
    {
      name,
      chip,
      # [ { offset = "0x0"; file = "${firmware}/firmware.bin"; } ]
      images,
      # Some boards' USB serial adapters lose data at esptool's default of 460800 baud.
      baud ? null,
    }:
    writeShellApplication {
      inherit name;
      runtimeInputs = [ esptool ];
      text = ''
        exec esptool --chip ${chip} ${lib.optionalString (baud != null) "--baud ${toString baud}"} "$@" \
          write-flash ${lib.concatMapStringsSep " " (image: "${image.offset} ${image.file}") images}
      '';
    };

  # Over WiFi with espota.py of an Arduino core (ArduinoOTA), to a board that is awake. The program takes the host
  # as its argument; the OTA password, if any, comes from the variable named in passwordVariable.
  writeEspotaFlash =
    {
      name,
      espota,
      file,
      defaultHost,
      port ? 8266,
      passwordVariable ? "OTA_PASSWORD",
    }:
    writeShellApplication {
      inherit name;
      runtimeInputs = [ python3 ];
      text = ''
        host="''${1:-${defaultHost}}"
        auth=()
        if [ -n "''${${passwordVariable}:-}" ]; then
          auth=(--auth="''$${passwordVariable}")
        fi
        exec python3 ${espota} --ip="$host" --port=${toString port} "''${auth[@]}" --file=${file} --progress
      '';
    };
}
