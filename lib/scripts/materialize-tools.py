"""Puts the tools the platform installs below core/tools/ into core/packages/.

`pio pkg install` leaves a stub in packages/ for each of them (package.json,
tools.json and a record that names the download), while `pio run` copies the
installed tool there and records its directory in tools/ as the origin.
"""

import json
import os
import shutil
import sys

core = sys.argv[1]
tools = os.path.join(core, "tools")
for name in sorted(os.listdir(tools)):
    source = os.path.join(tools, name)
    target = os.path.join(core, "packages", name)
    with open(os.path.join(source, "package.json")) as f:
        version = json.load(f)["version"]
    shutil.rmtree(target, ignore_errors=True)
    shutil.copytree(source, target, symlinks=True)
    record = {
        "type": "tool",
        "name": name,
        "version": version,
        "spec": {
            "owner": None,
            "id": None,
            "name": name,
            "requirements": None,
            "uri": "file://" + source,
        },
    }
    with open(os.path.join(target, ".piopm"), "w") as f:
        json.dump(record, f)
