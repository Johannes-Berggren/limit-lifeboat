#!/usr/bin/env python3
"""Package and verify the isolated synthetic test on Macs with a development profile."""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile

BUNDLE = "com.limitlifeboat.test.protected"
APP = "LifeboatKeychainTest.app"
TOOL = "DeviceTest"
HERE = Path(__file__).resolve().parent


def output(*args):
    return subprocess.check_output(args, stderr=subprocess.PIPE)


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def matches(pattern, group):
    return pattern == group or (pattern.endswith(".*") and group.startswith(pattern[:-1]))


def profile_info(path):
    profile = plistlib.loads(output("/usr/bin/security", "cms", "-D", "-i", path))
    require("OSX" in profile.get("Platform", []), "Expected a Mac development profile.")
    require(profile["ExpirationDate"] > datetime.datetime.utcnow(), "The profile has expired.")
    team = profile["TeamIdentifier"][0]
    require(re.fullmatch(r"[A-Z0-9]{10}", team), "Invalid team identifier.")
    group = team + "." + BUNDLE
    rights = profile["Entitlements"]
    require(matches(rights.get("com.apple.application-identifier", ""), group),
            "The profile does not cover the test app.")
    require(any(matches(item, group) for item in rights.get("keychain-access-groups", [])),
            "The profile does not allow the test Keychain group.")
    devices = profile.get("ProvisionedDevices", [])
    require(devices, "A development profile listing the test Macs is required.")
    hardware = json.loads(output("/usr/sbin/system_profiler", "SPHardwareDataType", "-json"))
    identifier = hardware["SPHardwareDataType"][0].get("provisioning_UDID")
    require(identifier and identifier in devices, "This Mac is not included in the profile.")
    print("PASS profile covers this Mac and the isolated test group.", flush=True)
    return profile, team, group


def identity(profile):
    # security find-identity identifies local certificates by their SHA-1 fingerprints.
    available = output("/usr/bin/security", "find-identity", "-v", "-p", "codesigning").decode()
    for certificate in profile["DeveloperCertificates"]:
        fingerprint = hashlib.sha1(certificate).hexdigest().upper()
        if fingerprint + ' "Apple Development:' in available:
            return fingerprint
    raise SystemExit("No matching Apple Development identity on this signing Mac.")


def verify(app):
    contents = app / "Contents"
    profile, team, group = profile_info(contents / "embedded.provisionprofile")
    requirement = (f'anchor apple generic and identifier "{BUNDLE}" and '
                   f'certificate leaf[subject.OU] = "{team}" and '
                   'certificate leaf[subject.CN] = "Apple Development:"* and '
                   'certificate 1[field.1.2.840.113635.100.6.2.1]')
    output("/usr/bin/codesign", "--verify", "--deep", "--strict", "-R=" + requirement, app)
    entitlements = plistlib.loads(output("/usr/bin/codesign", "-d", "--entitlements", "-", "--xml", app))
    require(entitlements == expected_rights(team, group), "Unexpected app entitlements.")
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    require(info["CFBundleIdentifier"] == BUNDLE and info["CFBundleExecutable"] == TOOL,
            "Unexpected test bundle.")
    with tempfile.TemporaryDirectory() as tmp:
        leaf = Path(tmp) / "cert"
        output("/usr/bin/codesign", "-d", f"--extract-certificates={leaf}", app)
        require(Path(str(leaf) + "0").read_bytes() in profile["DeveloperCertificates"],
                "Signing certificate is absent from the profile.")
    print("PASS signed test app and isolated Keychain entitlement.", flush=True)


def expected_rights(team, group):
    return {
        "com.apple.application-identifier": group,
        "com.apple.developer.team-identifier": team,
        "keychain-access-groups": [group],
    }


def build(profile_path, destination):
    profile, team, group = profile_info(profile_path)
    signer = identity(profile)
    require(not destination.exists(), "Use a new output path for the test app.")
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination.parent) as tmp:
        app = Path(tmp) / APP
        contents = app / "Contents"
        binary = contents / "MacOS" / TOOL
        binary.parent.mkdir(parents=True)
        (contents / "embedded.provisionprofile").write_bytes(profile_path.read_bytes())
        (contents / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": BUNDLE, "CFBundleExecutable": TOOL,
            "CFBundlePackageType": "APPL", "CFBundleVersion": "1", "LSUIElement": True,
        }))
        rights = Path(tmp) / "test.entitlements"
        rights.write_bytes(plistlib.dumps(expected_rights(team, group)))
        sources = HERE.parents[2] / "Sources" / "LimitLifeboatSharing"
        subprocess.run(["/usr/bin/swiftc", "-package-name", "LimitLifeboat", "-parse-as-library",
                        "-O", "-DPROTECTED_DEVICE_TEST", "-target", "arm64-apple-macos14.0",
                        *sorted(sources.glob("*.swift")), HERE / "DeviceTest.swift", "-o", binary], check=True)
        subprocess.run(["/usr/bin/codesign", "--force", "--sign", signer,
                        "--entitlements", rights, app], check=True)
        verify(app)
        app.rename(destination)
    print("Built", destination)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_subparsers(dest="action", required=True)
    package = actions.add_parser("build")
    package.add_argument("profile", type=Path)
    package.add_argument("app", type=Path)
    for name in ("check", "test"):
        actions.add_parser(name).add_argument("app", type=Path)
    args = parser.parse_args()
    os.umask(0o077)
    if args.action == "build":
        build(args.profile, args.app)
        return
    verify(args.app)
    if args.action == "test":
        status = subprocess.run([args.app / "Contents" / "MacOS" / TOOL, "--self-test"])
        raise SystemExit(status.returncode)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        raise SystemExit(f"Test preparation failed in {Path(error.cmd[0]).name} (exit {error.returncode}).")
    except (KeyError, IndexError, OSError, ValueError, plistlib.InvalidFileException):
        raise SystemExit("Could not validate the test build or provisioning profile.")
