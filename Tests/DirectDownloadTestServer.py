#!/usr/bin/env python3
"""Local-only HTTP fixture server for URLSession direct-download integration tests."""

import argparse
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

FIXTURE_SIZE = 2 * 1024 * 1024
FIXTURE_BLOCK_SIZE = 32 * 1024
FIXTURE_BLOCK = bytes((index * 31) & 0xFF for index in range(FIXTURE_BLOCK_SIZE))


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, format, *args):
        pass

    def do_GET(self):
        if self.path == "/fixture.bin":
            self._stream_fixture()
        elif self.path == "/slow.bin":
            self._stream_slow()
        elif self.path in ["/exact-limit-known.bin", "/limit-plus-one-known.bin"]:
            payload_size = 1024 if self.path == "/exact-limit-known.bin" else 1025
            payload = b"E" * payload_size
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(len(payload)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.close_connection = True
            self._write(payload)
        elif self.path in ["/exact-limit-chunked.bin", "/limit-plus-one-chunked.bin"]:
            payload_size = 1024 if self.path == "/exact-limit-chunked.bin" else 1025
            payload = b"E" * payload_size
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Transfer-Encoding", "chunked")
            self.send_header("Connection", "close")
            self.end_headers()
            self.close_connection = True
            first = payload[:512]
            second = payload[512:]
            for part in (first, second):
                try:
                    self.wfile.write(f"{len(part):X}\r\n".encode("ascii"))
                    self.wfile.write(part + b"\r\n")
                    self.wfile.flush()
                except (BrokenPipeError, ConnectionResetError, OSError):
                    return
            try:
                self.wfile.write(b"0\r\n\r\n")
                self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError, OSError):
                return
        elif self.path == "/oversized-known.bin":
            payload = b"K" * 4096
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(len(payload)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.close_connection = True
            self._write(payload)
        elif self.path == "/oversized-chunked.bin":
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Transfer-Encoding", "chunked")
            self.send_header("Connection", "close")
            self.end_headers()
            self.close_connection = True
            for _ in range(4):
                payload = b"C" * 1024
                try:
                    self.wfile.write(f"{len(payload):X}\r\n".encode("ascii"))
                    self.wfile.write(payload + b"\r\n")
                    self.wfile.flush()
                except (BrokenPipeError, ConnectionResetError, OSError):
                    return
            try:
                self.wfile.write(b"0\r\n\r\n")
                self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError, OSError):
                return
        elif self.path == "/partial.bin":
            payload = b"P" * 512
            self.send_response(206)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Range", "bytes 0-511/1024")
            self.send_header("Content-Length", str(len(payload)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.close_connection = True
            self._write(payload)
        elif self.path == "/not-found.bin":
            payload = b"not found"
            self.send_response(404)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Content-Length", str(len(payload)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(payload)
        else:
            self.send_error(404)

    def _begin(self, length):
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(length))
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True

    def _write(self, payload):
        try:
            self.wfile.write(payload)
            self.wfile.flush()
            return True
        except (BrokenPipeError, ConnectionResetError, OSError):
            return False

    def _stream_fixture(self):
        self._begin(FIXTURE_SIZE)
        for offset in range(0, FIXTURE_SIZE, FIXTURE_BLOCK_SIZE):
            if not self._write(FIXTURE_BLOCK):
                return
            time.sleep(0.004)

    def _stream_slow(self):
        total = 64 * 1024 * 1024
        block = bytes((index * 7) & 0xFF for index in range(64 * 1024))
        self._begin(total)
        for _ in range(total // len(block)):
            if not self._write(block):
                return
            time.sleep(0.03)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=8765)
    args = parser.parse_args()

    server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    server.serve_forever()


if __name__ == "__main__":
    main()
