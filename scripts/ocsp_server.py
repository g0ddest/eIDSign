#!/usr/bin/env python3
"""Minimal local OCSP responder for tests, bound to 127.0.0.1.

POST application/ocsp-request (or GET /<base64 request>) -> application/ocsp-response, produced per request by
`openssl ocsp -index ... -reqin/-respout` (the built-in `openssl ocsp -port` responder wedges after a client
that disconnects without sending anything). Standard library only.
"""
import argparse
import base64
import os
import subprocess
import tempfile
import threading
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

OPENSSL_DEFAULT = "/opt/homebrew/opt/openssl@3/bin/openssl"
MAX_REQUEST = 64 * 1024
lock = threading.Lock()


def make_handler(openssl, pki):
    index = os.path.join(pki, "db/sub/index.txt")

    class Handler(BaseHTTPRequestHandler):
        def respond_to(self, request):
            with tempfile.TemporaryDirectory() as tmp:
                req, resp = os.path.join(tmp, "q.der"), os.path.join(tmp, "r.der")
                with open(req, "wb") as f:
                    f.write(request)
                with lock:
                    result = subprocess.run(
                        [openssl, "ocsp", "-index", index, "-CA", os.path.join(pki, "sub-ca.pem"),
                         "-rsigner", os.path.join(pki, "ocsp.pem"), "-rkey", os.path.join(pki, "ocsp.key.pem"),
                         "-reqin", req, "-respout", resp, "-ndays", "7"],
                        capture_output=True, timeout=10)
                if result.returncode != 0 or not os.path.exists(resp):
                    return self.reply(400, result.stderr[-500:] or b"openssl ocsp failed")
                with open(resp, "rb") as f:
                    self.reply(200, f.read(), "application/ocsp-response")

        def do_POST(self):
            length = int(self.headers.get("Content-Length") or 0)
            if length <= 0 or length > MAX_REQUEST:
                return self.reply(400, b"bad request length")
            self.respond_to(self.rfile.read(length))

        def do_GET(self):
            encoded = urllib.parse.unquote(self.path.lstrip("/"))
            try:
                request = base64.b64decode(encoded, validate=True)
            except Exception:
                return self.reply(400, b"bad base64")
            if not request or len(request) > MAX_REQUEST:
                return self.reply(400, b"bad request length")
            self.respond_to(request)

        def reply(self, status, body, content_type="text/plain"):
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, fmt, *args):
            print("%s %s" % (self.address_string(), fmt % args), flush=True)

    return Handler


class Server(ThreadingHTTPServer):
    request_queue_size = 128   # default 5 overflows under parallel tests (connection resets)
    daemon_threads = True


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=18082)
    parser.add_argument("--pki", required=True)
    parser.add_argument("--openssl", default=OPENSSL_DEFAULT)
    args = parser.parse_args()
    Server(("127.0.0.1", args.port),
                        make_handler(args.openssl, os.path.abspath(args.pki))).serve_forever()


if __name__ == "__main__":
    main()
