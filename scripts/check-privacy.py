#!/usr/bin/env python3
"""本地核对七巧归档、当前 Store 与 Swift 源码。不启动应用，不代替 Xcode 隐私报告。"""
import argparse
import hashlib
from pathlib import Path
import plistlib
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
PREFIX = "NSPrivacyAccessedAPICategory"
# Project baseline, not an exhaustive list of platform APIs or approved purposes.
REASONS = {
    "UserDefaults": ["CA92.1"],
    "SystemBootTime": ["35F9.1"],
    "FileTimestamp": ["C617.1", "3B52.1"],
    "DiskSpace": ["E174.1"],
}
SOURCE = {
    "UserDefaults": r"\b(UserDefaults|AppStorage)\b",
    "SystemBootTime": r"\b(systemUptime|mach_absolute_time|uptimeNanoseconds)\b",
    "FileTimestamp": r"\b(lstat|fstat|fstatat|st_ctimespec|st_mtimespec|st_birthtimespec|creationDateKey|contentModificationDateKey)\b|\bstat\(\s*[^)]",
    "DiskSpace": r"\b(statfs|fstatfs|statvfs|fstatvfs|systemFreeSize|volumeAvailableCapacity\w*|volumeTotalCapacity\w*)\b",
    "ActiveKeyboards": r"\bactiveInputModes\b",
}
BINARY = {
    "UserDefaults": r"standardUserDefaults|_OBJC_CLASS_\$_NSUserDefaults",
    "SystemBootTime": r"systemUptime|_mach_absolute_time",
    "FileTimestamp": r"_(?:lstat|stat|fstat|fstatat)(?:\$INODE64)?|_NSURL(?:CreationDate|ContentModificationDate)Key",
    "DiskSpace": r"_(?:f?statv?fs)(?:\$INODE64)?|_NSURLVolume(?:Available|Total)Capacity\w*|_NSFileSystemFreeSize",
    "ActiveKeyboards": r"activeInputModes",
}
TOPICS = ("离线", "加密保存", "剪贴板", "暂存架", "临时副本", "分享", "同步文件夹",
          "屏幕录制", "辅助功能", "撤销授权", "GitHub", "版本号", "关闭自动检查")


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def manifest(content):
    rows = content["NSPrivacyAccessedAPITypes"]
    require(type(rows) is list, "API 声明格式错误")
    declared = {}
    for row in rows:
        category = row["NSPrivacyAccessedAPIType"]
        reasons = row["NSPrivacyAccessedAPITypeReasons"]
        require(category.startswith(PREFIX) and category[len(PREFIX):] not in declared, "类别格式错误或重复")
        declared[category[len(PREFIX):]] = reasons
    for category, expected in REASONS.items():
        reasons = declared.get(category)
        require(type(reasons) is list and all(type(code) is str for code in reasons)
                and sorted(reasons) == sorted(expected), f"项目基线缺失或变化 {category} {expected}")
    require(set(declared) == set(REASONS), "出现未复核类别")
    require(content.get("NSPrivacyTracking") is False and content.get("NSPrivacyTrackingDomains") == []
            and content.get("NSPrivacyCollectedDataTypes") == [], "跟踪或收集声明与本项目基线不符")
    return declared


def binary_signals(symbols, selectors):
    words = set(symbols.splitlines())
    words.update(re.findall(r"^[0-9a-fA-F]+\s+(\S+)$", selectors, re.M))
    return {key: sorted(token for token in words if re.fullmatch(pattern, token))
            for key, pattern in BINARY.items()}


def compare(declared, signals, origin, *, verbose=True):
    for category, hits in signals.items():
        if hits:
            if verbose:
                print(origin, category, " ".join(hits))
            require(category in declared, f"{origin} 有未登记的 {category} 线索 " + " ".join(hits))
        else:
            require(category not in declared, f"{origin} 未找到预期的 {category} 线索，需复核")


def notices(text):
    return [term for term in TOPICS if term not in text]


def run(*args):
    return subprocess.check_output(args, stderr=subprocess.PIPE)


def check_sources(declared, *, verbose=True):
    text = (ROOT / "Store/Privacy.txt").read_text(encoding="utf-8")
    notice = text + (ROOT / "Sources/Qiqiao/PrivacyView.swift").read_text(encoding="utf-8")
    require(not notices(notice), f"隐私说明缺少 {notices(notice)}")
    require(not any(term in text for term in ("绝不联网", "完全不联网", "MCP")),
            "请核对联网说明，移除内部术语")
    sources = {p.name: p.read_text(encoding="utf-8") for p in sorted((ROOT / "Sources/Qiqiao").glob("*.swift"))
               if p.name != "VaultProbe.swift"}
    for file, code in sources.items():
        require(not re.search(r"\bSec(?:Item|Keychain)\w+\s*\(", code), f"{file} 含钥匙串操作")
    hits = {key: [f"{file}:{i}" for file, code in sources.items()
                  for i, line in enumerate(code.splitlines(), 1) if re.search(pattern, line)]
            for key, pattern in SOURCE.items()}
    compare(declared, hits, "源码", verbose=verbose)
    require('forResource: "Privacy", withExtension: "txt"' in sources["PrivacyView.swift"]
            and "PrivacyView(model: model)" in sources["Panel.swift"], "未定位应用内隐私说明加载入口")


def check(archive):
    app = archive / "Products/Applications/七巧.app"
    binary = app / "Contents/MacOS/Qiqiao"
    resources = app / "Contents/Resources"
    run("/usr/bin/codesign", "--verify", "--strict", "--all-architectures", app)
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    print("归档", info["CFBundleShortVersionString"], "构建", info["CFBundleVersion"],
          "程序 SHA256", hashlib.sha256(binary.read_bytes()).hexdigest())
    drift = []
    for name in ("PrivacyInfo.xcprivacy", "Privacy.txt"):
        data = (resources / name).read_bytes()
        print(name, "SHA256", hashlib.sha256(data).hexdigest())
        if data != (ROOT / "Store" / name).read_bytes():
            drift.append(name)
    declared = manifest(plistlib.loads((resources / "PrivacyInfo.xcprivacy").read_bytes()))
    print("清单", declared, "跟踪关闭，跟踪域和收集类型均为空")
    check_sources(declared)
    require(set(run("xcrun", "lipo", "-archs", binary).decode().split()) == {"arm64", "x86_64"}, "归档架构变化")
    for arch in ("arm64", "x86_64"):
        symbols = run("xcrun", "nm", "-arch", arch, "-uj", binary).decode()
        selectors = run("xcrun", "otool", "-arch", arch, "-v", "-s", "__TEXT", "__objc_methname", binary).decode()
        compare(declared, binary_signals(symbols, selectors), arch)
        ent = plistlib.loads(run("/usr/bin/codesign", "-d", "--arch", arch, "--entitlements", "-", "--xml", app))
        require(ent.get("com.apple.security.app-sandbox") is True and not any(
            key.startswith("com.apple.security.network.") and value for key, value in ent.items()),
            arch + " 沙盒或网络权限变化")
        print(arch, "沙盒启用，未见网络权限")
    missing = notices((resources / "Privacy.txt").read_text(encoding="utf-8"))
    print("说明关键词待人工复核", "、".join(missing) if missing else "未发现预设关键词缺口")
    require(not drift, "、".join(drift) + " 与当前 Store 不一致，请使用归档对应的源码版本复核")
    print("只核对当前项目基线。源码含条件编译分支，符号与关键词不能证明实际用途、数据流或文案充分性。")


def self_test():
    rows = [{"NSPrivacyAccessedAPIType": PREFIX + key, "NSPrivacyAccessedAPITypeReasons": [reason]}
            for key, reason in (("UserDefaults", "CA92.1"), ("SystemBootTime", "35F9.1"), ("DiskSpace", "E174.1"))]

    def with_file_reasons(reasons):
        return rows + [{"NSPrivacyAccessedAPIType": PREFIX + "FileTimestamp",
                        "NSPrivacyAccessedAPITypeReasons": reasons}]

    valid = with_file_reasons(["C617.1", "3B52.1"])
    sample = dict(NSPrivacyAccessedAPITypes=valid, NSPrivacyTracking=False,
                  NSPrivacyTrackingDomains=[], NSPrivacyCollectedDataTypes=[])
    manifest(sample)
    manifest(dict(sample, NSPrivacyAccessedAPITypes=with_file_reasons(["3B52.1", "C617.1"])))
    bad_reasons = (["C617.1"], ["3B52.1"], ["C617.1", "DDA9.1"], ["C617.1", "3B52.1", "3B52.1"],
                   ["C617.1", "3B52.1", "?"], ["C617.1", 1], "C617.1")
    malformed = [dict(NSPrivacyAccessedAPITypes=with_file_reasons(value)) for value in bad_reasons]
    malformed.append(dict(NSPrivacyAccessedAPITypes=[
        entry for entry in valid if entry["NSPrivacyAccessedAPIType"] != PREFIX + "DiskSpace"]))
    malformed.append(dict(NSPrivacyAccessedAPITypes=[
        dict(entry, NSPrivacyAccessedAPITypeReasons=["?"])
        if entry["NSPrivacyAccessedAPIType"] == PREFIX + "DiskSpace" else entry for entry in valid]))
    for invalid in (dict(NSPrivacyAccessedAPITypes=rows), dict(NSPrivacyTracking=0),
                    dict(NSPrivacyAccessedAPITypes=valid + valid[:1]),
                    dict(NSPrivacyAccessedAPITypes=[dict(valid[0], NSPrivacyAccessedAPITypeReasons=["?"]),
                                                   *valid[1:]]), *malformed):
        try:
            manifest(dict(sample, **invalid))
        except ValueError:
            continue
        raise ValueError("自测漏检清单变动")
    for token in ("lstat", "fstat", "fstatat", "st_birthtimespec", "st_mtimespec"):
        require(re.search(SOURCE["FileTimestamp"], token), "源码线索漏检 " + token)
    for symbol in ("_lstat", "_lstat$INODE64", "_fstat", "_fstat$INODE64", "_fstatat", "_fstatat$INODE64"):
        hits = binary_signals(symbol + "\n_NSURLFileSizeKey\n_fstatfs", "001  systemUptime\n002  standardUserDefaults")
        require({key for key in hits if hits[key]} == set(REASONS), "符号分类错误")
    for symbol in ("_statfs$INODE64", "_fstatfs$INODE64", "_statvfs", "_fstatvfs"):
        require(binary_signals(symbol, "")["DiskSpace"], "磁盘容量符号漏检 " + symbol)
    for line in ("statfs()", "Darwin.fstatfs(fd, &fs)", ".volumeAvailableCapacityKey"):
        require(re.search(SOURCE["DiskSpace"], line), "磁盘容量源码漏检 " + line)
    for line in ("fstat(fd, &s)", ".volumeIsLocalKey", ".volumeIsLocal"):
        require(not re.search(SOURCE["DiskSpace"], line), "磁盘容量源码误报 " + line)
    try:
        compare({k: v for k, v in REASONS.items() if k != "DiskSpace"},
                {"DiskSpace": ["Sample.swift:2"]}, "源码", verbose=False)
    except ValueError as error:
        require("Sample.swift:2" in str(error), "未定位磁盘容量线索")
    else:
        raise ValueError("未拒绝清单外的磁盘容量线索")
    require(not notices(" ".join(TOPICS)), "文案提示误报")
    require("撤销授权" in notices("屏幕录制"), "授权提示漏检")
    require("GitHub" in notices("离线"), "更新联网提示漏检")
    print("隐私清单与二进制线索合成自测通过")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", nargs="?", type=Path, help="同版本 .xcarchive 路径")
    parser.add_argument("--self-test", action="store_true")
    parser.add_argument("--source-only", action="store_true", help="编译前只核对 Store 隐私清单和 Swift 源码")
    args = parser.parse_args()
    if sum((bool(args.archive), args.self_test, args.source_only)) != 1:
        parser.error("归档路径、--self-test 和 --source-only 三选一")
    try:
        if args.self_test:
            self_test()
        elif args.source_only:
            check_sources(manifest(plistlib.loads((ROOT / "Store/PrivacyInfo.xcprivacy").read_bytes())),
                          verbose=False)
        else:
            check(args.archive)
    except (OSError, ValueError, KeyError, TypeError, AttributeError, plistlib.InvalidFileException,
            subprocess.CalledProcessError) as error:
        sys.exit(f"隐私核查失败 {error}")
