"""Checks tools/fw_sign.py with a throwaway key (CI job `firmware`; needs only `openssl`).

Signs a fake image many times (r and s of every length, so the DER <-> raw conversion meets leading zeros), checks
each verifies, and checks that a changed image, a changed build number and a changed signature all fail.
"""
import os
import random
import struct
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fw_sign  # noqa: E402

with tempfile.TemporaryDirectory() as d:
    key, pub = os.path.join(d, "k.pem"), os.path.join(d, "p.pem")
    subprocess.run(["openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", key], check=True)
    open(pub, "wb").write(fw_sign.openssl("ec", "-in", key, "-pubout"))
    img, sig = os.path.join(d, "fw.bin"), os.path.join(d, "fw.sig")
    rnd = random.Random(7)
    open(img, "wb").write(bytes(rnd.randrange(256) for _ in range(50000)))
    for i in range(40):
        fw_sign.sign(img, 1765400000 + i, key, sig)
        assert fw_sign.verify(img, sig, pub), f"round {i}: good signature refused"
        raw = open(sig, "rb").read()
        assert fw_sign.raw_to_der(raw[4:]) and fw_sign.der_to_raw(fw_sign.raw_to_der(raw[4:])) == raw[4:]
    good = open(img, "rb").read()
    open(img, "wb").write(good[:100] + bytes([good[100] ^ 1]) + good[101:])
    assert not fw_sign.verify(img, sig, pub), "changed image accepted"
    open(img, "wb").write(good)
    raw = open(sig, "rb").read()
    open(sig, "wb").write(struct.pack("<I", struct.unpack("<I", raw[:4])[0] + 1) + raw[4:])
    assert not fw_sign.verify(img, sig, pub), "changed build accepted"
    open(sig, "wb").write(raw[:-1] + bytes([raw[-1] ^ 1]))
    assert not fw_sign.verify(img, sig, pub), "changed signature accepted"
print("fw_sign: 40 signatures verified; changed image, build and signature all refused")
