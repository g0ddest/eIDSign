#!/usr/bin/env python3
"""Minimal local RFC 3161 TSA for tests: POST application/timestamp-query -> application/timestamp-reply.

Signs with `openssl ts -reply` using the test PKI's `tsa` key (issued by the test root).
Standard library only. Binds to 127.0.0.1.
"""
import argparse
import os
import subprocess
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

OPENSSL_DEFAULT = "/opt/homebrew/opt/openssl@3/bin/openssl"
MAX_QUERY = 64 * 1024
lock = threading.Lock()  # openssl ts updates the serial file; serialize requests


def write_config(workdir, pki):
    serial = os.path.join(workdir, "tsa-serial")
    if not os.path.exists(serial):
        with open(serial, "w") as f:
            f.write("01\n")
    path = os.path.join(workdir, "tsa.cnf")
    with open(path, "w") as f:
        f.write(f"""[ tsa ]
default_tsa = tsa_config

[ tsa_config ]
serial = {serial}
crypto_device = builtin
signer_cert = {pki}/tsa.pem
certs = {pki}/root-ca.pem
signer_key = {pki}/tsa.key.pem
signer_digest = sha256
default_policy = 1.2.3.4.1
other_policies = 1.2.3.4.1
digests = sha256
accuracy = secs:1
ordering = no
tsa_name = no
ess_cert_id_chain = no
ess_cert_id_alg = sha256
""")
    return path


def make_handler(openssl, config):
    class Handler(BaseHTTPRequestHandler):
        def do_POST(self):
            length = int(self.headers.get("Content-Length") or 0)
            if length <= 0 or length > MAX_QUERY:
                return self.reply(400, b"bad request length")
            query = self.rfile.read(length)
            with tempfile.TemporaryDirectory() as tmp:
                tsq, tsr = os.path.join(tmp, "q.tsq"), os.path.join(tmp, "r.tsr")
                with open(tsq, "wb") as f:
                    f.write(query)
                with lock:
                    result = subprocess.run(
                        [openssl, "ts", "-reply", "-queryfile", tsq, "-config", config,
                         "-section", "tsa_config", "-out", tsr],
                        capture_output=True, timeout=10)
                if result.returncode != 0 or not os.path.exists(tsr):
                    return self.reply(400, result.stderr[-500:] or b"openssl ts failed")
                with open(tsr, "rb") as f:
                    self.reply(200, f.read(), "application/timestamp-reply")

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
    parser.add_argument("--port", type=int, default=18083)
    parser.add_argument("--pki", required=True)
    parser.add_argument("--workdir", required=True)
    parser.add_argument("--openssl", default=OPENSSL_DEFAULT)
    args = parser.parse_args()
    os.makedirs(args.workdir, exist_ok=True)
    config = write_config(args.workdir, os.path.abspath(args.pki))
    Server(("127.0.0.1", args.port), make_handler(args.openssl, config)).serve_forever()


if __name__ == "__main__":
    main()
