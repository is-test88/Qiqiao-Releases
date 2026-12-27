"""Pin the public signing identity. The private key stays in the release Mac's Keychain."""
import re
import subprocess
from pathlib import Path

IDENTITY = "7A2ADEDC154072C8668001EB75787BC9CB4BAD20"
BUNDLE = "io.github.is-test88.Qiqiao"
REQUIREMENT = f'identifier "{BUNDLE}" and certificate leaf = H"{IDENTITY}"'


def release_tag(info):
    """Use the same stable version and build as the mirrors and signed update feed."""
    version = info.get("CFBundleShortVersionString")
    build = info.get("CFBundleVersion")
    if not (isinstance(version, str) and isinstance(build, str)
            and re.fullmatch(r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}", version)
            and re.fullmatch(r"[1-9][0-9]*", build)
            and all(int(part) <= 2**53 - 1 for part in [*version.split("."), build])):
        raise ValueError("正式版本需要三段数字和正整数构建号，例如 1.1.0（351）")
    return f"v{version}+{build}"


def check_build_paths(app):
    # Also cover builds outside the home folder and archives from an earlier run.
    binary = (Path(app) / "Contents/MacOS/Qiqiao").read_bytes()
    if b"/Users/" in binary or b"/.qiqiao-build-" in binary:
        raise ValueError("发行程序仍含本机构建路径，请检查调试符号剥离设置")


def check_bundle_access(app):
    # Archives preserve POSIX permissions. The account using the installed app
    # may be different from the account which copied it into /Applications.
    root = Path(app)
    binary = root / "Contents/MacOS/Qiqiao"
    for path in (root, *root.rglob("*")):
        mode = path.lstat().st_mode
        required = 0o555 if path.is_dir() or path == binary else 0o444
        if path.is_symlink() or mode & required != required or mode & 0o022:
            raise ValueError(f"发行包权限异常 {path.relative_to(root)} {mode & 0o777:o}")


def sign(app):
    check_build_paths(app)
    subprocess.run(["/usr/bin/codesign", "--force", "--sign", IDENTITY, "--options", "runtime",
                    "--timestamp=none", app], check=True)


def verify_signature(app, local=False):
    check_build_paths(app)
    command = ["/usr/bin/codesign", "--verify", "--strict", "--all-architectures"]
    if not local:
        check_bundle_access(app)
        command.append("-R=" + REQUIREMENT)
    subprocess.run([*command, app], check=True)
    if not local:
        for arch in ("arm64", "x86_64"):
            report = subprocess.check_output(
                ["/usr/bin/codesign", "-d", "--arch", arch, "-r-", app],
                stderr=subprocess.STDOUT, text=True)
            if "designated => " + REQUIREMENT.lower() not in report.lower().splitlines():
                raise ValueError(f"Unexpected designated requirement for {arch}")
