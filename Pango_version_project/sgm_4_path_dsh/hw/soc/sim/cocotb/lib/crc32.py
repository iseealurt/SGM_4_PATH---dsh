"""CRC-32 used by soc_lut_loader (SOC_SPEC 9.2).

Parameters (identical to the RTL and to zlib.crc32):
  * reflected polynomial 0xEDB88320
  * initial register value 0xFFFF_FFFF
  * final XOR 0xFFFF_FFFF
  * data is processed LSB-first per byte

Usage
-----
    from crc32 import crc32
    assert crc32(b"123456789") == 0xCBF43926

The LUT loader RTL keeps the *register* value (init 0xFFFFFFFF, no final XOR)
and compares `~register` against the 32-bit little-endian header fields, which
is exactly the standard finalised CRC32 returned by :func:`crc32`:

    header_crc32 = crc32(header[0:60])            # field at header[60:64], LE
    left_crc32   = crc32(identity_lut_bytes)      # 0xC656B350 for 614400 zero bytes

Pure Python (no cocotb / zlib dependency); a 256-entry table keeps it fast
enough for the 2 x 614400-byte LUT images (~0.15 s each in CPython 3.12).
"""

from __future__ import annotations

import os
from typing import Iterable, Union

POLY = 0xEDB88320
INIT = 0xFFFFFFFF
XOROUT = 0xFFFFFFFF

__all__ = [
    "POLY", "INIT", "XOROUT",
    "crc32", "crc32_register", "crc32_update", "crc32_final",
    "crc32_file",
]


def _make_table() -> tuple[int, ...]:
    table = []
    for n in range(256):
        c = n
        for _ in range(8):
            c = ((c >> 1) ^ POLY) if (c & 1) else (c >> 1)
        table.append(c & 0xFFFFFFFF)
    return tuple(table)


_TABLE = _make_table()


def crc32_register(data: Union[bytes, bytearray, memoryview, Iterable[int]], crc: int = INIT) -> int:
    """Update the raw CRC register (no initial/final XOR applied here).

    ``crc`` is the current register value; start with :data:`INIT` (0xFFFFFFFF).
    The return value is still the un-finalised register.
    """
    c = crc & 0xFFFFFFFF
    if isinstance(data, int):
        raise TypeError("crc32 expects bytes-like data or an iterable of byte values, not int")
    if isinstance(data, (bytes, bytearray, memoryview)):
        mv = memoryview(data).cast("B")
        table = _TABLE
        for b in mv:
            c = table[(c ^ b) & 0xFF] ^ (c >> 8)
        return c & 0xFFFFFFFF
    table = _TABLE
    for b in data:
        c = table[(c ^ (int(b) & 0xFF)) & 0xFF] ^ (c >> 8)
    return c & 0xFFFFFFFF


# Alias matching the RTL function name crc32_byte-style streaming use.
crc32_update = crc32_register


def crc32_final(crc: int) -> int:
    """Apply the final XOR to a raw CRC register value."""
    return (crc ^ XOROUT) & 0xFFFFFFFF


def crc32(data: Union[bytes, bytearray, memoryview, Iterable[int]] = b"", crc: int = 0) -> int:
    """Standard CRC-32 (same result as ``zlib.crc32``).

    ``crc`` is a previously returned *finalised* CRC32 so incremental use works
    like zlib: ``crc32(b"456", crc32(b"123")) == crc32(b"123456")``.
    """
    reg = crc32_register(data, (crc ^ XOROUT) & 0xFFFFFFFF)
    return crc32_final(reg)


def crc32_file(path: str, chunk_size: int = 1 << 20) -> int:
    """CRC-32 of a file's contents (streamed)."""
    crc = 0
    with open(path, "rb") as fh:
        while True:
            chunk = fh.read(chunk_size)
            if not chunk:
                break
            crc = crc32(chunk, crc)
    return crc


if __name__ == "__main__":
    assert crc32(b"123456789") == 0xCBF43926
    print("crc32 self-test OK")
