#!/usr/bin/env python3
"""Known-answer vector for SecureEnclavePinKey, computed without the app's code.

h = HMAC-SHA256(key = ECDH(sk, P(a)), msg = "nyx-pin-se/v1"), where P(a) is the first
0x02 || SHA-256("nyx-pin-point/v1" || a || u8(i)) that parses as a compressed P-256 point.

Needs `cryptography`. Prints the values SecureEnclavePinKeyTests embeds.
"""

import hashlib
import hmac

from cryptography.hazmat.primitives.asymmetric import ec

SCALAR = bytes(range(1, 33))
A = bytes.fromhex("9b0a9f24be07d83998f657d86a216621de37af21b9d3133fab03035e94fd58ec")

sk = ec.derive_private_key(int.from_bytes(SCALAR, "big"), ec.SECP256R1())

for i in range(64):
    candidate = b"\x02" + hashlib.sha256(b"nyx-pin-point/v1" + A + bytes([i])).digest()
    try:
        point = ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), candidate)
    except ValueError:
        continue
    break
else:
    raise SystemExit("no point")

shared = sk.exchange(ec.ECDH(), point)
h = hmac.new(shared, b"nyx-pin-se/v1", hashlib.sha256).digest()
print("scalar", SCALAR.hex())
print("a", A.hex())
print("tries", i + 1)
print("h", h.hex())
