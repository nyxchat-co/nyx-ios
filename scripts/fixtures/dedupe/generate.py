#!/usr/bin/env python3
"""Writes Packages/NyxCore/Tests/Fixtures/contact_dedupe_fixture.json: the vectors of contact
recognition (tag, set, blob locator and seal, merge proof, confirm proof, accept body) from the
wire contract, with the standard library and `cryptography` only. Android reproduces the same
file. Needs: python3 -m pip install cryptography."""

import base64
import hashlib
import hmac
import json
import pathlib

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

OUT = pathlib.Path(__file__).resolve().parents[3] / "Packages/NyxCore/Tests/Fixtures/contact_dedupe_fixture.json"


def b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def mac(key: bytes, *parts: bytes) -> bytes:
    return hmac.new(key, b"".join(parts), hashlib.sha256).digest()


pair = bytes(range(32))
other_pair = bytes(range(100, 132))
code_did = "did:peer:2.Ez6LSdedupe.Vz6MkCode"
nonce = "n-dedupe-1"
other_nonce = "n-dedupe-2"
did_new_self = "did:peer:2.Ez6LSnewself.Vz6MkNewSelf"
did_new_peer = "did:peer:2.Ez6LSnewpeer.Vz6MkNewPeer"


def tag(secret: bytes, did: str, n: str) -> bytes:
    return mac(secret, b"nyx-known/3", b"\0", did.encode(), b"\0", n.encode())[:6]




def fixed_fill(index: int) -> bytes:
    return hashlib.sha256(b"fill" + index.to_bytes(4, "big")).digest()[:6]


real = tag(pair, code_did, nonce)
position = 217
tags = [fixed_fill(i) for i in range(512)]
tags[position] = real
known = b"".join(tags)
assert len(known) == 3072

k = hashlib.sha256(b"nyx-known/3 locate\0" + code_did.encode() + b"\0" + nonce.encode()).digest()
blob_id = mac(k, b"id")[:16]
blob_key = mac(k, b"key")
n12 = bytes(range(12))
sealed = AESGCM(blob_key).encrypt(n12, known, blob_id)
blob = n12 + sealed
assert len(blob) == 3100
blob_text = b64(blob)
assert len(blob_text) == 4134

merge_proof = mac(pair, b"nyx-merge/1", b"\0", did_new_self.encode(), b"\0", did_new_peer.encode())

# confirm proof: the pair fingerprint is the two DID fingerprints, ordered, as the verification
# link carries them; here a fixed 16-byte stand-in names the chat
fp_stand_in = bytes(range(16))
confirm_proof = mac(nonce.encode(), b"nyx-confirm/v1", fp_stand_in, code_did.encode())

doc = {
    "pair": b64(pair),
    "other_pair": b64(other_pair),
    "code_did": code_did,
    "nonce": nonce,
    "other_nonce": other_nonce,
    "tag": b64(real),
    "other_pair_tag": b64(tag(other_pair, code_did, nonce)),
    "other_nonce_tag": b64(tag(pair, code_did, other_nonce)),
    "known_position": position,
    "known": b64(known),
    "blob_id": b64(blob_id),
    "blob_nonce": b64(n12),
    "blob": blob_text,
    "did_new_self": did_new_self,
    "did_new_peer": did_new_peer,
    "merge_proof": b64(merge_proof),
    "pair_fp_stand_in": b64(fp_stand_in),
    "confirm_proof": b64(confirm_proof),
}
OUT.write_text(json.dumps(doc, indent=2) + "\n")
print(f"wrote {OUT}")
