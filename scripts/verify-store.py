#!/usr/bin/env python3
"""Inspect an actual archive. Probe mode never establishes distribution readiness."""
import argparse
import datetime
import hashlib
import json
import plistlib
import re
import stat
import struct
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def output(*args):
    return subprocess.check_output(args)


def check(ok, label):
    if not ok:
        raise SystemExit("归档检查失败 " + label)


def plist(path):
    return plistlib.loads(path.read_bytes())


def same_plist(left, right):
    # Python equality treats <integer>1</integer> as <true/> (also in nested dicts).
    return plistlib.dumps(left) == plistlib.dumps(right)


# Keep the release contract independent of the plist copied into the archive.
CONTENT_TYPES = ["public.utf8-plain-text", "public.url", "public.png", "public.tiff", "public.jpeg"]
SHELF_SERVICES = (
    ("加入七巧暂存架", "addFilesToShelf", ["public.file-url"]),
    ("用七巧新建暂存架", "newShelfWithFiles", ["public.file-url"]),
    ("将所选内容加入七巧暂存架", "addContentToShelf", CONTENT_TYPES),
    ("用所选内容新建七巧暂存架", "newShelfWithContent", CONTENT_TYPES),
)


def verify_shelf_services(info):
    services = info.get("NSServices")
    check(isinstance(services, list) and len(services) == len(SHELF_SERVICES),
          "暂存架服务数量 NSServices")
    for label, message, types in SHELF_SERVICES:
        expected = {"NSMenuItem": {"default": label}, "NSMessage": message,
                    "NSPortName": "七巧", "NSSendTypes": types}
        check(expected in services, "暂存架服务声明 " + message)


def verify_store_policy(binary, arch):
    # QIQIAO_STORE must select restricted behavior even when SecTask cannot
    # report entitlements. The actual signature is checked separately below.
    symbols = set(output("xcrun", "nm", "-arch", arch, "-u", binary).decode().split())
    check(symbols, "缺少动态引用清单 " + arch)
    check("_SecTaskCopyValueForEntitlement" not in symbols, "商店策略依赖运行时权限查询 " + arch)
    element_calls = sorted(name for name in symbols if name.startswith("_AXUIElement"))
    check(not element_calls, "跨应用辅助功能元素调用 " + arch + " " + " ".join(element_calls))


def verify_shelf_selectors(binary, arch):
    # Require whole selectors in each slice, not a substring in a shared binary.
    names = output("xcrun", "otool", "-arch", arch, "-v", "-s", "__TEXT",
                   "__objc_methname", binary).decode()
    selectors = set(re.findall(r"^[0-9a-fA-F]+[ \t]+(\S+)$", names, re.M))
    # NSApplication.terminate(_:) uses "terminate:" to quit our own app.
    # The zero-argument selectors would attempt to quit another application.
    check(selectors.isdisjoint({"terminate", "forceTerminate"}), "跨应用退出选择器 " + arch)
    for selector in ["setServicesProvider:"] + [
            message + ":userData:error:" for _, message, _ in SHELF_SERVICES]:
        check(selector in selectors, "暂存架服务选择器 " + arch + " " + selector)


def verify_title(resources):
    for name, expected in (("QiqiaoTitle.otf", "bbf39b2f99043411ed7f763e4163eb08fbb21e0a30cca146ac139db15d993e70"),
                           ("QiqiaoTitle-OFL.txt", "fcac737e761ec63dbfbdce11030a1780161920d80315edba9c8beff1c2bac5a2")):
        data = (resources / name).read_bytes()
        check(data == (ROOT / "Store" / name).read_bytes() and hashlib.sha256(data).hexdigest() == expected,
              "标题字体或许可不匹配 " + name)


def verify_intents(resources):
    folder = resources / "Metadata.appintents"
    expected = {
        "OpenShelfIntent": ("打开暂存架", None),
        "CreateShelfIntent": ("新建暂存架", None),
        "AddShelfTextIntent": ("添加文字到暂存架", "text"),
        "AddShelfLinkIntent": ("添加网页链接到暂存架", "link"),
        "AddShelfImageIntent": ("添加图片到暂存架", "image"),
        "AddShelfFilesIntent": ("添加文件临时副本到暂存架", "files"),
    }
    try:
        version = json.loads((folder / "version.json").read_bytes())
        check(version["version"] == "3.0" and bool(version["toolsVersion"]), "快捷指令生成版本")
        data = json.loads((folder / "extract.actionsdata").read_bytes())
        actions = data["actions"]
        check(set(actions) == set(expected), "快捷指令动作清单")
        for key, (title, payload) in expected.items():
            action = actions[key]
            check(action["identifier"] == key and action["title"]["key"] == title
                  and action["isDiscoverable"] is True and action["openAppWhenRun"] is True,
                  "快捷指令入口 " + key)
            # Metadata v3 encodes requiresLocalDeviceAuthentication as 2.
            check(action.get("authenticationPolicy") == 2 and action.get("isAuthPolExplicit") is True,
                  "快捷指令解锁 " + key)
            names = [payload, "destination", "name"] if payload else ["name"]
            params = action["parameters"]
            check([p["name"] for p in params] == names and all(
                p["isOptional"] is (p["name"] == "name") for p in params), "快捷指令参数 " + key)
        enums = data["enums"]
        check(len(enums) == 1 and enums[0]["identifier"] == "ShelfIntentDestination"
              and [case["identifier"] for case in enums[0]["cases"]] == ["current", "new", "named"],
              "快捷指令目标")
    except (ValueError, KeyError, TypeError, IndexError) as exc:
        raise SystemExit("归档检查失败 快捷指令元数据") from exc
    print("快捷指令元数据 6 个中文动作均要求本机解锁，3 个添加目标，未运行系统快捷指令")


def verify_products(products, probe):
    # The generated Xcode target installs one app, with no helpers or frameworks.
    app = products / "Applications/七巧.app"
    contents = app / "Contents"
    layout = {
        products: {"Applications"},
        products / "Applications": {"七巧.app"},
        app: {"Contents"},
        contents: {"Info.plist", "PkgInfo", "MacOS", "Resources", "_CodeSignature"},
        contents / "MacOS": {"Qiqiao"},
        contents / "_CodeSignature": {"CodeResources"},
        contents / "Resources": {"Clay.png", "Clay.icns", "PrivacyInfo.xcprivacy", "Privacy.txt",
                                 "QiqiaoTitle.otf", "QiqiaoTitle-OFL.txt",
                                 "Metadata.appintents"},
        contents / "Resources/Metadata.appintents": {"extract.actionsdata", "version.json"},
    }
    if not probe:
        layout[contents].add("embedded.provisionprofile")
    for folder, entries in layout.items():
        check(not folder.is_symlink() and folder.is_dir(), "归档目录 " + folder.name)
        diff = {p.name for p in folder.iterdir()} ^ entries
        check(not diff, "归档内容清单 " + folder.name + " " + ", ".join(sorted(diff)))
        for name in entries:
            path = folder / name
            if path in layout:
                continue
            mode = path.lstat().st_mode
            check(stat.S_ISREG(mode), "归档文件类型 " + name)
            if path == contents / "MacOS/Qiqiao":
                check(mode & stat.S_IXUSR, "归档执行权限 " + name)
            else:
                check(not mode & 0o111, "归档执行权限 " + name)
    return app


def verify_icon(path):
    # Check the 1x/2x representations produced by scripts/Icon.swift.
    with tempfile.TemporaryDirectory() as folder:
        icons = Path(folder) / "Clay.iconset"
        result = subprocess.run(["iconutil", "-c", "iconset", path, "-o", icons])
        check(result.returncode == 0, "软陶图标无法解包")
        for side in (16, 32, 128, 256, 512):
            for scale, suffix in ((1, ""), (2, "@2x")):
                icon = icons / f"icon_{side}x{side}{suffix}.png"
                pixels = side * scale
                check(icon.is_file() and icon.read_bytes()[16:24] == struct.pack(">II", pixels, pixels),
                      "软陶图标尺寸 " + icon.name)


def uuids(path):
    result = output("xcrun", "dwarfdump", "--uuid", path).decode()
    return set(re.findall(r"UUID: ([A-F0-9-]+) \(([^)]+)\)", result, re.I))


def distribution(app, entitlements, signature, args, arch):
    authority = next((line for line in signature if line.startswith("Authority=")), "")
    check(authority.startswith("Authority=Apple Distribution:") and
          "TeamIdentifier=" + args.team in signature, "签名身份 " + arch)
    profile = plistlib.loads(output("security", "cms", "-D", "-i",
                                  app / "Contents/embedded.provisionprofile"))
    check(profile["UUID"].upper() == args.profile.upper() and args.team in profile["TeamIdentifier"],
          "描述文件或团队不匹配")
    check(profile["ExpirationDate"] > datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
          and not profile.get("ProvisionsAllDevices") and not profile.get("ProvisionedDevices"),
          "描述文件已过期或不适合商店")
    with tempfile.TemporaryDirectory() as folder:
        prefix = Path(folder) / "leaf"
        output("/usr/bin/codesign", "-d", "--arch", arch, "--extract-certificates", prefix, app)
        leaf = Path(str(prefix) + "0").read_bytes()
        check(leaf in profile["DeveloperCertificates"], "证书与描述文件")
    for name in ("com.apple.application-identifier", "com.apple.developer.team-identifier"):
        value = entitlements.pop(name, None)
        check(value and value == profile["Entitlements"].get(name), name)
        if name.endswith("application-identifier"):
            check(value in {p + "." + args.bundle for p in profile["ApplicationIdentifierPrefix"]}, name)
        else:
            check(value == args.team, name)
    return leaf


# Shared by native trials and both slices of the store archive. Preserve historical
# markers after a fixture is removed. Short Swift flags may be inlined, so keep
# independent long sample strings and scenario diagnostics as well.
DEVELOPMENT_FLAGS = (
    b"--history-resource-study", b"--rapid-queries", b"--sheet-study", b"--foreground-study", b"--mixed-reader-study",
    b"--edit-return", b"--editor-returns", b"--queue-selected",
    b"--feature-browser", b"--feature-images", b"--feature-missing", b"--feature-results",
    b"--feature-return", b"--feature-visit",
    b"--action-damaged", b"--action-hover", b"--action-settings", b"--awake", b"--awake-custom", b"--awake-minutes", b"--awake-timing-check",
    b"--awake-launch", b"--awake-running", b"--bar", b"--bar-collect", b"--bar-damaged", b"--bar-missing",
    b"--bar-search-check", b"--bar-strip-check",
    b"--bar-drag", b"--bar-live", b"--bar-overflow", b"--bar-private", b"--bar-profile", b"--bar-recent", b"--bar-recovery", b"--bar-roundtrip",
    b"--bar-saved", b"--bar-strip", b"--bar-temporary", b"--battery-fixture", b"--board-editor",
    b"--board-list", b"--capture-every-frame", b"--capture-options", b"--capture-panel", b"--capture-qr",
    b"--studio-solid", b"--clay-dark", b"--clip-attachments", b"--clip-card-check", b"--clip-damaged", b"--clip-end",
    b"--clip-exclusions", b"--clip-export", b"--clip-import", b"--clip-list", b"--clip-mcp",
    b"--clip-preview", b"--clip-quick", b"--clip-request", b"--clip-restore", b"--cycle", b"--cycle-apps",
    b"--cycle-desktop-study", b"--cycle-empty", b"--cycle-fallback", b"--cycle-group", b"--cycle-icons", b"--cycle-cards",
    b"--cycle-import", b"--cycle-night", b"--cycle-clay", b"--cycle-profile", b"--cycle-rules", b"--cycle-search",
    b"--cycle-titles", b"--draft-color", b"--draft-image", b"--draft-long", b"--draft-roundtrip",
    b"--editor", b"--editor-color", b"--editor-opacity", b"--editor-pin", b"--editor-quick",
    b"--editor-reading", b"--editor-redactions", b"--editor-redactions-apply", b"--editor-redactions-cancel",
    b"--editor-reselect", b"--editor-tool", b"--export-options", b"--feedback-denied",
    b"--fixtures", b"--floating-shelf", b"--local-actions", b"--long-paused", b"--long-active", b"--manual-seam",
    b"--seam-alternatives", b"--workspace-stop-check", b"--workspace-export-check", b"--reading-actions",
    b"--mcp-study", b"--mouse", b"--mouse-buttons", b"--needs-access", b"--paste", b"--paste-batch",
    b"--paste-draft", b"--paste-empty", b"--paste-queue", b"--paste-search", b"--preferences",
    b"--preview-capture-error", b"--preview-error", b"--privacy", b"--promise-other", b"--promise-wait",
    b"--module-preferences", b"--picker-compact", b"--picker-drag", b"--picker-filing", b"--picker-rail", b"--picker-reading",
    b"--queue-reverse", b"--region-adjust", b"--restricted", b"--retract-enabled", b"--retract-settings",
    b"--rules-damaged", b"--rules-pause", b"--rules-title", b"--search-empty", b"--search-study",
    b"--shelf-collage", b"--shelf-content", b"--shelf-deck", b"--shelf-editor", b"--shelf-files", b"--shelf-names",
    b"--shelf-hover", b"--shelf-images", b"--shelf-interrupted", b"--shelf-list", b"--shelf-pdf",
    b"--shelf-reading", b"--shelf-recovery-check", b"--shelf-trash-review", b"--shelf-trash-study",
    b"--shortcut-conflict", b"--shortcuts", b"--shot-feedback", b"--snapshot", b"--startup-custom",
    b"--startup-options", b"--update-options", b"--storage-conflict", b"--strip-app", b"--strip-collapsed", b"--strip-backdrop", b"--wake-times", b"--picker-queue", b"--quick-power", b"--quick-wheel", b"--shelf-expanded", b"--strip-compact", b"--strip-relaxed",
    b"--target-long", b"--transfer-study", b"--trigger-enabled", b"--trigger-exclusions",
    b"--trigger-settings", b"--watch-enabled", b"--watch-paused", b"--watch-settings", b"--wheel-custom",
    b"--wheel-damaged", b"--wheel-devices", b"--wheel-devices-study", b"--wheel-ready",
    b"--wheel-roundtrip", b"--wheel-rules", b"--wheel-save", b"--window-group", b"--window-tabs",
    b"--windows", b"--windows-desktop", b"--windows-full", b"--windows-hidden", b"--windows-mini",
    b"--workspace", b"--workspace-focus", b"--workspace-minimum", b"--workspace-roundtrip",
    b"--workspace-startup",
)
DEVELOPMENT_MARKERS = DEVELOPMENT_FLAGS + (
    "设计工具 >>> demo".encode(),
    b"BarStripStudy", b"CycleProfileStudy", b"DividerPressStudy", b"MCP_CLOSED", b"MCP_READY",
    b"MouseButtonStudy", b"MouseOpenStudy", b"QiqiaoStudyInput", b"ShelfActionStudy", b"ShelfContentStudy",
    b"ShelfIntentStudy", b"ShelfPromiseStudy", b"ShelfTrashStudy", b"StartupStudy", b"WatchStudy",
    b"WheelDeviceStudy", b"WindowShotStudy", b"bar-recheck sandbox=", b"clip-attachments sandbox=",
    b"clip-mcp probe failed", b"clip-mcp sandbox=", b"clip-migration sandbox=", b"clip-privacy sandbox=",
    b"cycle-bindings sandbox=", b"cycle-desktop sandbox=", b"cycle-launch sandbox=", b"divider sandbox=",
    b"divider-press sandbox=", b"draft restored", b"intake-preflight sandbox=", b"intent-perform sandbox=",
    b"local.qiqiao.vaultprobe", b"mouse-buttons sandbox=", b"mouse-open sandbox=",
    b"promise-deadline sandbox=", b"quick-save sandbox=", b"shelf recovery=", b"shelf-intents sandbox=",
    b"shelf-trash probe failed", b"shelf-trash sandbox=", b"shot-feedback sandbox=",
    b"target-search width=", b"text-ready=", b"vault probe failed", b"wheel-devices probe failed",
    b"wheel-devices sandbox=", b"workspace appearance", b"workspace timing=", b"workspace cards=", b"workspace controls=",
    b"workspace bar=", b"workspace focus=", b"workspace export=", b"workspace reading=", b"workspace history=",
)


def verify_production_binary(data):
    # Report a specific flag before its shorter prefix (e.g. --workspace-focus).
    for marker in sorted(DEVELOPMENT_MARKERS, key=len, reverse=True):
        check(marker not in data, "发现开发入口 " + marker.decode())


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("archive", type=Path)
    parser.add_argument("--probe", action="store_true")
    parser.add_argument("--team")
    parser.add_argument("--profile")
    parser.add_argument("--bundle")
    args = parser.parse_args()
    if args.probe:
        check(not any((args.team, args.profile, args.bundle)), "临时归档不能指定正式身份")
        args.bundle = "local.qiqiao.archiveprobe"
    else:
        check(re.fullmatch("[A-Z0-9]{10}", args.team or "") and
              re.fullmatch(r"(?!local\.)[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", args.bundle or "") and
              re.fullmatch(r"[A-Fa-f0-9]{8}(?:-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}", args.profile or ""),
              "正式检查需要团队、描述文件和正式 Bundle ID")
    archive = args.archive
    metadata = plist(archive / "Info.plist")["ApplicationProperties"]
    check(metadata["ApplicationPath"] == "Applications/七巧.app", "归档应用路径")
    app = verify_products(archive / "Products", args.probe)
    contents = app / "Contents"
    binary = contents / "MacOS/Qiqiao"
    resources = contents / "Resources"
    verify_intents(resources)
    info = plist(contents / "Info.plist")
    verify_shelf_services(info)
    expected = plist(ROOT / "Store/Info.plist")
    verify_shelf_services(expected)
    expected.update(CFBundleIdentifier=args.bundle, LSApplicationCategoryType="public.app-category.utilities")
    for key, value in expected.items():
        check(key in info and same_plist(info[key], value), key)
    pkg = expected["CFBundlePackageType"] + expected.get("CFBundleSignature", "????")
    check((contents / "PkgInfo").read_bytes() == pkg.encode("ascii"), "PkgInfo")
    for key in ("CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion"):
        check(metadata.get(key) == info[key], "归档元数据 " + key)
    verify_title(resources)
    check((resources / "Privacy.txt").read_bytes() == (ROOT / "Store/Privacy.txt").read_bytes(), "离线隐私说明")
    check(same_plist(plist(resources / "PrivacyInfo.xcprivacy"), plist(ROOT / "Store/PrivacyInfo.xcprivacy")),
          "隐私清单")
    atlas = (resources / "Clay.png").read_bytes()
    check(atlas == (ROOT / "Store/Clay.png").read_bytes()
          and atlas[16:24] == struct.pack(">II", 877, 317)
          and (ROOT / "Store/Clay.sha256").read_text() == hashlib.sha256(atlas).hexdigest() + "  Store/Clay.png\n",
          "软陶资源")
    verify_icon(resources / "Clay.icns")
    check(set(output("xcrun", "lipo", "-archs", binary).decode().split()) == {"arm64", "x86_64"},
          "通用架构")
    for arch in ("arm64", "x86_64"):
        verify_shelf_selectors(binary, arch)
        verify_store_policy(binary, arch)
    ids = uuids(binary)
    check((archive / "dSYMs/七巧.app.dSYM").is_dir() and len(ids) == 2 and ids == uuids(archive / "dSYMs/七巧.app.dSYM"), "调试符号不匹配")
    data = binary.read_bytes()
    verify_production_binary(data)
    output("/usr/bin/codesign", "--verify", "--strict", "--all-architectures", app)
    check(set(metadata.get("Architectures", [])) == {"arm64", "x86_64"}, "归档架构")
    expected_permissions = plist(ROOT / "Store/Sandbox.entitlements")
    check(expected_permissions.get("com.apple.security.app-sandbox") is True, "缺少沙盒声明")
    signing_leaf = None
    for arch in ("arm64", "x86_64"):
        build = output("xcrun", "vtool", "-arch", arch, "-show-build", binary).decode().split()
        check(build[build.index("platform") + 1] == "MACOS" and
              build[build.index("minos") + 1] == expected["LSMinimumSystemVersion"] and
              "macosx" + build[build.index("sdk") + 1] == info.get("DTSDKName"),
              "最低版本或 SDK " + arch)
        signature = subprocess.check_output(["/usr/bin/codesign", "-dv", "--arch", arch, "--verbose=4", app],
                                            stderr=subprocess.STDOUT).decode()
        check(re.search(r"flags=0x[0-9a-f]+[(]([^)]*,)?runtime(,|[)])", signature), "运行时强化 " + arch)
        fields = signature.splitlines()
        check("Identifier=" + args.bundle in fields, "签名标识与 Bundle ID 不一致 " + arch)
        entitlements = plistlib.loads(output("/usr/bin/codesign", "-d", "--arch", arch,
                                             "--entitlements", "-", "--xml", app))
        if args.probe:
            check("Signature=adhoc" in fields, "预期临时签名")
        else:
            check(metadata.get("Team") == args.team, "归档团队")
            leaf = distribution(app, entitlements, fields, args, arch)
            check(signing_leaf is None or signing_leaf == leaf, "双架构发行证书不一致")
            signing_leaf = leaf
        check(same_plist(entitlements, expected_permissions), "沙盒权限 " + arch)
    print("SDK", info.get("DTSDKName"), "version", info["CFBundleShortVersionString"],
          "build", info["CFBundleVersion"], "UUID", sorted(ids))
    print("SHA256", hashlib.sha256(data).hexdigest())
    print("本地临时归档通过，不可提交" if args.probe else "本地发行归档检查通过，仍需 Xcode 商店验证")


if __name__ == "__main__":
    main()
