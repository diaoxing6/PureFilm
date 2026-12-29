"""Convert abpy's sRGB .cube data to little-endian RGBA Float32 for CIColorCube.

Run with Python 3 only when refreshing the source tables. The generated resource
files are checked into the Xcode project. No network or Python needed at app run time.
"""
from pathlib import Path
from math import isfinite
import hashlib
import json
import struct
import sys

ROOT = Path(__file__).resolve().parent
DEST = ROOT.parent / "PureFilm" / "Profiles"
NAMES = {
    "provia": "provia", "velvia": "velvia", "astia": "astia",
    "classicChrome": "classic chrome", "proNegStd": "pro neg std",
    "proNegHi": "pro neg hi", "eterna": "eterna", "realaAce": "reala ace",
    "classicNeg": "classic neg", "nostalgicNeg": "nostalgic neg",
    "bleachBypass": "bleach bypass",
}

def parse(text):
    size = None
    packed = bytearray()
    for line_number, raw in enumerate(text.splitlines(), 1):
        t = raw.partition("#")[0].strip().split()
        if not t or t[0] == "TITLE":
            continue
        if t[0] == "LUT_3D_SIZE" and size is None and len(t) == 2:
            size = int(t[1])
            if not 2 <= size <= 128:
                raise ValueError("Unsupported cube dimension")
            continue
        if t[0] in ("DOMAIN_MIN", "DOMAIN_MAX"):
            expected = [0.0 if t[0] == "DOMAIN_MIN" else 1.0] * 3
            if list(map(float, t[1:])) != expected:
                raise ValueError("Unsupported domain")
            continue
        if size is None or len(t) != 3:
            raise ValueError(f"Invalid line {line_number}")
        rgb = tuple(map(float, t))
        if not all(isfinite(x) and 0.0 <= x <= 1.0 for x in rgb):
            raise ValueError(f"Invalid sRGB value on line {line_number}")
        # Red changes fastest in both the source files and Core Image.
        packed += struct.pack("<4f", *rgb, 1.0)
    if not size or len(packed) != size**3 * 16:
        raise ValueError("Wrong number of RGB samples")
    return size, bytes(packed)

def prepare(check):
    manifest = json.loads((ROOT / "source.json").read_text(encoding="utf-8"))
    blobs = manifest["gitBlobs"]
    if set(blobs) != {"cube lut/" + name + "_sRGB.cube" for name in NAMES.values()}:
        raise ValueError("Source manifest and profile list differ")
    if not check:
        DEST.mkdir(parents=True, exist_ok=True)
    for key, name in NAMES.items():
        source = ROOT / "Source" / (name + "_sRGB.cube")
        raw = source.read_bytes()
        header = ("blob %d\0" % len(raw)).encode("ascii")
        if hashlib.sha1(header + raw).hexdigest() != blobs["cube lut/" + source.name]:
            raise ValueError(f"Source differs from GitHub revision {manifest['revision']}: {source.name}")
        contents = raw.decode("utf-8-sig")
        if not contents.startswith("# sRGB"):
            raise ValueError("Expected an sRGB profile")
        size, pixels = parse(contents)
        if size != 32:
            raise ValueError("Review the profile dimension before refreshing this version")
        destination = DEST / (key + ".pflut")
        if check:
            if destination.read_bytes() != pixels:
                raise ValueError(f"Resource differs: {key}")
        else:
            destination.write_bytes(pixels)
        print(f"{key}  {size}³  {len(pixels)} bytes")

if __name__ == "__main__":
    prepare("--check" in sys.argv)
