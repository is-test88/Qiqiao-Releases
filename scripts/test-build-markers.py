#!/usr/bin/env python3
"""Keep Swift fixture options and the two production build checks in sync, offline."""
from pathlib import Path
import plistlib
import re
import runpy
import tempfile
import unittest

BASE = Path(__file__).resolve().parent
VERIFY = runpy.run_path(str(BASE / "verify-store.py"))
CHECK = VERIFY["verify_production_binary"]
release_tag = runpy.run_path(str(BASE / "release_signing.py"))["release_tag"]
# Keep exact call sites and multiplicity. Each private worker requires both
# a dispatcher and a launcher. Classifying a flag alone cannot authorize it.
WORKERS = {
    b"--sheet-reader": "SheetBlocks.swift",
    b"--history-image-reader": "ClipImageReader.swift",
    b"--capture-heic": "CaptureHEIC.swift",
}
SHIPPING = {b"--mcp-stdio", *WORKERS}
DRIVER_ARGUMENTS = {b"--device", b"--yes"}
OPTION = re.compile(rb'"(--[A-Za-z][A-Za-z0-9_-]*)"')


def release_lines(data, store):
    """Evaluate the project's current conditional forms. Reject unfamiliar forms."""
    conditions = {b"DEBUG": False, b"PREVIEW_FIXTURES": False, b"!PREVIEW_FIXTURES": True, b"VAULT_PROBE": False,
                  b"DEBUG || PREVIEW_FIXTURES": False, b"QIQIAO_STORE": store, b"!QIQIAO_STORE": not store}
    stack = []
    active = True
    for number, raw in enumerate(data.splitlines(), 1):
        line = raw.strip()
        if line.startswith(b"#if "):
            condition = line[4:].strip()
            if condition not in conditions:
                raise ValueError(f"unclassified condition at {number}: {condition!r}")
            stack.append((active, False))
            active = active and conditions[condition]
        elif line == b"#else":
            if not stack or stack[-1][1]:
                raise ValueError(f"unexpected else at {number}")
            parent, _ = stack[-1]
            stack[-1] = (parent, True)
            active = parent and not active
        elif line == b"#endif":
            if not stack:
                raise ValueError(f"unexpected endif at {number}")
            active, _ = stack.pop()
        elif line.startswith((b"#if", b"#else", b"#endif")):
            raise ValueError(f"unclassified directive at {number}")
        elif active:
            yield number, line
    if stack:
        raise ValueError("unterminated conditional")


class BuildMarkers(unittest.TestCase):
    def test_stable_release_metadata(self):
        release_tag(plistlib.loads((BASE.parent / "Store/Info.plist").read_bytes()))
        def tag(version, build):
            return release_tag({"CFBundleShortVersionString": version, "CFBundleVersion": build})
        self.assertEqual(tag("1.1.0", "351"), "v1.1.0+351")
        for version, build in (("1.1", "351"), ("1.01.0", "351"), ("1.1.0-rc", "351"),
                               ("1.1.0", "0"), ("1.1.0", "0351"), ("1.1.0", "9007199254740992")):
            with self.subTest(version=version, build=build), self.assertRaises(ValueError):
                tag(version, build)

    def test_swift_option_inventory(self):
        literals = set()
        for source in (BASE.parent / "Sources/Qiqiao").glob("*.swift"):
            literals.update(OPTION.findall(source.read_bytes()))
        flags = set(VERIFY["DEVELOPMENT_FLAGS"])
        self.assertTrue(SHIPPING <= literals)
        self.assertFalse(SHIPPING & flags)
        self.assertEqual(literals - SHIPPING - DRIVER_ARGUMENTS - flags, set(),
                         "Classify new Swift flags explicitly, including longer variants")
        # A parent flag or suffix matching by accident must not block the relay.
        for flag in SHIPPING:
            CHECK(b"\0" + flag + b"\0")

    def test_release_entry_points(self):
        folder = BASE.parent / "Sources/Qiqiao"
        sources = set(folder.glob("*.swift"))
        self.assertEqual(sources, set(folder.rglob("*.swift")))
        for store in (False, True):
            reads, options = [], []
            for source in sorted(sources):
                if source.name == "VaultProbe.swift":
                    continue
                for number, line in release_lines(source.read_bytes(), store):
                    for option in OPTION.findall(line):
                        if not store and source.name == "MouseExtras.swift" and option in DRIVER_ARGUMENTS:
                            continue
                        self.assertIn(option, SHIPPING, f"{source.name}:{number} store={store}")
                        options.append((source.name, option))
                    if b"CommandLine.arguments" in line or b"ProcessInfo.processInfo.arguments" in line:
                        reads.append((source.name, line))
            self.assertEqual(reads, [
                ("App.swift", b"let args = Array(CommandLine.arguments.dropFirst())"),
                ("ClipMCP.swift", b"let path = Bundle.main.executableURL?.path ?? CommandLine.arguments[0]"),
            ])
            self.assertEqual(options, [
                *(("App.swift", option) for option in WORKERS),
                ("App.swift", b"--mcp-stdio"),
                ("App.swift", b"--mcp-stdio"),
                *sorted((source, option) for option, source in WORKERS.items()),
            ])

    def test_nested_and_inverted_branches(self):
        example = (b'#if DEBUG || PREVIEW_FIXTURES\n#if !QIQIAO_STORE\n"--clip-end"\n#else\n'
                   b'"--editor"\n#endif\n#else\n#if QIQIAO_STORE\nstore\n#else\nlocal\n#endif\n#endif')
        for store in (True, False):
            self.assertEqual([line for _, line in release_lines(example, store)],
                             [b"store" if store else b"local"])
            leaked = example + b'\n"--clip-end"'
            self.assertTrue(any(OPTION.search(line) for _, line in release_lines(leaked, store)))
        for invalid in (b"#if DEBUG", b"#if OTHER\n#endif", b"#elseif DEBUG", b"#else", b"#endif"):
            with self.assertRaises(ValueError):
                list(release_lines(invalid, False))

    def test_release_rejects_machine_paths_before_signing_and_packaging(self):
        signing = runpy.run_path(str(BASE / "release_signing.py"))
        with tempfile.TemporaryDirectory() as directory:
            executable = Path(directory) / "Contents/MacOS/Qiqiao"
            executable.parent.mkdir(parents=True)
            executable.write_bytes(b"\x00/Applications/\xff")
            signing["check_build_paths"](directory)
            for path in (b"/Users/test/DerivedData", b"/tmp/.qiqiao-build-123/Shot.o"):
                executable.write_bytes(b"\x00" + path + b"\x00")
                for operation in ("sign", "verify_signature"):
                    with self.subTest(path=path, operation=operation):
                        with self.assertRaisesRegex(ValueError, "构建路径"):
                            signing[operation](directory)

    def test_distribution_requires_readable_resources_and_executable(self):
        signing = runpy.run_path(str(BASE / "release_signing.py"))
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory) / "Fixture.app"
            binary = app / "Contents/MacOS/Qiqiao"
            binary.parent.mkdir(parents=True)
            info = app / "Contents/Info.plist"
            for file, mode in ((app, 0o755), (info.parent, 0o755), (binary.parent, 0o755),
                               (binary, 0o755), (info, 0o644)):
                if not file.exists():
                    file.write_bytes(b"fixture")
                file.chmod(mode)
            signing["check_bundle_access"](app)
            for file, mode in ((app, 0o700), (binary, 0o744), (info, 0o600), (info, 0o666)):
                original = file.stat().st_mode & 0o777
                file.chmod(mode)
                with self.subTest(file=file.name, mode=mode), self.assertRaisesRegex(ValueError, "权限"):
                    signing["verify_signature"](app)
                file.chmod(original)

    def test_archived_and_current_markers(self):
        markers = VERIFY["DEVELOPMENT_MARKERS"]
        self.assertEqual(len(markers), len(set(markers)))
        self.assertIn("设计工具 >>> demo".encode(), markers)
        for marker in markers:
            with self.subTest(marker=marker):
                with self.assertRaises(SystemExit) as caught:
                    CHECK(b"\xff\x00" + marker + b"\x00")
                self.assertEqual(str(caught.exception), "归档检查失败 发现开发入口 " + marker.decode())


if __name__ == "__main__":
    unittest.main()
