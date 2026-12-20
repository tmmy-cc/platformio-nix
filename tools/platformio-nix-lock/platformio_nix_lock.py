"""Writes the lock file of lock mode: where each PlatformIO package and library of a project comes from, per system.

It installs the packages of the named environments online once into a temporary directory with `pio pkg install`
and reads PlatformIO's record of each (.piopm). Registry packages get the URL and SHA-256 of every system from the
registry, git libraries their commit and the hash of fetchgit, other URLs the hash of their archive.
"""

import argparse
import base64
import hashlib
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import urllib.parse
import urllib.request

REGISTRY = "https://api.registry.platformio.org/v3/packages"
USER_AGENT = "PlatformIO/6.1"
LOCK_VERSION = 1

# Nix system -> PlatformIO system name.
SYSTEMS = {
    "aarch64-darwin": "darwin_arm64",
    "aarch64-linux": "linux_aarch64",
    "x86_64-linux": "linux_x86_64",
}


def sri(hex_digest):
    return "sha256-" + base64.b64encode(bytes.fromhex(hex_digest)).decode()


def fetch(url):
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(request, timeout=120) as reply:
        return reply.read()


def registry_source(manifest, systems):
    spec = manifest["spec"]
    owner, kind, name = spec["owner"], manifest["type"], spec["name"]
    package = json.loads(fetch(f"{REGISTRY}/{owner}/{kind}/{urllib.parse.quote(name)}"))
    release = next((v for v in package["versions"] if v["name"] == manifest["version"]), None)
    if release is None:
        raise SystemExit(f"{owner}/{name} {manifest['version']} is not in the registry")
    archives = {}
    for nix_system in systems:
        pio_system = SYSTEMS[nix_system]
        file = next((f for f in release["files"] if "*" in f["system"] or pio_system in f["system"]), None)
        if file is None:
            print(f"note: {owner}/{name} has no archive for {nix_system}", file=sys.stderr)
            continue
        archives[nix_system] = {"type": "url", "url": file["download_url"], "hash": sri(file["checksum"]["sha256"])}
    first = next(iter(archives.values()), None)
    if first is not None and len(archives) == len(systems) and all(a == first for a in archives.values()):
        return {"universal": first}
    return {"systems": archives}


def git_source(uri, version):
    url, _, ref = uri.removeprefix("git+").partition("#")
    # PlatformIO records the commit it checked out as "<version>+sha.<short commit>".
    short = re.search(r"\+sha\.([0-9a-f]+)$", version)
    if short is None:
        raise SystemExit(f"{uri}: no commit in the version {version}")
    heads = subprocess.run(["git", "ls-remote", url], check=True, capture_output=True, text=True).stdout
    commits = {line.split()[0] for line in heads.splitlines() if line.split()[0].startswith(short.group(1))}
    if len(commits) == 1:
        rev = commits.pop()
    else:
        # Not the tip of any ref: resolve the short commit in a clone.
        with tempfile.TemporaryDirectory() as clone:
            subprocess.run(["git", "clone", "--quiet", "--filter=blob:none", "--no-checkout", url, clone], check=True)
            rev = subprocess.run(
                ["git", "-C", clone, "rev-parse", short.group(1)], check=True, capture_output=True, text=True
            ).stdout.strip()
    prefetch = json.loads(
        subprocess.run(
            ["nix-prefetch-git", "--quiet", "--url", url, "--rev", rev, "--fetch-submodules"],
            check=True,
            capture_output=True,
            text=True,
        ).stdout
    )
    return {
        "universal": {"type": "git", "url": url, "rev": rev, "hash": prefetch["hash"], "fetchSubmodules": True}
    }


def url_source(uri):
    digest = hashlib.sha256(fetch(uri)).hexdigest()
    return {"universal": {"type": "url", "url": uri, "hash": sri(digest)}}


def source_of(manifest, systems):
    uri = manifest["spec"].get("uri")
    if uri is None:
        return registry_source(manifest, systems)
    if uri.startswith("git+"):
        return git_source(uri, manifest["version"])
    if uri.startswith(("http://", "https://")):
        return url_source(uri)
    raise SystemExit(f"{manifest['name']}: {uri} is neither a registry package nor a URL; lock mode cannot fetch it")


def installed(root, prefix):
    """(lock path, manifest) of every package below root/<kind>/ that has PlatformIO's record."""
    for kind in ("platforms", "packages"):
        directory = root / kind
        if not directory.is_dir():
            continue
        for package in sorted(directory.iterdir()):
            record = package / ".piopm"
            if record.is_file():
                yield f"{prefix}{kind}/{package.name}", json.loads(record.read_text())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project-dir", default=".", help="the PlatformIO project (default: .)")
    parser.add_argument("--environment", "-e", action="append", required=True, help="an environment to lock")
    parser.add_argument("--output", "-o", help="the lock file (default: <project>/platformio-lock.json)")
    parser.add_argument("--system", action="append", choices=sorted(SYSTEMS), help="a system to lock (default: all)")
    options = parser.parse_args()

    project = pathlib.Path(options.project_dir).resolve()
    output = pathlib.Path(options.output) if options.output else project / "platformio-lock.json"
    systems = options.system or sorted(SYSTEMS)

    with tempfile.TemporaryDirectory(prefix="platformio-nix-lock-") as work:
        work = pathlib.Path(work)
        env = dict(os.environ)
        env.update(
            HOME=str(work),
            PLATFORMIO_CORE_DIR=str(work / "core"),
            PLATFORMIO_LIBDEPS_DIR=str(work / "libdeps"),
            PLATFORMIO_SETTING_ENABLE_TELEMETRY="no",
            PLATFORMIO_DISABLE_PROGRESSBAR="true",
        )
        for environment in options.environment:
            subprocess.run(
                ["pio", "pkg", "install", "--project-dir", str(project), "--environment", environment],
                check=True,
                env=env,
            )
        tools = work / "core" / "tools"
        if tools.is_dir() and any(tools.iterdir()):
            raise SystemExit(
                "the platform installs tools outside the registry (core/tools); lock mode cannot pin them, "
                "use snapshot mode"
            )

        packages = {}
        for path, manifest in installed(work / "core", ""):
            packages[path] = {"manifest": manifest, "src": source_of(manifest, systems)}
        libdeps = work / "libdeps"
        for environment in sorted(libdeps.iterdir()) if libdeps.is_dir() else []:
            for library in sorted(environment.iterdir()):
                record = library / ".piopm"
                if record.is_file():
                    manifest = json.loads(record.read_text())
                    packages[f"libdeps/{environment.name}/{library.name}"] = {
                        "manifest": manifest,
                        "src": source_of(manifest, systems),
                    }
        shutil.rmtree(work, ignore_errors=True)

    output.write_text(json.dumps({"version": LOCK_VERSION, "packages": packages}, indent=2, sort_keys=True) + "\n")
    print(f"wrote {output}: {len(packages)} packages")


if __name__ == "__main__":
    main()
