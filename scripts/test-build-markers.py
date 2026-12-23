#!/usr/bin/env python3
"""Keep Swift fixture options and the two production build checks in sync, offline."""
from pathlib import Path
import re
import runpy
import unittest

BASE = Path(__file__).resolve().parent
VERIFY = runpy.run_path(str(BASE / "verify-store.py"))
CHECK = VERIFY["verify_production_binary"]
# Both local readers accept requests only from their own parent binary.
SHIPPING = {b"--mcp-stdio", b"--sheet-reader", b"--history-image-reader"}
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
                ("App.swift", b"--sheet-reader"),
                ("App.swift", b"--history-image-reader"),
                ("App.swift", b"--mcp-stdio"),
                ("App.swift", b"--mcp-stdio"),
                ("ClipImageReader.swift", b"--history-image-reader"),
                ("SheetBlocks.swift", b"--sheet-reader"),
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
