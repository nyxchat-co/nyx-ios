import importlib.util
import os
import plistlib
import struct
import unittest

spec = importlib.util.spec_from_file_location(
    "iosdrive", os.path.join(os.path.dirname(os.path.abspath(__file__)), "iosdrive.py")
)
iosdrive = importlib.util.module_from_spec(spec)
spec.loader.exec_module(iosdrive)

TOKEN = "t" * 48
NOW = 1_000_000.0


def answer(body=b'{"ok":true}', nonce="n1", ts=NOW, token=TOKEN):
    stamp = str(int(ts))
    return {
        "ts": stamp,
        "sig": iosdrive.response_signature(token, nonce, 200, stamp, body),
        "body": body.decode(),
    }


class SignatureTests(unittest.TestCase):
    def verify(self, envelope, nonce="n1"):
        return iosdrive.verify_response(TOKEN, nonce, envelope, now=NOW)

    def test_valid_answer_is_accepted(self):
        self.assertEqual(self.verify(answer()), b'{"ok":true}')

    def test_stale_answer_is_rejected(self):
        self.assertIsNone(self.verify(answer(ts=NOW - 31)))
        self.assertIsNone(self.verify(answer(ts=NOW + 31)))

    def test_answer_to_another_request_is_rejected(self):
        self.assertIsNone(self.verify(answer(nonce="n0")))

    def test_tampered_answer_is_rejected(self):
        self.assertIsNone(self.verify(dict(answer(), body='{"ok":false}')))
        self.assertIsNone(self.verify({"ts": "1"}))

    def test_wrong_token_is_rejected(self):
        self.assertIsNone(self.verify(answer(token="x" * 48)))

    def test_request_signature_binds_every_part(self):
        sign = iosdrive.request_signature
        good = sign(TOKEN, "CMD", "/", "5", "n1", b"{}")
        for other in (
            sign(TOKEN, "GET", "/", "5", "n1", b"{}"),
            sign(TOKEN, "CMD", "/x", "5", "n1", b"{}"),
            sign(TOKEN, "CMD", "/", "6", "n1", b"{}"),
            sign(TOKEN, "CMD", "/", "5", "n2", b"{}"),
            sign(TOKEN, "CMD", "/", "5", "n1", b"{ }"),
        ):
            self.assertNotEqual(good, other)


class FramingTests(unittest.TestCase):
    def test_usbmux_packet_header_and_payload(self):
        message = {"MessageType": "Connect", "DeviceID": 7, "PortNumber": iosdrive.usbmux_port(8765)}
        packet = iosdrive.usbmux_packet(message, 3)
        length, version, kind, tag = struct.unpack("<IIII", packet[:16])
        self.assertEqual((length, version, kind, tag), (len(packet), 1, 8, 3))
        self.assertEqual(plistlib.loads(packet[16:]), message)

    def test_usbmux_port_is_byte_swapped(self):
        self.assertEqual(iosdrive.usbmux_port(8765), 0x3D22)
        self.assertEqual(iosdrive.usbmux_port(0x1234), 0x3412)

    def test_frame_is_length_prefixed_big_endian(self):
        self.assertEqual(iosdrive.frame(b"abc"), b"\x00\x00\x00\x03abc")


if __name__ == "__main__":
    unittest.main()
