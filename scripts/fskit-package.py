#!/usr/bin/env python3
# SPDX-License-Identifier: CDDL-1.0
"""Assemble and verify the macOS FSKit application from fskit-lab outputs."""

import argparse
import ctypes
import datetime
import hashlib
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parent.parent
APP_NAME = "ZFSFSKit"
DEFAULT_BUNDLE_ID = "org.openzfsonosx.filesystems.zfs"
APP_ID = "com.apple.application-identifier"
TEAM_ID = "com.apple.developer.team-identifier"
APP_GROUPS = "com.apple.security.application-groups"
SANDBOX = "com.apple.security.app-sandbox"
FSKIT_MODULE = "com.apple.developer.fskit.fsmodule"
FSKIT_MOUNT = "com.apple.developer.fskit.mount"
BUNDLE_ID_PATTERN = r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+"
ROLES = ("host", "extension", "service")
EXECUTABLES = {
    "host": "ZFSFSKitActivator",
    "extension": APP_NAME,
    "service": "zfs-fskit-pool",
}
BROKER_PATH = Path("Contents/MacOS/zfs-fskit-disks")


class PackageError(Exception):
    pass


def command(*args, input_data=None):
    result = subprocess.run(args, input=input_data, capture_output=True)
    if result.returncode:
        detail = result.stderr.decode(errors="replace").strip()
        raise PackageError(f"{Path(args[0]).name} failed: {detail}")
    return result.stdout


def bundle_ids(base):
    return {"host": base, "extension": f"{base}.fsext", "service": f"{base}.pool"}


def valid_app_group(group, team_id):
    prefix, _, name = group.partition(".")
    if prefix == "group":
        return re.fullmatch(BUNDLE_ID_PATTERN, group) is not None
    return prefix == team_id and re.fullmatch(BUNDLE_ID_PATTERN, name) is not None


def profile_contents(data, role):
    try:
        profile = plistlib.loads(command("/usr/bin/security", "cms", "-D",
                                         input_data=data))
    except (PackageError, ValueError, plistlib.InvalidFileException):
        raise PackageError(f"{role} profile is not a readable CMS profile") from None
    if not isinstance(profile, dict):
        raise PackageError(f"{role} profile payload is not a dictionary")
    return profile


def validate_profile(profile, role, bundle_id, options):
    entitlements = profile.get("Entitlements")
    if not isinstance(entitlements, dict):
        raise PackageError(f"{role} profile has no entitlement allowlist")
    if (profile.get("TeamIdentifier") != [options.team_id]
            or entitlements.get(TEAM_ID) != options.team_id):
        raise PackageError(f"{role} profile Team ID does not match")
    if entitlements.get(APP_ID) != f"{options.team_id}.{bundle_id}":
        raise PackageError(f"{role} profile does not match the explicit bundle ID")
    platforms = profile.get("Platform")
    if not isinstance(platforms, list) or "OSX" not in platforms:
        raise PackageError(f"{role} profile is not for macOS")
    expiration = profile.get("ExpirationDate")
    if (not isinstance(expiration, datetime.datetime)
            or expiration.replace(tzinfo=datetime.timezone.utc)
            <= datetime.datetime.now(datetime.timezone.utc)):
        raise PackageError(f"{role} profile has expired or has no expiration date")
    groups = entitlements.get(APP_GROUPS)
    requested = (options.app_group,)
    if options.app_group.startswith(f"{options.team_id}."):
        requested += (f"{options.team_id}.*",)
    if (not valid_app_group(options.app_group, options.team_id)
            or not isinstance(groups, list)
            or not any(identifier in groups for identifier in requested)):
        raise PackageError(f"{role} profile does not authorize the requested App Group")
    capability = {"host": FSKIT_MOUNT, "extension": FSKIT_MODULE}.get(role)
    if capability and entitlements.get(capability) is not True:
        raise PackageError(f"{role} profile does not authorize {capability}")
    certificates = profile.get("DeveloperCertificates")
    if not isinstance(certificates, list) or options.identity not in {
        hashlib.sha1(cert).hexdigest().upper()
        for cert in certificates if isinstance(cert, bytes)
    }:
        raise PackageError(f"{role} profile does not authorize the selected certificate")
    if profile.get("ProvisionsAllDevices") is True:
        return "developer-id"
    devices = profile.get("ProvisionedDevices")
    if isinstance(devices, list) and devices:
        return "development"
    raise PackageError(f"{role} profile must be Developer ID or Mac Development")


def load_profiles(options, ids):
    profiles = {}
    channels = set()
    for role in ROLES:
        path = getattr(options, f"{role}_profile")
        try:
            data = path.read_bytes()
        except OSError:
            raise PackageError(f"unable to read {role} profile") from None
        channel = validate_profile(profile_contents(data, role), role, ids[role], options)
        channels.add(channel)
        profiles[role] = data
    if len(channels) != 1:
        raise PackageError("the profiles must use the same signing channel")
    return profiles, channels.pop()


def entitlements(role, bundle_id, options):
    result = {SANDBOX: True} if role == "extension" else {}
    if options.mode == "signed":
        result.update({
            APP_GROUPS: [options.app_group],
            APP_ID: f"{options.team_id}.{bundle_id}",
            TEAM_ID: options.team_id,
        })
        if role == "host":
            result[FSKIT_MOUNT] = True
        if role == "extension":
            result[FSKIT_MODULE] = True
    return result


def read_plist(path):
    with path.open("rb") as stream:
        return plistlib.load(stream)


def write_plist(path, contents):
    with path.open("wb") as stream:
        plistlib.dump(contents, stream)


def bundle_locations(host):
    return {
        "host": host,
        "extension": host / f"Contents/Extensions/{APP_NAME}.appex",
        "service": host / "Contents/Helpers/zfs-fskit-pool.app",
    }


def mach_archs(path):
    archs = set(command("/usr/bin/lipo", "-archs", path).decode().split())
    if not archs:
        raise PackageError(f"{path.name} has no Mach-O architectures")
    return archs


def has_compiled_group(path, group):
    literal = re.compile(r"^[0-9a-fA-F]+\s+" + re.escape(group) + r"$", re.M)
    for arch in sorted(mach_archs(path)):
        strings = command("/usr/bin/otool", "-arch", arch, "-v", "-s",
                          "__TEXT", "__cstring", path).decode(errors="replace")
        if not literal.search(strings):
            return False
    return True


def macho_metadata(path, arch, system_only=False):
    output = command("/usr/bin/otool", "-arch", arch, "-l", path).decode()
    fields = re.findall(r"^\s*cmd (LC_\w+)\n\s*cmdsize \d+\n\s*"
                        r"(?:name|path) (.+?) \(offset \d+\)", output, re.M)
    loads = {"LC_LOAD_DYLIB", "LC_LOAD_WEAK_DYLIB", "LC_REEXPORT_DYLIB",
             "LC_LOAD_UPWARD_DYLIB", "LC_LAZY_LOAD_DYLIB"}
    dependencies = tuple(value for key, value in fields if key in loads)
    rpaths = tuple(value for key, value in fields if key == "LC_RPATH")
    if system_only:
        dynamic_linker = tuple(value for key, value in fields if key == "LC_LOAD_DYLINKER")
        # The broker can run before the privilege drop. Keep its dynamic
        # linker and every load command independent of the app's dylibs.
        if (dynamic_linker != ("/usr/lib/dyld",) or rpaths
                or re.search(r"^\s*cmd LC_DYLD_ENVIRONMENT$", output, re.M)
                or any(not system_library(load) for load in dependencies)):
            raise PackageError(f"{path.name} must use only macOS system libraries and no rpaths")
    minimums = re.findall(r"^\s*minos (\d+(?:\.\d+)+)$", output, re.M)
    if not minimums:
        minimums = re.findall(r"^\s*cmd LC_VERSION_MIN_MACOSX\n"
                              r"\s*cmdsize \d+\n\s*version (\d+(?:\.\d+)+)$",
                              output, re.M)
    if len(minimums) != 1:
        raise PackageError(f"unable to determine minimum macOS for {path.name}")
    return (
        dependencies,
        rpaths,
        tuple(value for key, value in fields if key == "LC_ID_DYLIB"),
        tuple(map(int, minimums[0].split("."))),
    )


def system_library(name):
    return name.startswith(("/System/Library/", "/usr/lib/")) and ".." not in Path(name).parts


def resolve_library(name, source, rpaths, brew_root, is_library):
    loader = str(source.parent)
    if not is_library:
        # A main executable has the same loader and executable directory.
        name_path = name.replace("@executable_path/", loader + "/")
        rpaths = tuple(rpath.replace("@executable_path", loader) for rpath in rpaths)
    else:
        # An image can be loaded by multiple executables. Resolve only
        # dependencies whose input path is independent of the executable.
        name_path = name
    if name.startswith("@rpath/"):
        paths = [Path(rpath.replace("@loader_path", loader)) / name[len("@rpath/"):]
                 for rpath in rpaths]
    else:
        paths = [Path(name_path.replace("@loader_path/", loader + "/"))]
    matches = {path.resolve() for path in paths if path.is_absolute() and path.is_file()}
    if len(matches) != 1:
        raise PackageError(f"{source.name} has an unresolved or ambiguous dependency: {name}")
    dylib = matches.pop()
    if (brew_root is None or brew_root not in dylib.parents
            or not re.fullmatch(r"[A-Za-z0-9_.+-]+\.dylib", dylib.name)):
        raise PackageError(f"{source.name} dependency is outside the Homebrew prefix: {name}")
    return dylib


def copy_mach_code(executables, frameworks, brew_root):
    """Resolve the dependency graph before signing any executable or dylib."""
    libraries = {}
    sources = list(executables)
    expected_archs = mach_archs(executables[0][0])

    minimum = (0,)
    for source, target in sources:
        archs = mach_archs(source)
        library = target.parent == frameworks
        broker = target.name == BROKER_PATH.name
        if (library and not expected_archs.issubset(archs)) or (
            not library and expected_archs != archs
        ):
            raise PackageError(f"{source.name} does not match the app's required architectures")
        # install_name_tool edits all slices. Refuse divergent load commands.
        metadata = [macho_metadata(source, arch, system_only=broker) for arch in sorted(archs)]
        if len({item[:3] for item in metadata}) != 1:
            raise PackageError(f"{source.name} has inconsistent Mach-O slices")
        minimum = max(minimum, *(item[3] for item in metadata))
        loads, rpaths, install_ids, _ = metadata[0]
        if len(install_ids) != int(library):
            raise PackageError(f"{source.name} has an unexpected Mach-O install ID")

        target.parent.mkdir(parents=True, exist_ok=True)
        # Copy bytes only. Avoid carrying build Finder info, extended
        # attributes, symlinks or an existing bundle resource signature.
        shutil.copyfile(source, target)
        target.chmod(0o755)
        changes = []
        relocated = {}
        for load in loads:
            if system_library(load) or load in relocated:
                continue
            dependency = resolve_library(load, source, rpaths, brew_root, library)
            if dependency.name in libraries:
                if libraries[dependency.name] != dependency:
                    raise PackageError(f"dylib file name collision: {dependency.name}")
            else:
                libraries[dependency.name] = dependency
                sources.append((dependency, frameworks / dependency.name))
            new_load = f"@rpath/{dependency.name}"
            relocated[load] = new_load
            if load != new_load:
                changes.extend(("-change", load, new_load))
        if library:
            changes.extend(("-id", f"@rpath/{target.name}"))
        for rpath in rpaths:
            changes.extend(("-delete_rpath", rpath))
        expected_rpaths = ()
        if relocated:
            relative = os.path.relpath(frameworks, target.parent)
            runpath = "@loader_path" if relative == "." else f"@loader_path/{relative}"
            expected_rpaths = (runpath,)
            changes.extend(("-add_rpath", runpath))
        if changes:
            try:
                command("/usr/bin/install_name_tool", *changes, target)
            except PackageError as error:
                raise PackageError(f"{target.name}: {error}. If load commands exceed their "
                                   "allocated space, relink with -Wl,-headerpad_max_install_names")
        # Re-read each slice to catch ignored or partial load command rewrites.
        for arch in archs:
            new_loads, new_rpaths, new_ids, _ = macho_metadata(target, arch, system_only=broker)
            if (new_loads != tuple(relocated.get(load, load) for load in loads)
                    or new_rpaths != expected_rpaths
                    or new_ids != ((f"@rpath/{target.name}",) if library else ())):
                raise PackageError(f"{target.name} contains an unrelocated Mach-O load command")
    return sorted(frameworks / name for name in libraries), minimum


def find_brew_root(path):
    if path:
        return path.resolve(strict=True)
    brew = shutil.which("brew")
    if brew:
        return Path(command(brew, "--prefix").decode().strip()).resolve(strict=True)
    return None


def build_bundle(stage, options, profiles, ids):
    bundles = bundle_locations(stage)
    build = options.build_dir.resolve()
    extension_source = build / f"{APP_NAME}.appex/Contents"
    try:
        extension_info = read_plist(extension_source / "Info.plist")
    except FileNotFoundError:
        raise PackageError("missing ZFSFSKit.appex/Contents/Info.plist; build fskit-lab first")
    if (extension_info.get("CFBundleExecutable") != APP_NAME
            or extension_info.get("EXAppExtensionAttributes", {})
            .get("EXExtensionPointIdentifier") != "com.apple.fskit.fsmodule"):
        raise PackageError("input .appex is not the ZFSFSKit filesystem extension")

    executables = []
    for role, name in EXECUTABLES.items():
        source = (extension_source / "MacOS" if role == "extension" else build) / name
        if not source.is_file():
            raise PackageError(f"missing executable {name}; build fskit-lab first")
        if options.mode == "signed" and not has_compiled_group(source, options.app_group):
            raise PackageError(f"{name} lacks the requested App Group; rebuild with "
                               "FSKIT_APP_GROUP set to the signing group")
        executables.append((source, bundles[role] / "Contents/MacOS" / name))

    broker = build / BROKER_PATH.name
    if not broker.is_file():
        raise PackageError(f"missing executable {broker.name}; build fskit-lab first")
    executables.append((broker, bundles["service"] / BROKER_PATH))

    frameworks = stage / "Contents/Frameworks"
    dylibs, minimum = copy_mach_code(executables, frameworks,
                                     find_brew_root(options.brew_prefix))
    minimum = max(minimum, tuple(map(int, extension_info["LSMinimumSystemVersion"].split("."))))
    for role, bundle in bundles.items():
        info = extension_info.copy() if role == "extension" else {
            "CFBundleName": "OpenZFS" if role == "host" else "OpenZFS Pool Service",
            "CFBundlePackageType": "APPL",
        }
        info.update({
            "CFBundleIdentifier": ids[role],
            "CFBundleExecutable": EXECUTABLES[role],
            "CFBundleVersion": extension_info["CFBundleVersion"],
            "CFBundleShortVersionString": extension_info["CFBundleShortVersionString"],
            "CFBundleDevelopmentRegion": "en",
            "LSMinimumSystemVersion": ".".join(map(str, minimum)),
        })
        if role == "service":
            info["LSBackgroundOnly"] = True
        if role == "host" and options.mode == "signed":
            info["ZFSFSKitAppGroup"] = options.app_group
        write_plist(bundle / "Contents/Info.plist", info)
        if role in profiles:
            (bundle / "Contents/embedded.provisionprofile").write_bytes(profiles[role])
    return bundles, dylibs


def sign_bundle(bundles, dylibs, channel, ids, options, work):
    sign_options = ["--force", "--sign", options.identity or "-"]
    if options.mode == "signed":
        sign_options.extend(("--options", "runtime"))
    sign_options.append("--timestamp" if channel == "developer-id" else "--timestamp=none")

    for path in dylibs:
        command("/usr/bin/codesign", *sign_options, path)
    broker = bundles["service"] / BROKER_PATH
    broker_id = f"{ids['service']}.disks"
    command("/usr/bin/codesign", *sign_options, "--identifier", broker_id, broker)
    if command("/usr/bin/codesign", "-d", "--entitlements", "-", "--xml", broker):
        raise PackageError(f"{broker.name} signature contains unexpected entitlements")

    for role in ("service", "extension", "host"):
        signing_args = sign_options.copy()
        expected = entitlements(role, ids[role], options)
        if expected:
            entitlement_file = work / f"{role}.plist"
            write_plist(entitlement_file, expected)
            signing_args.extend(("--generate-entitlement-der", "--entitlements", entitlement_file))
        command("/usr/bin/codesign", *signing_args, bundles[role])
        payload = command("/usr/bin/codesign", "-d", "--entitlements", "-", "--xml",
                          bundles[role])
        if (plistlib.loads(payload) if payload else {}) != expected:
            raise PackageError(f"{role} signature does not contain the expected entitlements")

    verify_args = ("--verify", "--strict", "--all-architectures")
    requirement = None
    if options.mode == "signed":
        leaf_oid = {"development": "1.2.840.113635.100.6.1.12",
                    "developer-id": "1.2.840.113635.100.6.1.13"}[channel]
        requirement = (f'anchor apple generic and certificate leaf[subject.OU] = '
                       f'"{options.team_id}" and certificate leaf[field.{leaf_oid}] exists')
    team_args = (f"-R={requirement}",) if requirement else ()
    for path in (*dylibs, *bundles.values()):
        command("/usr/bin/codesign", *verify_args, *team_args, path)
    broker_requirement = f'identifier "{broker_id}"'
    if requirement:
        broker_requirement = f"{requirement} and {broker_requirement}"
    command("/usr/bin/codesign", *verify_args, f"-R={broker_requirement}", broker)
    command("/usr/bin/codesign", "--verify", "--deep", "--strict", "--all-architectures",
            bundles["host"])


def parse_args():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--mode", choices=("adhoc", "signed"), required=True)
    parser.add_argument("--build-dir", type=Path, default=ROOT)
    parser.add_argument("--output-dir", type=Path)
    parser.add_argument("--brew-prefix", type=Path, help="override the local Homebrew prefix")
    parser.add_argument("--bundle-id", default=DEFAULT_BUNDLE_ID,
                        help="host bundle ID; extension and helper use .fsext and .pool")
    parser.add_argument("--app-group", help="concrete group.<name> or TEAMID.<reverse-DNS name>")
    parser.add_argument("--team-id", help="10-character Apple Developer Team ID")
    parser.add_argument("--identity", help="SHA-1 certificate fingerprint of the signing identity")
    for role in ROLES:
        parser.add_argument(f"--{role}-profile", type=Path)
    parser.add_argument("--check-profiles", action="store_true",
                        help="check the supplied profiles without building or signing")
    options = parser.parse_args()
    if not re.fullmatch(BUNDLE_ID_PATTERN, options.bundle_id):
        parser.error("--bundle-id must use an explicit reverse-DNS bundle identifier")
    if options.check_profiles and options.output_dir is not None:
        parser.error("--check-profiles does not use --output-dir")
    if not options.check_profiles and options.output_dir is None:
        parser.error("--output-dir is required")
    signing_fields = ("identity", "team_id", "app_group", *(f"{role}_profile" for role in ROLES))
    if options.mode == "adhoc":
        if options.check_profiles or any(getattr(options, field) is not None
                                         for field in signing_fields):
            parser.error("signing identities, profiles and App Groups require --mode signed")
    else:
        missing = [field for field in signing_fields if not getattr(options, field)]
        if missing:
            parser.error("--mode signed requires " + ", ".join(
                f"--{field.replace('_', '-')}" for field in missing))
        if not re.fullmatch(r"[A-Z0-9]{10}", options.team_id):
            parser.error("--team-id must contain 10 uppercase letters or digits")
        if not re.fullmatch(r"[a-fA-F0-9]{40}", options.identity):
            parser.error("--identity must be a 40-digit certificate fingerprint")
        options.identity = options.identity.upper()
        if not valid_app_group(options.app_group, options.team_id):
            parser.error("--app-group must be a concrete group.<name> identifier or use "
                         "the exact --team-id prefix followed by a reverse-DNS name")
    return options


def main():
    options = parse_args()
    if sys.platform != "darwin" or os.getuid() == 0:
        raise PackageError("run on macOS as an ordinary user")
    ids = bundle_ids(options.bundle_id)
    profiles, channel = load_profiles(options, ids) if options.mode == "signed" else ({}, None)
    if options.check_profiles:
        print("Profile preflight passed for host, extension and service.")
        return

    output_dir = options.output_dir.resolve()
    output_dir.mkdir(parents=True, exist_ok=True)
    destination = output_dir / f"{APP_NAME}.app"
    if destination.exists() or destination.is_symlink():
        raise PackageError(f"output bundle already exists: {destination}")
    with tempfile.TemporaryDirectory(prefix=".fskit-package-", dir=output_dir) as temp:
        work = Path(temp)
        staged = work / destination.name
        bundles, dylibs = build_bundle(staged, options, profiles, ids)
        sign_bundle(bundles, dylibs, channel, ids, options, work)
        publish(staged, destination)
    print(destination)


def publish(staged, destination):
    # macOS atomic, non-destructive rename within the output directory.
    libc = ctypes.CDLL(None, use_errno=True)
    rename = libc.renamex_np
    rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    rename.restype = ctypes.c_int
    RENAME_EXCL = 0x00000004
    if rename(os.fsencode(staged), os.fsencode(destination), RENAME_EXCL):
        raise PackageError(f"could not publish app: {os.strerror(ctypes.get_errno())}")


if __name__ == "__main__":
    try:
        main()
    except (PackageError, OSError, ValueError, KeyError, plistlib.InvalidFileException) as error:
        sys.exit(f"fskit-package: {error}")
