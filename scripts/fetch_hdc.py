"""Maintainer tool: sync pinned OpenHarmony official hdc + libusb binaries into desktop/src-tauri/vendor/hdc.

Normal developers and CI do NOT need to run this script: all supported desktop targets
are committed directly under desktop/src-tauri/vendor/hdc/ and staged automatically by
desktop/src-tauri/build.rs at compile time.
"""

import argparse
import hashlib
import os
import shutil
import subprocess
import tarfile
import tempfile
import urllib.request
import zipfile
from pathlib import Path

OHOS_RELEASE = "6.1-Release"
OHOS_BASE_URL = f"https://repo.huaweicloud.com/openharmony/os/{OHOS_RELEASE}"

LIBUSB_REV = "6e543579590eb9afe94b4e893d6f9afbb77a6808"
LIBUSB_ARCHIVE = "libusb-1.0.28.tar.gz"
LIBUSB_SHA256 = "defe284ce4dd8cd2120674f9dd55de8473f1a3c26c3ebd7295cb840af6db524a"
LIBUSB_URL = f"https://github.com/openharmony/third_party_libusb/archive/{LIBUSB_REV}.tar.gz"

# Official Huawei Cloud OpenHarmony 6.1-Release SDK archives with pinned SHA-256 digests.
ARCHIVES = {
    "L2-SDK-MAC-M1-PUBLIC.tar.gz": {
        "sha256": "7d54a52d1b3835548347d042ef5d8d21ef97e3043c8e5f48005745817c000cc3",
        "targets": {
            "aarch64-apple-darwin": ("darwin", "hdc", "libusb_shared.dylib"),
        },
    },
    "ohos-sdk-mac-public.tar.gz": {
        "sha256": "71176812af5b891a5ee690584b55a8dd9fc3d57ba52d837206a31445d13eaf80",
        "targets": {
            "x86_64-apple-darwin": ("darwin", "hdc", "libusb_shared.dylib"),
        },
    },
    "ohos-sdk-windows_linux-public.tar.gz": {
        "sha256": "b833b75a64ee46bbd7880921abbb49b733ec5c8171b6684c9b524d57f624cee0",
        "targets": {
            "x86_64-pc-windows-msvc": ("windows", "hdc.exe", "libusb_shared.dll"),
            "x86_64-unknown-linux-gnu": ("linux", "hdc", "libusb_shared.so"),
        },
    },
}

ALL_TARGETS = [
    "aarch64-apple-darwin",
    "x86_64-apple-darwin",
    "x86_64-pc-windows-msvc",
    "x86_64-unknown-linux-gnu",
]


def sha256_file(path: Path) -> str:
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def download_verified(url: str, dst: Path, expected_sha256: str) -> None:
    if dst.is_file() and sha256_file(dst) == expected_sha256:
        print(f"[fetch_hdc] Reusing verified {dst.name}", flush=True)
        return
    print(f"[fetch_hdc] Downloading {url} ...", flush=True)
    subprocess.run(
        ["curl", "-fL", "--retry", "4", "--retry-delay", "3", "-o", str(dst), url],
        check=True,
    )
    actual = sha256_file(dst)
    if actual != expected_sha256:
        dst.unlink(missing_ok=True)
        raise ValueError(f"Checksum mismatch for {dst.name}: {actual} != {expected_sha256}")
    print(f"[fetch_hdc] Verified SHA-256 for {dst.name}", flush=True)


def extract_from_toolchains_zip(zip_path: Path, out_dir: Path, exe: str, lib: str) -> None:
    wanted = {exe, lib, "NOTICE.txt"}
    out_dir.mkdir(parents=True, exist_ok=True)
    found: set[str] = set()
    with zipfile.ZipFile(zip_path) as zf:
        for member in zf.namelist():
            norm = member.lstrip("./")
            base = Path(norm).name
            if base in wanted and ("toolchains/" in norm or norm == base):
                (out_dir / base).write_bytes(zf.read(member))
                found.add(base)
    missing = wanted - found
    if missing:
        raise FileNotFoundError(f"Missing {sorted(missing)} in {zip_path.name}")
    if not exe.endswith(".exe"):
        os.chmod(out_dir / exe, 0o755)


def process_archive(
    archive_path: Path,
    targets_spec: dict[str, tuple[str, str, str]],
    selected: set[str],
    vendor_root: Path,
    tmp_dir: Path,
) -> None:
    wanted_platforms = {
        spec[0]: (triple, spec[1], spec[2])
        for triple, spec in targets_spec.items()
        if triple in selected
    }
    if not wanted_platforms:
        return
    extracted_zips: dict[str, Path] = {}
    with tarfile.open(archive_path, "r:gz") as tf:
        for member in tf:
            norm = member.name.lstrip("./")
            base = Path(norm).name
            if not (base.startswith("toolchains-") and base.endswith(".zip")):
                continue
            for plat in list(wanted_platforms.keys()):
                if f"/{plat}/" in f"/{norm}" or f"-{plat}-" in base:
                    fobj = tf.extractfile(member)
                    if fobj is None:
                        continue
                    zpath = tmp_dir / f"{plat}-{base}"
                    with zpath.open("wb") as out:
                        shutil.copyfileobj(fobj, out)
                    extracted_zips[plat] = zpath
                    print(f"[fetch_hdc] Extracted {norm} ({zpath.stat().st_size // 1024} KB)", flush=True)
                    break
            if len(extracted_zips) == len(wanted_platforms):
                break

    for plat, (triple, exe, lib) in wanted_platforms.items():
        if plat not in extracted_zips:
            raise FileNotFoundError(f"Could not find toolchains zip for {plat} in {archive_path.name}")
        extract_from_toolchains_zip(extracted_zips[plat], vendor_root / triple, exe, lib)
        extracted_zips[plat].unlink(missing_ok=True)
        print(f"[fetch_hdc] Installed {triple} ({exe}, {lib})", flush=True)


def ensure_libusb_common(root: Path, common_dir: Path) -> None:
    common_dir.mkdir(parents=True, exist_ok=True)
    dst_tar = common_dir / LIBUSB_ARCHIVE
    local_existing = root / "desktop/src-tauri/resources/hdc-runtime" / LIBUSB_ARCHIVE
    if dst_tar.is_file() and sha256_file(dst_tar) == LIBUSB_SHA256:
        pass
    elif local_existing.is_file() and sha256_file(local_existing) == LIBUSB_SHA256:
        shutil.copy2(local_existing, dst_tar)
    else:
        urllib.request.urlretrieve(LIBUSB_URL, dst_tar)
        actual = sha256_file(dst_tar)
        if actual != LIBUSB_SHA256:
            dst_tar.unlink(missing_ok=True)
            raise ValueError(f"libusb checksum mismatch: {actual} != {LIBUSB_SHA256}")

    with tarfile.open(dst_tar, "r:gz") as tf:
        copying = tf.extractfile(f"third_party_libusb-{LIBUSB_REV}/COPYING")
        if copying is None:
            raise FileNotFoundError("COPYING missing from libusb archive")
        (common_dir / "libusb-LICENSE.txt").write_bytes(copying.read())


def write_sha256sums(vendor_root: Path) -> None:
    lines: list[str] = [
        f"# OpenHarmony {OHOS_RELEASE} bundled hdc + libusb-1.0.28 checksums",
    ]
    for file_path in sorted(vendor_root.rglob("*")):
        if file_path.is_file() and file_path.name != "SHA256SUMS":
            rel = file_path.relative_to(vendor_root).as_posix()
            lines.append(f"{sha256_file(file_path)}  {rel}")
    (vendor_root / "SHA256SUMS").write_text("\n".join(lines) + "\n", encoding="utf-8")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--target",
        action="append",
        choices=ALL_TARGETS,
        help="Specific target triple(s) to sync (default: all 4 desktop targets)",
    )
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parent.parent
    vendor_root = repo_root / "desktop/src-tauri/vendor/hdc"
    common_dir = vendor_root / "common"
    selected = set(args.target or ALL_TARGETS)

    ensure_libusb_common(repo_root, common_dir)

    with tempfile.TemporaryDirectory(prefix="arkdock-hdc-sync-") as tmp:
        tmp_dir = Path(tmp)
        for archive_name, meta in ARCHIVES.items():
            if not (set(meta["targets"].keys()) & selected):
                continue
            archive_path = tmp_dir / archive_name
            download_verified(f"{OHOS_BASE_URL}/{archive_name}", archive_path, meta["sha256"])
            process_archive(archive_path, meta["targets"], selected, vendor_root, tmp_dir)
            archive_path.unlink(missing_ok=True)

    notice_files = [vendor_root / t / "NOTICE.txt" for t in ALL_TARGETS if (vendor_root / t / "NOTICE.txt").is_file()]
    if len(notice_files) == len(ALL_TARGETS):
        hashes = {sha256_file(p) for p in notice_files}
        if len(hashes) == 1:
            shutil.copy2(notice_files[0], common_dir / "NOTICE.txt")
            for p in notice_files:
                p.unlink()
            print("[fetch_hdc] Deduplicated identical NOTICE.txt into common/NOTICE.txt")

    write_sha256sums(vendor_root)
    print(f"[fetch_hdc] Done. Vendor manifest written to {vendor_root / 'SHA256SUMS'}")


if __name__ == "__main__":
    main()
