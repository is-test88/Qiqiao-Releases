"""Pin the public signing identity. The private key stays in the release Mac's Keychain."""
import subprocess

IDENTITY = "7A2ADEDC154072C8668001EB75787BC9CB4BAD20"
BUNDLE = "io.github.is-test88.Qiqiao"
REQUIREMENT = f'identifier "{BUNDLE}" and certificate leaf = H"{IDENTITY}"'


def sign(app):
    subprocess.run(["/usr/bin/codesign", "--force", "--sign", IDENTITY, "--options", "runtime",
                    "--timestamp=none", app], check=True)


def verify_signature(app, local=False):
    command = ["/usr/bin/codesign", "--verify", "--strict", "--all-architectures"]
    if not local:
        command.append("-R=" + REQUIREMENT)
    subprocess.run([*command, app], check=True)
    if not local:
        for arch in ("arm64", "x86_64"):
            report = subprocess.check_output(
                ["/usr/bin/codesign", "-d", "--arch", arch, "-r-", app],
                stderr=subprocess.STDOUT, text=True)
            if "designated => " + REQUIREMENT.lower() not in report.lower().splitlines():
                raise ValueError(f"Unexpected designated requirement for {arch}")
