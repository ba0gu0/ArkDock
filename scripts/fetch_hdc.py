"""Extract hdc, the matching libusb and accompanying notices from pinned SDK archives."""

import hashlib
import os
import platform
import shutil
import subprocess
import sys
import tarfile
import tempfile
import zipfile
from pathlib import Path

DIGESTS = {
    "mac-arm64.zip": (
        "6d47943fae4920bf16c00a080c4c3d8147a19e5996a23aaf3d9ef18d923671f3",
        "a2ebc63751289851939f95caed5e4e91fb08e6972a1d76f5b0cd68ee20b065df",
    ),
    "mac-amd64.zip": (
        "92d66772d2f359d9dd85ead4f3a1a50e572b1bb06e01fea26fb1f2daba20a01f",
        "45521a0aef8d764bda76730fedbaf2410d2590d2438428aee29b1be0a91e22d6",
    ),
    "windows-amd64.zip": (
        "c396892b1bd24768a3be695e864eb9da15f0b134416f3a6fb785fb05bb315504",
        "a1770d600d9e1905787a52dd32b24297e6f1a3bdb873ecc3885dc3c62e3967ef",
    ),
    "linux-amd64.tar.gz": (
        "55a490dcdea26ad51a6cc2522bd4ab1bde6bac0bfcea61bf3f010e0368ae3806",
        "d815f5a154ffe989dc260bf6fdb4a0c26e701a81402a242834f8f3b0fa0a85f0",
    ),
}


def download(folder: Path, target: str) -> Path:
    archive = folder / f"ohos-sdk-{target}"
    with archive.open("wb") as output:
        for suffix, digest in zip(("aa", "ab"), DIGESTS[target], strict=True):
            part = folder / f"{archive.name}.{suffix}"
            subprocess.run(
                ["gh", "release", "download", "26.0.1.450", "-R", "ErBWs/ohos-sdk",
                 "-p", part.name, "-D", str(folder)],
                check=True,
            )
            with part.open("rb") as source:
                if hashlib.file_digest(source, "sha256").hexdigest() != digest:
                    raise ValueError(f"Unexpected checksum for {part.name}")
                source.seek(0)
                shutil.copyfileobj(source, output)
            part.unlink()
    return archive


def extract(archive: Path, tools: Path) -> None:
    prefix = "command-line-tools/sdk/default/openharmony/toolchains/"
    names = ["hdc.exe" if sys.platform == "win32" else "hdc", "NOTICE.txt"]
    library = {"win32": "libusb_shared.dll", "darwin": "libusb_shared.dylib"}
    names.append(library.get(sys.platform, "libusb_shared.so"))
    tools.mkdir(parents=True, exist_ok=True)
    if archive.suffix == ".zip":
        with zipfile.ZipFile(archive) as package:
            available = {item.removeprefix("./"): item for item in package.namelist()}
            for name in names:
                if prefix + name not in available:
                    print([p for p in available if p.startswith(prefix) and "usb" in p])
                    raise FileNotFoundError(name)
                (tools / name).write_bytes(package.read(available[prefix + name]))
    else:
        with tarfile.open(archive, "r|gz") as package:
            for member in package:
                if member.name.removeprefix("./") in {prefix + name for name in names}:
                    (tools / Path(member.name).name).write_bytes(package.extractfile(member).read())
    for name in names:
        if not (tools / name).is_file():
            raise FileNotFoundError(name)


mac = "mac-arm64.zip" if platform.machine() == "arm64" else "mac-amd64.zip"
target = {"win32": "windows-amd64.zip", "darwin": mac, "linux": "linux-amd64.tar.gz"}[sys.platform]
with tempfile.TemporaryDirectory() as directory:
    sdk = Path(os.environ["RUNNER_TEMP"]) / "hdc-sdk"
    extract(download(Path(directory), target), sdk / "default/openharmony/toolchains")
    with Path(os.environ["GITHUB_ENV"]).open("a", encoding="utf-8") as env:
        print(f"HOS_SDK_HOME={sdk}", file=env)
