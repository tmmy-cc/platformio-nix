"""Prints the record pioarduino keeps of ESP-IDF's Python environment (pio-idf-venv.json).

ensure_python_venv_available() in builder/frameworks/espidf.py of platform-espressif32 makes the environment again
when the record does not match: its format version, the Python version and a hash of the packages
_get_python_deps() lists. The argument is a JSON object {"version": <format version>, "deps": {<package>: <spec>}}
that names them as the platform version in use does.
"""

import hashlib
import json
import sys

record = json.loads(sys.argv[1])
print(
    json.dumps(
        {
            "version": record["version"],
            "python_version": "{0}.{1}.{2}-{3}.{4}".format(*list(sys.version_info)),
            "deps_hash": hashlib.sha256(json.dumps(record["deps"], sort_keys=True).encode()).hexdigest(),
        },
        indent=2,
    )
)
