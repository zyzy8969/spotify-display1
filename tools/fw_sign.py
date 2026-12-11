"""Signed box firmware (BLE_PROTOCOL 1.44, release audit 2026-12-11).

The box installs an update only if it carries a valid signature from the owner's key and its build number is not
lower than the one it runs. Only Python's standard library and the `openssl` command are used (Git Bash and the CI
runner both have it).

What is signed (44 bytes, the "manifest"):
    b"SDFW" + build u32 LE + size u32 LE + SHA-256(firmware.bin)
ECDSA P-256 over SHA-256(manifest). The signature file the app bundles (`firmware.sig`, 68 bytes):
    build u32 LE + r (32 bytes, big-endian) + s (32 bytes, big-endian)

Commands:
    python tools/fw_sign.py genkey <private.pem>
        New key pair. Writes the private key (keep it secret: a GitHub secret and an offline backup), and the public
        key into src/fw_pubkey.h (built into the firmware) and tools/fw_pubkey.pem (used to check signatures).
    python tools/fw_sign.py sign <firmware.bin> <build> <private.pem> <out.sig>
    python tools/fw_sign.py verify <firmware.bin> <firmware.sig> [<public.pem>]
"""
import hashlib
import os
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PUB_PEM = os.path.join(ROOT, "tools", "fw_pubkey.pem")
PUB_HEADER = os.path.join(ROOT, "src", "fw_pubkey.h")
MAGIC = b"SDFW"


def openssl(*args, data=None):
    return subprocess.run(["openssl", *args], input=data, capture_output=True, check=True).stdout


def manifest(image: bytes, build: int) -> bytes:
    return MAGIC + struct.pack("<II", build, len(image)) + hashlib.sha256(image).digest()


def der_to_raw(der: bytes) -> bytes:
    """ECDSA signature DER SEQUENCE { INTEGER r, INTEGER s } -> r || s, 32 bytes each."""
    if der[0] != 0x30:
        raise ValueError("not a DER sequence")
    i = 2 if der[1] < 0x80 else 2 + (der[1] & 0x7F)
    out = b""
    for _ in range(2):
        if der[i] != 0x02:
            raise ValueError("not a DER integer")
        n = der[i + 1]
        v = der[i + 2:i + 2 + n].lstrip(b"\x00")
        if len(v) > 32:
            raise ValueError("integer too long")
        out += v.rjust(32, b"\x00")
        i += 2 + n
    return out


def raw_to_der(raw: bytes) -> bytes:
    def integer(v: bytes) -> bytes:
        v = v.lstrip(b"\x00") or b"\x00"
        if v[0] & 0x80:
            v = b"\x00" + v
        return bytes([0x02, len(v)]) + v
    body = integer(raw[:32]) + integer(raw[32:])
    return bytes([0x30, len(body)]) + body


def genkey(private_path: str) -> None:
    if os.path.exists(private_path):
        sys.exit(f"{private_path} exists: not overwriting a key")
    os.makedirs(os.path.dirname(os.path.abspath(private_path)), exist_ok=True)
    openssl("ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", private_path)
    pub_pem = openssl("ec", "-in", private_path, "-pubout")
    pub_der = openssl("ec", "-in", private_path, "-pubout", "-outform", "DER")
    point = pub_der[-65:]  # uncompressed point 04 || X || Y ends the SubjectPublicKeyInfo
    if point[0] != 0x04:
        sys.exit("unexpected public key format")
    with open(PUB_PEM, "wb") as f:
        f.write(pub_pem)
    body = ",\n".join("  " + ", ".join(f"0x{b:02X}" for b in point[i:i + 13]) for i in range(0, 65, 13))
    with open(PUB_HEADER, "w", newline="\n") as f:
        f.write("// Public key that box firmware updates must be signed with (tools/fw_sign.py, BLE_PROTOCOL 1.44).\n"
                "// ECDSA P-256, uncompressed point 04 || X || Y. Generated; the private key is never in the repo.\n"
                "#pragma once\n#include <stdint.h>\n\n"
                f"static const uint8_t FW_SIGN_PUBKEY[65] = {{\n{body}\n}};\n")
    print(f"private key: {private_path}\npublic key:  {PUB_HEADER}, {PUB_PEM}")


def sign(image_path: str, build: int, private_path: str, out_path: str) -> None:
    image = open(image_path, "rb").read()
    with tempfile.TemporaryDirectory() as d:
        m = os.path.join(d, "manifest")
        open(m, "wb").write(manifest(image, build))
        der = openssl("dgst", "-sha256", "-sign", private_path, m)
    raw = der_to_raw(der)
    open(out_path, "wb").write(struct.pack("<I", build) + raw)
    print(f"signed build {build}, {len(image)} bytes -> {out_path}")


def verify(image_path: str, sig_path: str, public_path: str = PUB_PEM) -> bool:
    image = open(image_path, "rb").read()
    sig = open(sig_path, "rb").read()
    if len(sig) != 68:
        print("bad signature file length")
        return False
    build = struct.unpack("<I", sig[:4])[0]
    with tempfile.TemporaryDirectory() as d:
        m, s = os.path.join(d, "manifest"), os.path.join(d, "sig")
        open(m, "wb").write(manifest(image, build))
        open(s, "wb").write(raw_to_der(sig[4:]))
        r = subprocess.run(["openssl", "dgst", "-sha256", "-verify", public_path, "-signature", s, m],
                           capture_output=True)
    ok = r.returncode == 0
    print(f"build {build}: {'signature OK' if ok else 'BAD SIGNATURE'}")
    return ok


if __name__ == "__main__":
    a = sys.argv[1:]
    if a[:1] == ["genkey"] and len(a) == 2:
        genkey(a[1])
    elif a[:1] == ["sign"] and len(a) == 5:
        sign(a[1], int(a[2]), a[3], a[4])
    elif a[:1] == ["verify"] and len(a) in (3, 4):
        sys.exit(0 if verify(*a[1:]) else 1)
    else:
        sys.exit(__doc__)
