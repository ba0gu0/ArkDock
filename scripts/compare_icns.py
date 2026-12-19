"""Compare macOS icon files independently of ICNS element ordering."""

import struct
import sys
from pathlib import Path


def elements(file: Path) -> list[bytes]:
    data = file.read_bytes()
    if len(data) < 8 or data[:4] != b"icns" or struct.unpack_from(">I", data, 4)[0] != len(data):
        raise ValueError(f"invalid ICNS header in {file}")
    offset = 8
    chunks: list[bytes] = []
    while offset < len(data):
        size = struct.unpack_from(">I", data, offset + 4)[0]
        if size < 8 or offset + size > len(data):
            raise ValueError(f"invalid ICNS element in {file} at {offset}")
        chunks.append(data[offset : offset + size])
        offset += size
    return sorted(chunks)


if __name__ == "__main__":
    try:
        sys.exit(0 if elements(Path(sys.argv[1])) == elements(Path(sys.argv[2])) else 1)
    except (OSError, ValueError, struct.error) as error:
        sys.exit(f"Cannot compare ICNS files: {error}")
