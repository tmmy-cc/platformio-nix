"""platformio-nix lock | update: writes the lock file of lock mode (platformio-nix.lock), laid out like a flake.lock:
where each PlatformIO package and library of a project comes from, per system.

It installs the packages of the named environments online once into a temporary directory with `pio pkg install`
and reads PlatformIO's record of each (.piopm). `lock`, as `nix flake lock`, keeps the nodes of a lock file that is
already there for packages whose version did not change and pins only what is new; `update`, as `nix flake update`,
pins everything again, or the packages it names. Registry packages get the URL and SHA-256 of every system from the registry,
git libraries their commit and the hash of fetchgit, other URLs the hash of their archive.

The file has a root node whose inputs map each install path (platforms/…, packages/…, libdeps/<environment>/…) to a
node, or to one node per system for packages that are programs. A node has `original` (what was asked for),
`locked` (what is pinned) and `manifest` (PlatformIO's record, which the build puts back).
"""

import argparse
import base64
import hashlib
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import urllib.parse
import urllib.request

REGISTRY = "https://api.registry.platformio.org/v3/packages"
USER_AGENT = "PlatformIO/6.1"
LOCK_VERSION = 2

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


def original_of(manifest):
    spec = manifest["spec"]
    uri = spec.get("uri")
    if uri is None:
        return {
            "type": "platformio",
            "owner": spec["owner"],
            "kind": manifest["type"],
            "name": spec["name"],
            "version": spec.get("requirements") or manifest["version"],
        }
    if uri.startswith("git+"):
        url, _, ref = uri.removeprefix("git+").partition("#")
        return {"type": "git", "url": url} | ({"ref": ref} if ref else {})
    return {"type": "url", "url": uri}


def registry_locked(manifest, systems):
    """{system: locked}, or {"*": locked} when one archive serves every system."""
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
        archives[nix_system] = {"type": "file", "url": file["download_url"], "hash": sri(file["checksum"]["sha256"])}
    first = next(iter(archives.values()), None)
    if first is not None and len(archives) == len(systems) and all(a == first for a in archives.values()):
        return {"*": first}
    return archives


def git_locked(uri, version):
    url, _, _ = uri.removeprefix("git+").partition("#")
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
    return {"*": {"type": "git", "url": url, "rev": rev, "hash": prefetch["hash"], "submodules": True}}


def locked_of(manifest, systems):
    uri = manifest["spec"].get("uri")
    if uri is None:
        return registry_locked(manifest, systems)
    if uri.startswith("git+"):
        return git_locked(uri, manifest["version"])
    if uri.startswith(("http://", "https://")):
        return {"*": {"type": "file", "url": uri, "hash": sri(hashlib.sha256(fetch(uri)).hexdigest())}}
    raise SystemExit(f"{manifest['name']}: {uri} is neither a registry package nor a URL; lock mode cannot fetch it")


def installed(work):
    """(install path, manifest) of every package and library that has PlatformIO's record."""
    for kind in ("platforms", "packages"):
        directory = work / "core" / kind
        for package in sorted(directory.iterdir()) if directory.is_dir() else []:
            if (package / ".piopm").is_file():
                yield f"{kind}/{package.name}", json.loads((package / ".piopm").read_text())
    libdeps = work / "libdeps"
    for environment in sorted(libdeps.iterdir()) if libdeps.is_dir() else []:
        for library in sorted(environment.iterdir()):
            if (library / ".piopm").is_file():
                yield f"libdeps/{environment.name}/{library.name}", json.loads((library / ".piopm").read_text())


def previous_nodes(lock, path):
    """The nodes the lock file already has for an install path: {system or "*": node}."""
    target = lock.get("nodes", {}).get("root", {}).get("inputs", {}).get(path)
    if target is None:
        return None
    names = {"*": target} if isinstance(target, str) else target
    return {system: lock["nodes"][name] for system, name in names.items()}


class Nodes:
    """The nodes of the new lock file; equal nodes are shared, as in a flake.lock."""

    def __init__(self):
        self.nodes = {}

    def add(self, name, node):
        candidate, number = name, 1
        while candidate == "root" or (candidate in self.nodes and self.nodes[candidate] != node):
            number += 1
            candidate = f"{name}_{number}"
        self.nodes[candidate] = node
        return candidate


def main():
    parser = argparse.ArgumentParser(
        prog="platformio-nix", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    commands = parser.add_subparsers(dest="command", required=True)
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--project-dir", default=".", help="the PlatformIO project (default: .)")
    common.add_argument("--environment", "-e", action="append", required=True, help="an environment to lock")
    common.add_argument("--output", "-o", help="the lock file (default: <project>/platformio-nix.lock)")
    common.add_argument("--system", action="append", choices=sorted(SYSTEMS), help="a system to lock (default: all)")
    commands.add_parser("lock", parents=[common], help="pin what the lock file lacks, keep the rest")
    update_parser = commands.add_parser("update", parents=[common], help="pin everything again, or the named packages")
    update_parser.add_argument("names", nargs="*", metavar="NAME", help="a package to pin again (default: all)")
    options = parser.parse_args()
    update = set() if options.command == "lock" else set(options.names) or {"*"}

    project = pathlib.Path(options.project_dir).resolve()
    output = pathlib.Path(options.output) if options.output else project / "platformio-nix.lock"
    systems = options.system or sorted(SYSTEMS)
    previous = json.loads(output.read_text()) if output.is_file() else {}
    if previous and previous.get("version") != LOCK_VERSION:
        print(f"note: {output} has version {previous.get('version')}; pinning everything again", file=sys.stderr)
        previous = {}

    with tempfile.TemporaryDirectory(prefix="platformio-nix-") as work:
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

        nodes, inputs, kept, pinned = Nodes(), {}, 0, 0
        for path, manifest in installed(work):
            old = previous_nodes(previous, path)
            again = "*" in update or manifest["name"] in update
            if old is not None and not again and all(node["manifest"] == manifest for node in old.values()):
                by_system = {system: node for system, node in old.items()}
                kept += 1
            else:
                original = original_of(manifest)
                by_system = {
                    system: {"original": original, "locked": locked, "manifest": manifest}
                    for system, locked in locked_of(manifest, systems).items()
                }
                pinned += 1
            if set(by_system) == {"*"}:
                inputs[path] = nodes.add(manifest["name"], by_system["*"])
            else:
                inputs[path] = {
                    system: nodes.add(f"{manifest['name']}-{system}", node) for system, node in by_system.items()
                }

    lock = {"nodes": {"root": {"inputs": inputs}} | nodes.nodes, "root": "root", "version": LOCK_VERSION}
    output.write_text(json.dumps(lock, indent=2, sort_keys=True) + "\n")
    print(f"wrote {output}: {len(inputs)} packages, {kept} kept, {pinned} pinned")


if __name__ == "__main__":
    main()
