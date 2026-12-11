"""Package a signed Stick S3 application image for Charm Link."""
import argparse
from pathlib import Path
import struct
import subprocess

DOMAIN = b"Stick S3 Charm firmware v1"
SLOT_BYTES = 0x330000


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("image", type=Path)
    parser.add_argument("version", help="Firmware version from the build, e.g. 1.4.1")
    parser.add_argument("signing_key", type=Path, help="Private P-256 PEM key")
    parser.add_argument("output", type=Path)
    args = parser.parse_args()

    parts = args.version.split(".")
    if len(parts) != 3 or any(not part.isascii() or not part.isdecimal() for part in parts):
        parser.error("Version must have three numeric components.")
    version = tuple(map(int, parts))
    if any(part > 255 for part in version):
        parser.error("Version components must fit in one byte.")

    image = args.image.read_bytes()
    if not image.startswith(b"\xe9") or len(image) > SLOT_BYTES:
        parser.error("Use a PlatformIO application image that fits the 0x330000-byte OTA slot.")

    key_info = subprocess.check_output(
        ["openssl", "pkey", "-in", str(args.signing_key), "-text_pub", "-noout"]
    )
    if b"ASN1 OID: prime256v1" not in key_info:
        parser.error("Use a P-256 signing key.")

    metadata = struct.pack("<I3B", len(image), *version)
    signature = subprocess.check_output(
        ["openssl", "dgst", "-sha256", "-sign", str(args.signing_key)],
        input=DOMAIN + metadata + image,
    )
    with args.output.open("xb") as output:
        output.write(metadata + image + signature)


if __name__ == "__main__":
    main()
