"""A minimal Rex client that watches one block, the way a Rex app shows it.

Since 1.1.0-preview.3, Rex redraws a block that no client is watching only
about once a second. A client watches a block by streaming its data, which the
rex CLI can't do, so this speaks just enough of Rex's documented protocol
(`GET /llms.txt` on a server) to attach to a session and open that stream. What
arrives is thrown away; tests read the screen with the block's `format` method.
"""

import base64
import json
import os
import socket
import struct
import threading


class WebSocket:
    """The client side of a WebSocket over a Unix socket."""

    def __init__(self, path, resource, protocol):
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.settimeout(10)
        self.sock.connect(path)
        self.file = self.sock.makefile("rb")
        key = base64.b64encode(os.urandom(16)).decode()
        self.sock.sendall((
            f"GET {resource} HTTP/1.1\r\nHost: rex\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
            f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n"
            f"Sec-WebSocket-Protocol: {protocol}\r\n\r\n").encode())
        status = self.file.readline()
        if b" 101 " not in status:
            raise RuntimeError(f"no WebSocket at {resource}: {status!r}")
        while self.file.readline().strip():
            pass

    def _read(self, n):
        data = self.file.read(n)
        if len(data) < n:
            raise EOFError("connection closed")
        return data

    def send(self, opcode, data):
        mask = os.urandom(4)
        size = bytes([0x80 | len(data)]) if len(data) < 126 else b"\xfe" + struct.pack(">H", len(data))
        self.sock.sendall(bytes([0x80 | opcode]) + size + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(data)))

    def recv(self):
        """Returns the next whole message, answering pings on the way."""
        message = b""
        while True:
            head, size = self._read(2)
            if size == 126:
                size = struct.unpack(">H", self._read(2))[0]
            elif size == 127:
                size = struct.unpack(">Q", self._read(8))[0]
            data = self._read(size)
            opcode = head & 0x0F
            if opcode == 8:
                raise EOFError("closed by the server")
            if opcode == 9:
                self.send(10, data)
            elif opcode != 10:
                message += data
                if head & 0x80:
                    return message

    def close(self):
        try:
            self.sock.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass  # the server closed it first
        self.sock.close()


class Watcher:
    """Attaches to a session and streams one of its blocks until close()."""

    def __init__(self, server, session_id, block_id):
        path = server[len("unix://"):]
        self.sockets = []
        try:
            self.control = self._open(path, "/api/control", "rex.control.v1")
            self.control.send(1, json.dumps({
                "type": "hello", "client": {"kind": "other", "name": "rex-tailnet-tests"}}).encode())
            self._call("session.attach", {"session_id": session_id})
            stream = {"session_id": session_id, "block_id": block_id,
                      "data_ref_id": "terminal", "subprotocol": "rex.data.terminal.v1"}
            ticket = self._call("data.connect", stream)["ticket"]
            data = self._open(path, "/api/data", stream["subprotocol"])
            data.send(2, b"\x01" + base64.urlsafe_b64decode(ticket + "=="))
            answer = data.recv()
            if answer[0] != 0x81:
                raise RuntimeError(f"data connection refused: {answer!r}")
        except BaseException:
            self.close()
            raise
        # Keep reading both connections, so that neither one backs up.
        for ws in self.sockets:
            ws.sock.settimeout(None)
            threading.Thread(target=self._drain, args=(ws,), daemon=True).start()

    def _open(self, *args):
        ws = WebSocket(*args)
        self.sockets.append(ws)
        return ws

    def _call(self, method, payload):
        self.control.send(1, json.dumps({
            "type": "request", "id": method, "method": method, "payload": payload}).encode())
        while True:
            message = json.loads(self.control.recv())
            if message.get("type") == "response" and message.get("id") == method:
                if message.get("error"):
                    raise RuntimeError(f"{method} failed: {message['error']}")
                return message["payload"]

    @staticmethod
    def _drain(ws):
        try:
            while True:
                ws.recv()
        except (EOFError, OSError, ValueError):
            pass

    def close(self):
        for ws in self.sockets:
            ws.close()
