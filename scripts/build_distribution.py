#!/usr/bin/env python3
"""Build an immutable PhotoCTL app with its matching Python runtime and CLI."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import platform
import plistlib
import posixpath
import shutil
import subprocess
import tarfile
import tempfile


ROOT = Path(__file__).resolve().parents[1]
APP_NAME = "PhotoCTL Capability Host.app"
INSTALLER_NAME = "Install PhotoCTL.app"
BUNDLE_ID = "net.macstories.photoctl.capability-host"
MACH_MAGIC = {b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe", b"\xfe\xed\xfa\xcf", b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca"}


def run(*args, **kwargs):
    return subprocess.run([str(arg) for arg in args], check=True, **kwargs)


def sha(path: Path) -> str:
    with path.open("rb") as handle:
        digest = hashlib.sha256()
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
        return digest.hexdigest()


def extract_runtime(archive: Path, destination: Path) -> Path:
    """Validate the complete archive before extracting; links stay within python/."""
    with tarfile.open(archive) as source:
        members = source.getmembers()
        links = {m.name.rstrip("/") for m in members if m.issym()}
        names = set()
        for member in members:
            name = member.name.rstrip("/")
            if (name in names or not (name == "python" or name.startswith("python/"))
                    or posixpath.normpath(name) != name or member.islnk()
                    or not (member.isdir() or member.isfile() or member.issym())
                    or any(name.startswith(link + "/") for link in links)):
                raise ValueError(f"Unsafe runtime archive member: {name}")
            names.add(name)
            if member.issym():
                target = posixpath.normpath(posixpath.join(posixpath.dirname(name), member.linkname))
                if member.linkname.startswith("/") or not target.startswith("python/"):
                    raise ValueError(f"Runtime symlink escapes its directory: {name}")
        for member in members:
            path = destination / member.name
            if member.isdir():
                path.mkdir(parents=True, exist_ok=True)
            elif member.issym():
                path.parent.mkdir(parents=True, exist_ok=True)
                path.symlink_to(member.linkname)
            else:
                path.parent.mkdir(parents=True, exist_ok=True)
                with source.extractfile(member) as incoming, path.open("xb") as outgoing:
                    shutil.copyfileobj(incoming, outgoing)
                path.chmod(0o755 if member.mode & 0o111 else 0o644)
    return destination / "python"


def runtime_archive(architecture: str, cache: Path) -> tuple[Path, dict]:
    config = json.loads((ROOT / "scripts/python-runtime.json").read_text())
    pin = config["architectures"][architecture]
    cache.mkdir(parents=True, exist_ok=True)
    archive = cache / (pin["sha256"] + ".tar.gz")
    if not archive.exists():
        with tempfile.NamedTemporaryFile(dir=cache, suffix=".download", delete=False) as handle:
            temporary = Path(handle.name)
        try:
            run("/usr/bin/curl", "--fail", "--location", "--silent", "--show-error", "--proto", "=https", "--tlsv1.2", pin["url"], "-o", temporary)
            if sha(temporary) != pin["sha256"]:
                raise ValueError("Downloaded Python runtime checksum does not match the pinned release")
            temporary.replace(archive)
        finally:
            temporary.unlink(missing_ok=True)
    if sha(archive) != pin["sha256"]:
        raise ValueError("Cached Python runtime checksum mismatch")
    return archive, config


#: Parts of the runtime archive the client can never load. It runs with
#: `-I -S` on the standard library alone, so pip, the Tk toolkit, IDLE, the C
#: headers, and the shared libpython (the interpreter is linked statically)
#: are dead weight in every download: about 38 MB of a 65 MB runtime.
UNUSED_RUNTIME_PARTS = (
    "include",
    "share",
    "lib/libpython3.13.dylib",
    "lib/libtcl9.0.dylib",
    "lib/libtcl9tk9.0.dylib",
    "lib/itcl4.3.8",
    "lib/pkgconfig",
    "lib/tcl9",
    "lib/tcl9.0",
    "lib/thread3.0.6",
    "lib/tk9.0",
    "lib/python3.13/ensurepip",
    "lib/python3.13/idlelib",
    "lib/python3.13/lib-dynload/_tkinter.cpython-313-darwin.so",
    "lib/python3.13/site-packages",
    "lib/python3.13/tkinter",
    "lib/python3.13/turtle.py",
    "lib/python3.13/turtledemo",
)


def prepare_runtime(runtime: Path, client: Path) -> None:
    """Trim the runtime, compile it, and prove the client still loads.

    The installed command starts Python with `-B`, so it never writes
    bytecode, and the archive's own caches are tied to the machine that
    built them. Without caches every `photoctl` call compiled the standard
    library from source first: about 150 ms on an M5, against 45 ms with
    them. Hash-checked caches stay valid whatever happens to file dates on
    the way to the user's Mac, and are sealed by the app's signature.
    """
    for cached in runtime.rglob("__pycache__"):
        shutil.rmtree(cached)
    for path in (runtime / "bin").iterdir():
        if path.name not in {"python", "python3", "python3.13"}:
            path.unlink()
    for part in UNUSED_RUNTIME_PARTS:
        path = runtime / part
        if path.is_dir() and not path.is_symlink():
            shutil.rmtree(path)
        else:
            path.unlink(missing_ok=True)
    python = runtime / "bin/python3.13"
    # `-s` keeps the build folder's path out of the caches.
    run(python, "-B", "-I", "-S", "-m", "compileall", "-q", "--invalidation-mode", "checked-hash",
        "-s", runtime / "lib", runtime / "lib/python3.13", stdout=subprocess.DEVNULL)
    # A missing module would otherwise surface on a user's Mac, as a traceback.
    modules = sorted(
        ".".join(path.relative_to(client.parent).with_suffix("").parts).removesuffix(".__init__")
        for path in client.rglob("*.py") if path.name != "__main__.py"
    )
    run(python, "-B", "-I", "-S", "-c",
        "import importlib, sys; sys.path.insert(0, sys.argv[1]); "
        "[importlib.import_module(name) for name in sys.argv[2:]]; "
        "import ctypes, plistlib, urllib.request, http.server, argparse",
        client.parent, *modules)


def sign(path: Path, signing: dict, *, executable=False, entitlements=None):
    args = ["/usr/bin/codesign", "--force", "--sign", signing["identity"], "--timestamp"]
    if executable:
        args += ["--options", "runtime"]
    if entitlements:
        args += ["--entitlements", str(entitlements)]
    run(*args, path, stdout=subprocess.DEVNULL)


def build(output: Path, identity: str, cache: Path, architecture: str) -> Path:
    """Bundle a matching host and client; sign leaves before their containers."""
    archive, runtime_config = runtime_archive(architecture, cache)
    output = output.absolute()
    output.mkdir(parents=True, exist_ok=False)
    app = output / APP_NAME
    native = app / "Contents/MacOS"
    resources = app / "Contents/Resources"
    native.mkdir(parents=True)
    resources.mkdir()
    with tempfile.TemporaryDirectory(prefix="photoctl-python-") as temporary:
        runtime = extract_runtime(archive, Path(temporary))
        shutil.move(str(runtime), resources / "Python")
    runtime = resources / "Python"
    shutil.copytree(ROOT / "photoctl", resources / "Client/photoctl",
                    ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
    prepare_runtime(runtime, resources / "Client/photoctl")
    shutil.copytree(ROOT / "skills", resources / "skills")
    shutil.copytree(ROOT / "plugins", resources / "plugins")
    shutil.copytree(ROOT / ".claude-plugin", resources / ".claude-plugin")
    shutil.copy2(ROOT / "LICENSE", resources / "LICENSE.txt")
    shutil.copy2(ROOT / "THIRD_PARTY_NOTICES.txt", resources / "THIRD_PARTY_NOTICES.txt")
    shutil.copy2(ROOT / "launchagent/net.macstories.photoctl.capability-host.plist", resources / "launchagent.plist")
    distribution = resources / "Distribution"
    distribution.mkdir()
    for name in ("install.sh", "uninstall.sh"):
        shutil.copy2(ROOT / name, distribution / name)
    info = plistlib.loads((ROOT / "native/Sources/PhotoCTLCapabilityHost/Info.plist").read_bytes())
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    # The host's icon: Icon Composer's document, compiled to Assets.car and PhotoCTL.icns.
    run("xcrun", "actool", ROOT / "assets/PhotoCTL.icon", "--compile", resources,
        "--platform", "macosx", "--minimum-deployment-target", "14.0", "--app-icon", "PhotoCTL",
        "--output-partial-info-plist", output / "icon-partial.plist", capture_output=True)
    version = info["CFBundleShortVersionString"]
    (resources / "distribution.json").write_text(json.dumps({
        "format": 1, "version": version, "architecture": architecture,
        "pythonVersion": runtime_config["version"], "teamID": "4W35M4UN6R",
    }, sort_keys=True) + "\n")
    # `-S` leaves out the debug map, which names every source file by its path here.
    run("swift", "build", "--package-path", ROOT / "native", "-c", "release", "-Xlinker", "-S",
        "--arch", architecture, "--product", "PhotoCTLCapabilityHost")
    result = run("swift", "build", "--package-path", ROOT / "native", "-c", "release",
                 "--arch", architecture, "--show-bin-path", capture_output=True, text=True)
    shutil.copy2(Path(result.stdout.strip()) / "PhotoCTLCapabilityHost", native / "PhotoCTL Capability Host")
    signing = {"identity": identity}
    for path in sorted(runtime.rglob("*")):
        if path.is_file() and not path.is_symlink():
            with path.open("rb") as handle:
                if handle.read(4) in MACH_MAGIC:
                    sign(path, signing, executable=True)
    # The same file signs source and development builds.
    entitlements = ROOT / "native/Sources/PhotoCTLCapabilityHost/Host.entitlements"
    sign(app, signing, executable=True, entitlements=entitlements)
    installer = output / INSTALLER_NAME
    (installer / "Contents/MacOS").mkdir(parents=True)
    # The host's icon, so Finder shows it in the disk image.
    (installer / "Contents/Resources").mkdir()
    for name in ("Assets.car", "PhotoCTL.icns"):
        shutil.copy2(resources / name, installer / "Contents/Resources" / name)
    (installer / "Contents/Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "net.macstories.photoctl.installer", "CFBundleName": "Install PhotoCTL",
        "CFBundleExecutable": "Install PhotoCTL", "CFBundlePackageType": "APPL",
        "CFBundleIconFile": "PhotoCTL", "CFBundleIconName": "PhotoCTL",
        "CFBundleShortVersionString": version, "CFBundleVersion": version,
        "LSMinimumSystemVersion": "14.0", "LSUIElement": True,
    }))
    run("swiftc", "-target", architecture + "-apple-macosx14.0", "-O", "-framework", "AppKit",
        ROOT / "native/Installer.swift", "-o", installer / "Contents/MacOS/Install PhotoCTL")
    sign(installer, signing, executable=True)
    publisher = 'anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "4W35M4UN6R"'
    for bundle, identifier in ((app, BUNDLE_ID), (installer, "net.macstories.photoctl.installer")):
        run("/usr/bin/codesign", "--verify", "--deep", "--strict", "-R",
            f'=identifier "{identifier}" and {publisher}', bundle)
    return app


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--identity", required=True, help="Developer ID Application identity")
    parser.add_argument("--arch", choices=("arm64", "x86_64"), default=platform.machine())
    parser.add_argument("--cache", type=Path, default=ROOT / ".build/downloads")
    args = parser.parse_args()
    print(build(args.output, args.identity, args.cache, args.arch))


if __name__ == "__main__":
    main()
