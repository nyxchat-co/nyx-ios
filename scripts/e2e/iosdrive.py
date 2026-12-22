#!/usr/bin/env python3
"""Mac side of the iOS device driver (NyxUITests/DeviceDriver.swift).

  iosdrive.py serve --udid SERIAL --port N  the server for a phone on the cable
  iosdrive.py serve --host 127.0.0.1 --port N   the server for a simulator
  iosdrive.py tree                          one command, its JSON result on stdout
  iosdrive.py tap --label "Send"

The XCUITest on the phone listens on a TCP port. For a phone the server reaches it through
usbmuxd (/var/run/usbmuxd): it asks for the device by serial number and connects to the port,
which on the phone is a loopback connection, so no Local Network permission is involved. A
simulator is a plain TCP connection to 127.0.0.1. Each command is one connection: a framed (4-byte
big-endian length) JSON envelope out, one back.

The token never travels. A request carries a timestamp, a nonce and an HMAC-SHA256 of method
`CMD`, path `/`, timestamp, nonce and body, keyed by the token; the answer carries an HMAC over
the request's nonce, a status, its timestamp and its body, which the server checks (30 s skew) so
a forged or replayed answer is refused. The phone applies the same rules to requests and refuses a
nonce it has seen. The CLI talks to the running server through a unix socket. The log lists
command names and whether they worked, never what was typed or the token.

Standard library only; run it as `python3 -I scripts/e2e/iosdrive.py ...`.
"""

import argparse
import base64
import hashlib
import hmac
import json
import os
import plistlib
import secrets
import socket
import socketserver
import struct
import sys
import tempfile
import threading
import time

MAX_SKEW = 30
DEFAULT_WAIT = 120
USBMUXD = "/var/run/usbmuxd"
MAX_FRAME = 256 << 20


def socket_path():
    return os.environ.get(
        "IOSDRIVE_SOCK", os.path.join(tempfile.gettempdir(), f"iosdrive-{os.getuid()}.sock")
    )


def body_hash(body):
    return hashlib.sha256(body).hexdigest()


def sign(token, *parts):
    message = "\n".join(parts).encode()
    return hmac.new(token.encode(), message, hashlib.sha256).hexdigest()


def request_signature(token, method, path, timestamp, nonce, body):
    return sign(token, "REQ", method, path, timestamp, nonce, body_hash(body))


def response_signature(token, nonce, status, timestamp, body):
    return sign(token, "RES", nonce, str(status), timestamp, body_hash(body))


def verify_response(token, nonce, envelope, now=None):
    """The body of a phone's answer to the request with `nonce`, None unless it is signed with the
    token for that request and recent."""
    now = time.time() if now is None else now
    try:
        timestamp = envelope["ts"]
        body = envelope["body"].encode()
        if abs(now - float(timestamp)) > MAX_SKEW:
            return None
        expected = response_signature(token, nonce, 200, timestamp, body)
        if not hmac.compare_digest(envelope["sig"].encode(), expected.encode()):
            return None
    except (KeyError, ValueError, AttributeError):
        return None
    return body


def frame(data):
    return struct.pack(">I", len(data)) + data


def read_exactly(sock, count):
    data = b""
    while len(data) < count:
        chunk = sock.recv(min(count - len(data), 1 << 20))
        if not chunk:
            raise ConnectionError("the phone closed the connection")
        data += chunk
    return data


def read_frame(sock):
    (length,) = struct.unpack(">I", read_exactly(sock, 4))
    if length > MAX_FRAME:
        raise ConnectionError("frame too large")
    return read_exactly(sock, length)


def usbmux_packet(message, tag):
    """A usbmuxd plist message: 16-byte little-endian header (length, version 1, type 8, tag)."""
    payload = plistlib.dumps(message)
    return struct.pack("<IIII", 16 + len(payload), 1, 8, tag) + payload


def usbmux_read(sock):
    length, _version, _kind, _tag = struct.unpack("<IIII", read_exactly(sock, 16))
    return plistlib.loads(read_exactly(sock, length - 16))


def usbmux_request(sock, message):
    message = dict(message, ClientVersionString="iosdrive", ProgName="iosdrive")
    sock.sendall(usbmux_packet(message, 1))
    return usbmux_read(sock)


def usbmux_port(port):
    """usbmuxd takes the port as a big-endian 16-bit number read as host order, a byte swap."""
    return ((port & 0xFF) << 8) | (port >> 8)


def usbmux_connect(serial, port):
    """A socket that is the raw TCP stream to `port` on the phone with this serial number."""
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.connect(USBMUXD)
    devices = usbmux_request(sock, {"MessageType": "ListDevices"}).get("DeviceList", [])
    mine = [d["Properties"] for d in devices if d["Properties"].get("SerialNumber") == serial]
    if not mine:
        sock.close()
        raise ConnectionError(f"phone {serial} is not on the cable")
    mine.sort(key=lambda p: p.get("ConnectionType") != "USB")
    sock.close()

    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.connect(USBMUXD)
    reply = usbmux_request(
        sock,
        {
            "MessageType": "Connect",
            "DeviceID": mine[0]["DeviceID"],
            "PortNumber": usbmux_port(port),
        },
    )
    if reply.get("Number") != 0:
        sock.close()
        raise ConnectionError(f"the phone refused port {port} (usbmuxd result {reply.get('Number')})")
    return sock


class Phone:
    """Where the driver listens, and the one command that is on its way at a time."""

    def __init__(self, token, port, serial=None, host=None):
        self.token = token
        self.port = port
        self.serial = serial
        self.host = host
        self.lock = threading.Lock()

    def connect(self, timeout):
        if self.serial:
            sock = usbmux_connect(self.serial, self.port)
        else:
            sock = socket.create_connection((self.host, self.port), timeout=10)
        sock.settimeout(timeout)
        return sock

    def send(self, name, args, timeout):
        body = json.dumps({"cmd": name, "args": args}).encode()
        timestamp = str(int(time.time()))
        nonce = secrets.token_hex(16)
        envelope = {
            "ts": timestamp,
            "nonce": nonce,
            "sig": request_signature(self.token, "CMD", "/", timestamp, nonce, body),
            "body": body.decode(),
        }
        with self.lock:
            try:
                sock = self.connect(timeout + 5)
            except OSError as error:
                return {"ok": False, "error": f"cannot reach the phone: {error}"}
            with sock:
                try:
                    sock.sendall(frame(json.dumps(envelope).encode()))
                    answer = json.loads(read_frame(sock))
                except (OSError, ValueError) as error:
                    return {"ok": False, "error": f"no answer from the phone: {error}"}
        reply = verify_response(self.token, nonce, answer)
        if reply is None:
            return {"ok": False, "error": "the phone's answer is not signed with the token"}
        return json.loads(reply)


def log(message):
    print(time.strftime("%H:%M:%S"), message, file=sys.stderr, flush=True)


def control_handler(phone):
    class Handler(socketserver.StreamRequestHandler):
        def handle(self):
            try:
                request = json.loads(self.rfile.readline())
            except ValueError:
                return
            if request.get("op") == "status":
                result = phone.send("ping", {}, 5)
            else:
                name = request["cmd"]
                result = phone.send(name, request.get("args", {}), request.get("timeout", DEFAULT_WAIT))
                log(f"{name} -> {'ok' if result.get('ok') else 'failed'}")
            self.wfile.write(json.dumps(result).encode() + b"\n")

    return Handler


class UnixServer(socketserver.ThreadingMixIn, socketserver.UnixStreamServer):
    daemon_threads = True


def serve(serial, host, port):
    token = os.environ.get("IOSDRIVE_TOKEN", "")
    if len(token) < 16:
        sys.exit("IOSDRIVE_TOKEN must hold a random token of at least 16 characters")
    if bool(serial) == bool(host):
        sys.exit("give --udid (a phone on the cable) or --host (a simulator)")
    phone = Phone(token, port, serial=serial, host=host)
    path = socket_path()
    if os.path.exists(path):
        os.unlink(path)
    old_umask = os.umask(0o177)
    control = UnixServer(path, control_handler(phone))
    os.umask(old_umask)
    log(f"driving {serial or host}:{port}, control socket {path}")
    try:
        control.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        control.server_close()
        if os.path.exists(path):
            os.unlink(path)


def ask(request, wait):
    client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    client.settimeout(wait + 15)
    try:
        client.connect(socket_path())
    except OSError:
        sys.exit(f"no driver server at {socket_path()}; start scripts/e2e/ios-driver-start.sh")
    client.sendall(json.dumps(request).encode() + b"\n")
    data = b""
    while not data.endswith(b"\n"):
        chunk = client.recv(1 << 20)
        if not chunk:
            break
        data += chunk
    return json.loads(data)


def target_options(parser):
    parser.add_argument("--id", help="accessibility identifier")
    parser.add_argument("--label", help="exact label")
    parser.add_argument("--contains", help="label contains this text, case-insensitive")
    parser.add_argument("--type", help="element type, e.g. button, textfield")
    parser.add_argument("--index", type=int, help="which match, from 0")
    parser.add_argument("--timeout", type=float, help="seconds to wait for the element")


def build_parser():
    parser = argparse.ArgumentParser(prog="iosdrive")
    parser.add_argument("--wait", type=float, default=DEFAULT_WAIT, help="seconds for the result")
    sub = parser.add_subparsers(dest="command", required=True)

    server = sub.add_parser("serve", help="run the server")
    server.add_argument("--udid", help="serial number of the phone on the cable")
    server.add_argument("--host", help="127.0.0.1 for a simulator")
    server.add_argument("--port", type=int, required=True)

    sub.add_parser("status", help="whether the phone answers")
    sub.add_parser("tree", help="the accessibility hierarchy")

    tap = sub.add_parser("tap")
    target_options(tap)
    tap.add_argument("--x", type=float)
    tap.add_argument("--y", type=float)

    long_press = sub.add_parser("longPress")
    target_options(long_press)
    long_press.add_argument("--x", type=float)
    long_press.add_argument("--y", type=float)
    long_press.add_argument("--duration", type=float, help="seconds, 1 by default")

    typed = sub.add_parser("type", help="type into the focused element (or tap the target first)")
    target_options(typed)
    typed.add_argument("text")

    swipe = sub.add_parser("swipe")
    target_options(swipe)
    swipe.add_argument("direction", choices=["up", "down", "left", "right"])

    scroll = sub.add_parser("scroll", help="swipe until the element is on screen")
    target_options(scroll)
    scroll.add_argument("--direction", choices=["up", "down", "left", "right"])
    scroll.add_argument("--max", type=int, help="most swipes, 10 by default")
    scroll.add_argument("--container", help="identifier of the element to swipe")

    wait = sub.add_parser("wait", help="wait for an element to appear (or --gone)")
    target_options(wait)
    wait.add_argument("--gone", action="store_true")

    sub.add_parser("captured", help="whether the system records or mirrors the screen")
    sub.add_parser("back")
    sub.add_parser("activate")
    sub.add_parser("terminate")
    launch = sub.add_parser("launch", help="(re)launch the app; its state is lost")
    launch.add_argument("--arguments", nargs="*", help="launch arguments")
    sub.add_parser("home")

    alert = sub.add_parser("alert", help="list system alerts, or tap --button")
    alert.add_argument("--button")
    alert.add_argument("--timeout", type=float)

    shot = sub.add_parser("screenshot")
    shot.add_argument("--out", help="PNG path, ios-screenshot.png in the temp folder by default")

    sub.add_parser("quit", help="end the test on the phone")
    return parser


def main():
    options = build_parser().parse_args()
    if options.command == "serve":
        return serve(options.udid, options.host, options.port)
    if options.command == "status":
        print(json.dumps(ask({"op": "status"}, 5)))
        return 0
    skip = {"command", "wait", "out"}
    args = {k: v for k, v in vars(options).items() if k not in skip and v is not None}
    result = ask({"cmd": options.command, "args": args, "timeout": options.wait}, options.wait)
    if options.command == "screenshot" and result.get("png"):
        out = options.out or os.path.join(tempfile.gettempdir(), "ios-screenshot.png")
        with open(out, "wb") as handle:
            handle.write(base64.b64decode(result.pop("png")))
        result["path"] = out
    if options.command == "tree" and result.get("ok"):
        print(result["tree"])
        return 0
    print(json.dumps(result, ensure_ascii=False))
    return 0 if result.get("ok") else 1


if __name__ == "__main__":
    sys.exit(main())
