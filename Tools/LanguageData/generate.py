#!/usr/bin/env python3
"""Rebuild the two offline lexicons from pinned, checksummed wordfreq data."""

import argparse
import gzip
import hashlib
import re
import struct
from pathlib import Path
from urllib.request import urlopen

try:
    import msgpack
except ImportError:
    from pip._vendor import msgpack  # Also works with the macOS Command Line Tools.

ROOT = Path(__file__).resolve().parents[2]
REVISION = "912caf64b657478d1dff1138efdc078947d54bb1"
BASE_URL = f"https://raw.githubusercontent.com/rspeer/wordfreq/{REVISION}/wordfreq/data"
LANGUAGES = {
    "en": ("English", "[a-z]+", 28001, "f94a80cba6a3857b260d0666b5432bb7ea9b85315574dee9c306e87f61298247"),
    "ru": ("Russian", "[а-яё]+", 59533, "ddb45281a609f8c5c4bf3ece7b045c540f76fe36bb438a108e2a45c6f593a078"),
}


def build(code, source_dir):
    name, alphabet, count, checksum = LANGUAGES[code]
    filename = f"small_{code}.msgpack.gz"
    if source_dir:
        raw = (source_dir / filename).read_bytes()
    else:
        with urlopen(f"{BASE_URL}/{filename}", timeout=30) as response:
            raw = response.read()
    if hashlib.sha256(raw).hexdigest() != checksum:
        raise ValueError(f"{filename} failed the SHA-256 check")
    header, *buckets = msgpack.unpackb(gzip.decompress(raw), raw=False)
    if header != {"format": "cB", "version": 1}:
        raise ValueError(f"Unknown wordfreq encoding in {filename}")

    credits = (ROOT / "THIRD_PARTY_NOTICES.md").read_bytes()
    data = bytearray(struct.pack("<I", len(credits)) + credits)
    matches = re.compile(alphabet).fullmatch
    written = 0
    for index, words in enumerate(buckets):
        for word in words:
            if matches(word):
                utf8 = word.encode("utf-8")
                # The bucket index is the negative log10 probability times 100.
                data.extend(struct.pack("<BH", len(utf8), 900 - index))
                data.extend(utf8)
                written += 1
    if written != count:
        raise ValueError(f"Expected {count} words in {filename}, got {written}")
    return name, data


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-dir", type=Path, help="read both .msgpack.gz files offline")
    parser.add_argument("--check", action="store_true", help="compare against checked-in resources")
    args = parser.parse_args()
    out = ROOT / "Sources" / "LayoutCore" / "Resources"
    for code in LANGUAGES:
        name, data = build(code, args.source_dir)
        path = out / f"{name}.lexicon"
        if args.check:
            if path.read_bytes() != data:
                raise SystemExit(f"{path} differs from regenerated data")
        else:
            out.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
        print(f"{path.name}  {len(data):,} bytes")


if __name__ == "__main__":
    main()
