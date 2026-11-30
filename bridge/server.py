"""Local HTTP bridge for the native tvOS app. Run: python3 -m bridge.server."""
from __future__ import annotations

import argparse
from concurrent.futures import TimeoutError
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import hmac
import json
import re
import secrets
import socket
import threading
import time
from urllib.error import HTTPError, URLError
from urllib.parse import parse_qs, urlsplit
from urllib.request import Request, urlopen

from .guest import GuestBrowser, GuestUnavailable


class BridgeServer(ThreadingHTTPServer):
    daemon_threads = True
    def __init__(self, address, public_url, code, guest, opener=urlopen):
        self.public_url = public_url.rstrip("/")
        self.code, self.guest, self.opener = code, guest, opener
        self.feed_lock = threading.Lock()
        super().__init__(address, BridgeHandler)


class BridgeHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, format, *args):
        # Never log query strings, pairing codes, upstream URLs, or cookies.
        print(f"{self.client_address[0]} {self.command} {urlsplit(self.path).path}", flush=True)

    def _json(self, status, value, head=False):
        data = json.dumps(value, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        if not head:
            self.wfile.write(data)

    def _authorized(self):
        query = parse_qs(urlsplit(self.path).query)
        code = self.headers.get("X-Pairing-Code", query.get("code", [""])[0])
        return hmac.compare_digest(code.upper().encode("utf-8"), self.server.code.encode("ascii"))

    def do_HEAD(self):
        self._get(head=True)

    def do_GET(self):
        self._get()

    def _get(self, head=False):
        path = urlsplit(self.path).path
        if path == "/health":
            self._json(200, {"status": "ok", "mode": "anonymous"}, head)
            return
        if not self._authorized():
            self._json(401, {"message": "Pairing code required."}, head)
            return
        if path == "/api/feed":
            if head:
                self._json(405, {"message": "Use GET to load recommendations."}, True)
                return
            if not self.server.feed_lock.acquire(blocking=False):
                self._json(409, {"message": "Guest recommendations are already loading. Try again shortly."})
                return
            try:
                videos = self.server.guest.fetch()
                self._json(200, {"videos": [v.public(self.server.public_url, self.server.code) for v in videos]})
            except (GuestUnavailable, TimeoutError) as exc:
                message = str(exc) or "The guest feed timed out. Try again."
                self._json(503, {"message": message})
            except Exception as exc:
                print(f"Guest feed failed: {type(exc).__name__}", flush=True)
                self._json(503, {"message": "The guest browser stopped responding. Restart the bridge."})
            finally:
                self.server.feed_lock.release()
            return
        match = re.fullmatch(r"/api/media/(\d{8,30})", path)
        if match:
            self._media(match[1], head)
            return
        self._json(404, {"message": "Not found."}, head)

    def _media(self, identifier, head):
        requested_range = self.headers.get("Range")
        if requested_range and not re.fullmatch(r"bytes=(?:\d+-\d*|-\d+)", requested_range):
            self._json(416, {"message": "Only a single byte range is supported."}, head)
            return
        try:
            sources = self.server.guest.playback(identifier)
        except (GuestUnavailable, TimeoutError):
            self._json(410, {"message": "This video is no longer available. Try the next video."}, head)
            return
        deadline = time.monotonic() + 25
        error_message = "Could not connect to the video server."
        for url, headers in sources:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                break
            headers = headers.copy()
            cookie = headers.pop("Cookie", None)
            request = Request(url, headers=headers)
            if cookie:
                request.add_unredirected_header("Cookie", cookie)
            if requested_range:
                request.add_header("Range", requested_range)
            try:
                upstream = self.server.opener(request, timeout=remaining)
            except HTTPError as exc:
                exc.close()
                error_message = "Douyin did not serve this video. Try the next video."
                if exc.code == 416:
                    self._json(416, {"message": error_message}, head)
                    return
                continue
            except (URLError, OSError):
                continue
            content_type = upstream.headers.get("Content-Type", "application/octet-stream")
            if content_type.startswith("video/") or "octet-stream" in content_type:
                with upstream:
                    self._stream_media(upstream, head)
                return
            upstream.close()
            error_message = "Douyin returned an unsupported video format."
        self._json(502, {"message": error_message}, head)

    def _stream_media(self, upstream, head):
        self.send_response(upstream.status)
        for name in ("Content-Type", "Content-Length", "Content-Range", "Accept-Ranges"):
            if upstream.headers.get(name):
                self.send_header(name, upstream.headers[name])
        self.send_header("Cache-Control", "no-store")
        # Closing the response also delimits upstreams that omit Content-Length.
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True
        if head:
            return
        try:
            while True:
                data = upstream.read(128 * 1024)
                if not data:
                    break
                self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError, TimeoutError, OSError):
            pass  # AVPlayer cancels requests on skips and while seeking.


def main():
    parser = argparse.ArgumentParser(description="Anonymous Douyin feed bridge for Apple TV")
    parser.add_argument("--host", default="127.0.0.1", help="Use 0.0.0.0 to allow your Apple TV to connect")
    parser.add_argument("--port", type=int, default=8787)
    parser.add_argument("--public-url", help="Address entered on Apple TV, e.g. http://MacBook.local:8787")
    parser.add_argument("--headed", action="store_true", help="Show the isolated guest browser for diagnosis")
    args = parser.parse_args()
    hostname = socket.gethostname()
    if not hostname.endswith(".local"):
        hostname = hostname.split(".")[0] + ".local"
    public_url = args.public_url or f"http://{hostname}:{args.port}"
    parsed = urlsplit(public_url)
    if parsed.scheme not in ("http", "https") or not parsed.hostname or parsed.query or parsed.fragment:
        parser.error("--public-url must be an HTTP(S) origin")
    if parsed.path not in ("", "/") or parsed.username or parsed.password:
        parser.error("--public-url must be an origin without a path or credentials")
    code = secrets.token_hex(4).upper()
    guest = GuestBrowser(headed=args.headed)
    server = BridgeServer((args.host, args.port), public_url, code, guest)
    print(f"\nDouyin TV · anonymous guest bridge\nAddress: {public_url}\nPairing code: {code}")
    print("No Douyin login is used. The pairing code only connects your TV to this bridge.")
    if args.host == "127.0.0.1":
        print("Listening locally only. For Apple TV, restart with --host 0.0.0.0.")
    print("Keep this process running while watching. Press Ctrl+C to stop.\n", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
        guest.close()


if __name__ == "__main__":
    main()
