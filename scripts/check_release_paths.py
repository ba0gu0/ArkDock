"""Fail the build on embedded developer home directories, without logging private values."""

import re
import sys
from pathlib import Path
from zipfile import ZipFile

HOME = re.compile(rb"(?:/Users/|[A-Za-z]:[\\/]Users[\\/])[^/\\\0\s]{1,80}[/\\]", re.I)

# Upstream prebuilt Cangjie runtime shipped inside @cangjie-tpc/* OHPM bytecode HARs
# (transitive dependency of @luvi/lv-markdown-in) embeds its vendor build path.
UPSTREAM_PREBUILT_ALLOWLIST: dict[str, tuple[bytes, ...]] = {
    "libs/arm64-v8a/runtime/libcjscope.so": (b"/Users/niyanxiang/",),
}


def check(content: bytes, label: str) -> None:
    for data in (content, content.replace(b"\0", b"")):
        # SDK vendors and hosted runners compile under these generic accounts.
        scrubbed = data.replace(b"/Users/sdk/", b"").replace(b"/Users/runner/", b"")
        scrubbed = scrubbed.replace(b"C:\\Users\\runneradmin\\", b"")
        for allowed in UPSTREAM_PREBUILT_ALLOWLIST.get(label, ()):
            scrubbed = scrubbed.replace(allowed, b"")
        if HOME.search(scrubbed):
            raise SystemExit(f"Developer home directory detected in {label}")


def inspect(path: Path) -> None:
    if not path.is_file():
        raise SystemExit(f"Missing release component {path.name}")
    if path.suffix == ".hap":
        with ZipFile(path) as package:
            for member in package.namelist():
                check(package.read(member), member)
        return
    check(path.read_bytes(), path.name)


for argument in sys.argv[1:]:
    inspect(Path(argument))
