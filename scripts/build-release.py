#!/usr/bin/env python3
"""Build a local Xcode archive without registering devices, fetching profiles or uploading."""
import argparse
from release_signing import sign, verify_signature
from contextlib import contextmanager
import errno
import os
import plistlib
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

import runpy

ROOT = Path(__file__).resolve().parents[1]


def run(*args, **kwargs):
    subprocess.run(args, check=True, **kwargs)


def generate(work, settings):
    """Generate an isolated Xcode target with only production sources and resources."""
    run("python3", "-B", ROOT / "scripts/test-build-markers.py")
    objects = {}

    def obj(isa, **values):
        key = f"{len(objects) + 1:024X}"
        objects[key] = dict(isa=isa, **values)
        return key

    def config(values):
        release = obj("XCBuildConfiguration", name="Release", buildSettings=values)
        return obj("XCConfigurationList", buildConfigurations=[release],
                   defaultConfigurationIsVisible="0", defaultConfigurationName="Release")

    def reference(path, filetype):
        return obj("PBXFileReference", path=path, lastKnownFileType=filetype, sourceTree="<group>")

    sources = []
    for path in sorted((ROOT / "Sources/Qiqiao").glob("*.swift")):
        if path.name == "VaultProbe.swift":
            continue
        shutil.copyfile(path, work / path.name)
        sources.append(reference(path.name, "sourcecode.swift"))
    for name in ("PrivacyInfo.xcprivacy", "Sandbox.entitlements", "Privacy.txt", "QiqiaoTitle.otf", "QiqiaoTitle-OFL.txt"):
        shutil.copyfile(ROOT / "Store" / name, work / name)
    info = plistlib.loads((ROOT / "Store/Info.plist").read_bytes())
    info.update(CFBundleIdentifier="$(PRODUCT_BUNDLE_IDENTIFIER)",
                LSApplicationCategoryType="public.app-category.utilities")
    (work / "Info.plist").write_bytes(plistlib.dumps(info))
    run("shasum", "-a", "256", "-c", "Store/Clay.sha256", cwd=ROOT)
    shutil.copyfile(ROOT / "Store/Clay.png", work / "Clay.png")
    icons = work / "Clay.iconset"
    icons.mkdir()
    generator = work / "tools/Icon.swift"
    generator.parent.mkdir()
    shutil.copyfile(ROOT / "scripts/Icon.swift", generator)
    run("swift", generator, icons)
    run("iconutil", "-c", "icns", icons, "-o", work / "Clay.icns")
    shutil.copyfile(ROOT / "LICENSE", work / "LICENSE")
    resources = [reference("LICENSE", "text"), reference("Clay.icns", "image.icns"), reference("Clay.png", "image.png"),
                 reference("PrivacyInfo.xcprivacy", "text.xml"), reference("Privacy.txt", "text"),
                 reference("QiqiaoTitle.otf", "file"), reference("QiqiaoTitle-OFL.txt", "text")]
    product = obj("PBXFileReference", path="七巧.app", explicitFileType="wrapper.application",
                  sourceTree="BUILT_PRODUCTS_DIR")
    products = obj("PBXGroup", children=[product], name="Products", sourceTree="<group>")
    group = obj("PBXGroup", children=sources + resources + [products], sourceTree="<group>")

    def phase(kind, refs):
        return obj(kind, buildActionMask="2147483647", runOnlyForDeploymentPostprocessing="0",
                   files=[obj("PBXBuildFile", fileRef=ref) for ref in refs])

    settings.update(ALWAYS_SEARCH_USER_PATHS="NO", SUPPORTED_PLATFORMS="macosx", SWIFT_VERSION="6.0", MACOSX_DEPLOYMENT_TARGET="15.0",
                    SWIFT_ACTIVE_COMPILATION_CONDITIONS="", SWIFT_OPTIMIZATION_LEVEL="-O", SWIFT_COMPILATION_MODE="wholemodule",
                    DEBUG_INFORMATION_FORMAT="dwarf-with-dsym", ONLY_ACTIVE_ARCH="NO",
                    # A plain build keeps the linker's absolute object paths unless
                    # Xcode performs the same debug stripping as an archive.
                    DEPLOYMENT_POSTPROCESSING="YES", STRIP_INSTALLED_PRODUCT="YES", STRIP_STYLE="debugging",
                    ENABLE_HARDENED_RUNTIME="YES", ENABLE_APP_SANDBOX="NO",
                    CODE_SIGN_ENTITLEMENTS="", CODE_SIGN_STYLE="Manual",
                    CODE_SIGN_INJECT_BASE_ENTITLEMENTS="NO", PRODUCT_NAME="七巧",
                    EXECUTABLE_NAME="Qiqiao", PRODUCT_MODULE_NAME="Qiqiao",
                    INFOPLIST_FILE="Info.plist", SKIP_INSTALL="NO", INSTALL_PATH="/Applications")
    target = obj("PBXNativeTarget", name="Qiqiao", productName="七巧", productReference=product,
                 productType="com.apple.product-type.application", buildConfigurationList=config(settings),
                 buildPhases=[phase("PBXSourcesBuildPhase", sources),
                              phase("PBXResourcesBuildPhase", resources)], dependencies=[], buildRules=[])
    project = obj("PBXProject", buildConfigurationList=config({"SDKROOT": "macosx"}),
                  compatibilityVersion="Xcode 14.0", developmentRegion="zh_CN",
                  knownRegions=["zh_CN", "Base"], mainGroup=group, productRefGroup=products,
                  projectDirPath="", projectRoot="", targets=[target])
    folder = work / "Qiqiao.xcodeproj"
    folder.mkdir()
    (folder / "project.pbxproj").write_bytes(plistlib.dumps(
        dict(archiveVersion="1", objectVersion="56", classes={}, objects=objects, rootObject=project)))
    return folder


def cleanup(work):
    try:
        shutil.rmtree(work)
    except OSError as error:
        # Finder may write metadata between the directory scan and final rmdir.
        # Only retry that exact case in our own scratch directory.
        if (error.errno != errno.ENOTEMPTY or error.filename not in (work, str(work))
                or work.is_symlink() or list(work.iterdir()) != [work / ".DS_Store"]):
            raise
        (work / ".DS_Store").unlink()
        work.rmdir()


@contextmanager
def scratch(parent):
    work = Path(tempfile.mkdtemp(prefix=".qiqiao-build-", dir=parent))
    try:
        yield work
    finally:
        cleanup(work)


def main():
    parser = argparse.ArgumentParser(description="Build a universal macOS application using the fixed release identity.")
    parser.add_argument("--local", action="store_true", help="Independent local build without the official signing identity")
    parser.add_argument("output", type=Path, help="New output directory for 七巧.app")
    args = parser.parse_args()
    dest = args.output.absolute()
    dest.mkdir(parents=True, exist_ok=False)
    if not args.local:
        # Only this distribution build process creates a shared .app. Keep
        # the parent directory private if its caller requested that.
        os.umask(0o022)
    verify = runpy.run_path(str(ROOT / "scripts/verify-store.py"))
    run("python3", "-B", ROOT / "scripts/check-privacy.py", "--source-only")
    info = plistlib.loads((ROOT / "Store/Info.plist").read_bytes())
    info["CFBundleIdentifier"] = "io.github.is-test88.Qiqiao"
    with scratch(dest) as work:
        project = generate(work, dict(PRODUCT_BUNDLE_IDENTIFIER=info["CFBundleIdentifier"], CODE_SIGN_IDENTITY="-"))
        run("xcodebuild", "-quiet", "-project", project, "-scheme", "Qiqiao",
            "-configuration", "Release", "-destination", "generic/platform=macOS",
            "-derivedDataPath", work / "DerivedData", "ARCHS=arm64 x86_64", "build")
        app = work / "DerivedData/Build/Products/Release/七巧.app"
        if not args.local:
            sign(app)
        verify_signature(app, args.local)
        actual = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        for key in ("CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion", "CFBundleExecutable", "LSUIElement"):
            if actual[key] != info[key]:
                raise ValueError(key)
        verify["verify_shelf_services"](actual)
        verify["verify_title"](app / "Contents/Resources")
        verify["verify_intents"](app / "Contents/Resources")
        binary = app / "Contents/MacOS/Qiqiao"
        arches = subprocess.check_output(["/usr/bin/lipo", "-archs", binary], text=True).split()
        if sorted(arches) != ["arm64", "x86_64"]:
            raise ValueError(f"Unexpected architectures: {arches}")
        verify["verify_production_binary"](binary.read_bytes())
        app.rename(dest / app.name)
    print(dest / "七巧.app")


if __name__ == "__main__":
    main()
