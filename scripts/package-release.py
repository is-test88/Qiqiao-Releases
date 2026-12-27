#!/usr/bin/env python3
"""Package a built 七巧.app into a GitHub Releases zip archive and SHA-256 checksum."""
import argparse
from release_signing import release_tag, verify_signature
import hashlib
from pathlib import Path
import plistlib
import subprocess
import zipfile


def run(*args):
    subprocess.run(args, check=True)


def detect_arch(binary: Path) -> str:
    arches = sorted(subprocess.check_output(["/usr/bin/lipo", "-archs", str(binary)], text=True).split())
    if arches == ["arm64", "x86_64"]:
        return "universal"
    if len(arches) == 1:
        return arches[0]
    return "-".join(arches)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--local", action="store_true", help="Independent local build without the official signing identity")
    parser.add_argument("app", type=Path, help="已构建并验签的 七巧.app 路径")
    parser.add_argument("--output-dir", type=Path, default=None, help="输出目录（默认与 .app 同级）")
    parser.add_argument("--repo", default="is-test88/Qiqiao-Releases", help="GitHub 仓库（owner/repo）")
    args = parser.parse_args()

    app = args.app.resolve()
    if not app.is_dir() or app.suffix != ".app":
        parser.error("请提供有效的 .app 目录路径")

    verify_signature(app, args.local)
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    tag = release_tag(info)
    root = Path(__file__).resolve().parents[1]
    if tag != release_tag(plistlib.loads((root / "Store/Info.plist").read_bytes())):
        parser.error("安装包与当前源码版本不一致，请重新构建")
    short_version = info["CFBundleShortVersionString"]
    build_version = info["CFBundleVersion"]
    executable = info["CFBundleExecutable"]
    arch = detect_arch(app / "Contents/MacOS" / executable)

    out_dir = (args.output_dir or app.parent).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    zip_name = f"Qiqiao-{short_version}-{arch}.zip"
    zip_path = out_dir / zip_name
    sha_path = out_dir / f"{zip_name}.sha256"
    if zip_path.exists():
        zip_path.unlink()

    # Keep Unix permissions and explicit UTF-8 filenames, without Finder metadata.
    with zipfile.ZipFile(zip_path, "x", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
        for path in sorted(app.rglob("*")):
            if path.is_symlink() or path.name == ".DS_Store":
                raise ValueError(f"Unexpected bundle entry: {path.name}")
            archive.write(path, path.relative_to(app.parent))
        archive.write(Path(__file__).resolve().parents[1] / "安装说明.pdf", "安装说明.pdf")
    digest = sha256_file(zip_path)
    sha_path.write_text(f"{digest}  {zip_name}\n", encoding="utf-8")

    print(f"version: {short_version} ({build_version})")
    print(f"arch:    {arch}")
    print(f"archive: {zip_path}")
    print(f"sha256:  {sha_path}")
    print(f"digest:  {digest}")
    print()
    if args.local:
        return
    print("发布到 GitHub Releases 参考命令：")
    print(
        f'gh release create "{tag}" "{zip_path}" "{sha_path}" '
        f'--repo "{args.repo}" --title "七巧 {short_version} ({build_version})" --draft'
    )


if __name__ == "__main__":
    main()
