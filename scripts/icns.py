"""Assemble macOS PNG icon representations without a WindowServer dependency."""

import struct
import sys
from pathlib import Path

source, target = map(Path, sys.argv[1:])
sizes = {
    "icp4": "16x16",
    "icp5": "32x32",
    "icp6": "32x32@2x",
    "ic07": "128x128",
    "ic08": "256x256",
    "ic09": "512x512",
    "ic10": "512x512@2x",
}


def chunk(kind, data):
    return kind.encode("ascii") + struct.pack(">I", len(data) + 8) + data


target.write_bytes(
    chunk(
        "icns",
        b"".join(
            chunk(k, (source / ("icon_" + v + ".png")).read_bytes())
            for k, v in sizes.items()
        ),
    )
)
