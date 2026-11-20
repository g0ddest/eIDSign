#!/usr/bin/env python3
"""Static file server for the test PKI (AIA caIssuers, CRLs) on 127.0.0.1.

Like `python3 -m http.server`, but with a deep listen backlog: the default (5) overflows when the test suite
opens ~20 connections at once, and macOS then resets some of them (ENOTCONN/EPIPE on the client).
"""
import argparse
import functools
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer


class Server(ThreadingHTTPServer):
    request_queue_size = 128
    daemon_threads = True


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=18081)
    parser.add_argument("--directory", required=True)
    args = parser.parse_args()
    handler = functools.partial(SimpleHTTPRequestHandler, directory=args.directory)
    Server(("127.0.0.1", args.port), handler).serve_forever()


if __name__ == "__main__":
    main()
