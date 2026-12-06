#!/usr/bin/env python3
"""Bounded, authenticated HTTPS measurement endpoint for LumaWork."""

import argparse
import hashlib
import hmac
import ipaddress
import json
import os
import re
import socket
import ssl
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.error import HTTPError, URLError
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, ProxyHandler, Request, build_opener

DOWNLOAD_LIMIT = 4_000_000
UPLOAD_LIMIT = 2_000_000
CHUNK = os.urandom(64 * 1024)


class Budget:
    def __init__(self, total, per_address, per_user=None):
        self.limits = (total, per_address, per_user)
        self.lock = threading.Lock()
        self.minute = -1
        self.counters = {}

    def reserve(self, address, size, user=None):
        with self.lock:
            minute = int(time.monotonic() // 60)
            if minute != self.minute:
                self.minute = minute
                self.counters.clear()

            keys = [("total", ""), ("address", address), ("user", user)]
            updates = {}
            for key, limit in zip(keys, self.limits):
                if limit is None:
                    continue
                requests, payload = self.counters.get(key, (0, 0))
                updated = (requests + 1, payload + size)
                if updated[0] > limit[0] or updated[1] > limit[1]:
                    return False
                updates[key] = updated
            self.counters.update(updates)
            return True


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, request, fp, code, message, headers, new_url):
        return None


class Authorization:
    def __init__(self, token, url):
        self.local = f"Bearer {token}".encode("ascii") if token else None
        self.url = url
        self.budget = Budget((120, 0), (16, 0))
        self.lock = threading.Lock()
        self.valid = {}

    def check(self, auth, client):
        if not auth.startswith("Bearer ") or not auth.isascii() or not 7 < len(auth) <= 4096:
            return 401, None
        if self.local is not None:
            return (200, "local-fixture") if hmac.compare_digest(auth.encode("ascii"), self.local) else (401, None)

        key = hashlib.sha256(auth.encode()).digest()
        now = time.monotonic()
        with self.lock:
            cached = self.valid.get(key)
            if cached and cached[1] > now:
                return 200, cached[0]
        if not self.budget.reserve(client, 0):
            return 429, None
        request = Request(self.url, headers={"Authorization": auth, "Accept": "application/json"})
        try:
            with build_opener(ProxyHandler({}), NoRedirect()).open(request, timeout=2) as response:
                if response.status != 200 or response.headers.get_content_type() != "application/json":
                    return 503, None
                data = response.read(262_145)
                if len(data) > 262_144:
                    return 503, None
                envelope = json.loads(data)
                user = envelope.get("user") if isinstance(envelope, dict) else None
                user_id = user.get("id") if isinstance(user, dict) else None
                if not isinstance(user_id, str) or not 0 < len(user_id) <= 128:
                    return 503, None
        except HTTPError as error:
            return (401 if error.code in (401, 403) else 503), None
        except (OSError, URLError, ValueError):
            return 503, None
        with self.lock:
            now = time.monotonic()
            self.valid = {item: value for item, value in self.valid.items() if value[1] > now}
            self.valid[key] = (user_id, now + 10)
        return 200, user_id


class SpeedTestServer(ThreadingHTTPServer):
    request_queue_size = 16

    def __init__(self, address, context, authorization):
        super().__init__(address, SpeedTestHandler)
        self.context = context
        self.authorization = authorization
        self.connections = threading.BoundedSemaphore(16)
        self.transfers = threading.BoundedSemaphore(6)
        self.budget = Budget((160, 240_000_000), (24, 36_000_000), (16, 24_000_000))

    def client_address(self, handler):
        if self.context is not None:
            return handler.client_address[0]
        # Proxy mode binds to loopback. Nginx replaces this header with the peer address.
        values = handler.headers.get_all("X-Speed-Client-IP", [])
        if len(values) != 1:
            return None
        try:
            address = ipaddress.ip_address(values[0])
        except ValueError:
            return None
        if isinstance(address, ipaddress.IPv6Address) and address.ipv4_mapped:
            address = address.ipv4_mapped
        return str(address)

    def process_request(self, request, client_address):
        if not self.connections.acquire(blocking=False):
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, client_address)
        except BaseException:
            self.connections.release()
            raise

    def process_request_thread(self, request, client_address):
        try:
            connection = request
            if self.context is not None:
                connection = self.context.wrap_socket(request, server_side=True, do_handshake_on_connect=False)
            with connection:
                connection.settimeout(8)
                timer = threading.Timer(15, self.shutdown_connection, args=(connection,))
                timer.daemon = True
                timer.start()
                try:
                    if isinstance(connection, ssl.SSLSocket):
                        connection.do_handshake()
                    self.finish_request(connection, client_address)
                finally:
                    timer.cancel()
        except OSError:
            pass
        finally:
            self.shutdown_request(request)
            self.connections.release()

    @staticmethod
    def shutdown_connection(connection):
        try:
            connection.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass


class SpeedTestHandler(BaseHTTPRequestHandler):
    server_version = "LumaWork-SpeedTest"
    sys_version = ""

    def do_GET(self):
        self.measure()

    def do_POST(self):
        self.measure()

    def measure(self):
        client = self.server.client_address(self)
        if client is None:
            self.reply(400)
            return
        status, user = self.server.authorization.check(self.headers.get("Authorization", ""), client)
        if status != 200:
            self.reply(status)
            return
        if self.headers.get("Transfer-Encoding") is not None:
            self.reply(400)
            return

        path, _, query = self.path.partition("?")
        if self.command == "GET" and path == "/latency" and not query:
            self.reply(204 if self.server.budget.reserve(client, 0, user) else 429)
            return
        if (self.command, path) == ("GET", "/download"):
            limit = DOWNLOAD_LIMIT
        elif (self.command, path) == ("POST", "/upload"):
            limit = UPLOAD_LIMIT
        else:
            self.reply(404)
            return

        match = re.fullmatch(r"bytes=([1-9][0-9]{0,6})", query)
        if not match:
            self.reply(400)
            return
        size = int(match[1])
        if size > limit:
            self.reply(413)
            return
        if self.command == "POST" and self.headers.get_all("Content-Length", []) != [str(size)]:
            self.reply(400)
            return
        if not self.server.transfers.acquire(blocking=False):
            self.reply(429)
            return
        try:
            if not self.server.budget.reserve(client, size, user):
                self.reply(429)
                return
            if self.command == "GET":
                self.reply(200, size)
                while size > 0:
                    chunk = CHUNK[:size]
                    self.wfile.write(chunk)
                    size -= len(chunk)
            else:
                while size > 0:
                    chunk = self.rfile.read1(min(size, len(CHUNK)))
                    if not chunk:
                        return
                    size -= len(chunk)
                self.reply(204)
        finally:
            self.server.transfers.release()

    def reply(self, status, length=0):
        self.send_response(status)
        self.send_header("Cache-Control", "no-store, no-transform")
        if status != 204:
            self.send_header("Content-Length", str(length))
        if status == 200:
            self.send_header("Content-Type", "application/octet-stream")
        if status == 429:
            self.send_header("Retry-After", "60")
        self.end_headers()

    def log_message(self, *args):
        pass


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bind", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8443)
    parser.add_argument("--cert", help="PEM certificate and intermediate chain")
    parser.add_argument("--key", help="PEM private key")
    parser.add_argument("--behind-local-proxy", action="store_true", help="loopback HTTP behind TLS-terminating Nginx")
    args = parser.parse_args()
    token = os.environ.get("LUMAWORK_SPEED_TEST_TOKEN", "")
    auth_url = os.environ.get("LUMAWORK_SPEED_TEST_AUTH_URL", "")
    if bool(token) == bool(auth_url):
        parser.error("Set one of LUMAWORK_SPEED_TEST_AUTH_URL or LUMAWORK_SPEED_TEST_TOKEN.")
    if token and not re.fullmatch(r"[A-Za-z0-9_-]{24,256}", token):
        parser.error("Use a random URL-safe token of 24–256 characters.")
    if auth_url:
        target = urlsplit(auth_url)
        local = target.hostname in ("127.0.0.1", "::1", "localhost")
        if not target.hostname or target.username or target.password or target.fragment or (
            target.scheme != "https" and not (local and target.scheme == "http")
        ):
            parser.error("The authorization URL must use HTTPS or loopback HTTP.")

    context = None
    if args.behind_local_proxy:
        if args.bind != "127.0.0.1" or token or args.cert or args.key:
            parser.error("Proxy mode requires loopback, /me authorization and no local TLS options.")
    else:
        if not args.cert or not args.key:
            parser.error("Direct TLS requires --cert and --key.")
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.minimum_version = ssl.TLSVersion.TLSv1_2
        context.load_cert_chain(args.cert, args.key)
    with SpeedTestServer((args.bind, args.port), context, Authorization(token, auth_url)) as server:
        print(f"LumaWork speed test is listening on {args.bind}:{args.port}", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
