#!/usr/bin/env python3
"""Verify the standalone universal build without launching it."""
import argparse
from release_signing import verify_signature
import hashlib
import plistlib
import runpy
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
verify = runpy.run_path(str(ROOT / "scripts/verify-store.py"))
privacy = runpy.run_path(str(ROOT / "scripts/check-privacy.py"))


def require(condition, subject):
    if not condition:
        raise SystemExit("检查失败 " + str(subject))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--local", action="store_true", help="Independent local build without the official signing identity")
    parser.add_argument("app", type=Path)
    args = parser.parse_args()
    app = args.app.resolve(strict=True)
    verify_signature(app, args.local)
    contents = app / "Contents"
    resources = contents / "Resources"
    binary = contents / "MacOS/Qiqiao"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    expected = plistlib.loads((ROOT / "Store/Info.plist").read_bytes())
    expected["CFBundleIdentifier"] = "io.github.is-test88.Qiqiao"
    for key, value in expected.items():
        require(info.get(key) == value, key)
    verify["verify_shelf_services"](info)
    verify["verify_title"](resources)
    verify["verify_intents"](resources)
    verify["verify_icon"](resources / "Clay.icns")
    for name in ("Privacy.txt", "Clay.png", "LICENSE"):
        source = ROOT / "LICENSE" if name == "LICENSE" else ROOT / "Store" / name
        require(source.read_bytes() == (resources / name).read_bytes(), name)
    manifest = plistlib.loads((resources / "PrivacyInfo.xcprivacy").read_bytes())
    require(manifest == plistlib.loads((ROOT / "Store/PrivacyInfo.xcprivacy").read_bytes()), "PrivacyInfo")
    declared = privacy["manifest"](manifest)
    privacy["check_sources"](declared, verbose=False)
    arches = subprocess.check_output(["lipo", "-archs", binary], text=True).split()
    require(sorted(arches) == ["arm64", "x86_64"], arches)
    for arch in arches:
        symbols = subprocess.check_output(["xcrun", "nm", "-arch", arch, "-uj", binary], text=True)
        selectors = subprocess.check_output(["xcrun", "otool", "-arch", arch, "-v", "-s",
                                            "__TEXT", "__objc_methname", binary], text=True)
        privacy["compare"](declared, privacy["binary_signals"](symbols, selectors), arch)
        entitlements = subprocess.check_output(["codesign", "-d", "--arch", arch, "--entitlements", "-", "--xml", app])
        require(not entitlements or not plistlib.loads(entitlements), arch + " entitlements")
    data = binary.read_bytes()
    verify["verify_production_binary"](data)
    require(b"/Users/" not in data, "local build path")
    print(info["CFBundleIdentifier"], info["CFBundleShortVersionString"], info["CFBundleVersion"], arches)
    print("Executable SHA-256", hashlib.sha256(data).hexdigest())


if __name__ == "__main__":
    main()
