#!/usr/bin/env python3
"""Self-contained local mock HTTP/HTTPS server for lua/postman integration tests.

Prints `READY http=<PORT> https=<PORT> cert=<CERT_PATH>` to stdout once listening.
Uses ephemeral 127.0.0.1:0 ports and generates a temporary self-signed TLS cert
when `openssl` is available.
"""

from __future__ import annotations

import argparse
import base64
import email.parser
import email.policy
import http.cookies
import http.server
import json
import os
import shutil
import signal
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
from typing import Any


def parse_multipart(content_type: str, raw_body: bytes) -> list[dict[str, Any]]:
    """Parse multipart/form-data without deprecated cgi module (Python 3.12+ safe)."""
    header_bytes = f"Content-Type: {content_type}\r\nMIME-Version: 1.0\r\n\r\n".encode("latin-1")
    msg = email.parser.BytesParser(policy=email.policy.default).parsebytes(header_bytes + raw_body)
    parts: list[dict[str, Any]] = []
    if not msg.is_multipart():
        return parts
    for part in msg.iter_parts():
        name = part.get_param("name", header="content-disposition")
        filename = part.get_filename()
        payload = part.get_payload(decode=True) or b""
        try:
            text_val: str | None = payload.decode("utf-8")
        except UnicodeDecodeError:
            text_val = None
        parts.append(
            {
                "name": name,
                "filename": filename,
                "content_type": part.get_content_type(),
                "size": len(payload),
                "value": text_val,
                "value_b64": base64.b64encode(payload).decode("ascii") if text_val is None else None,
            }
        )
    return parts


def parse_cookies_header(cookie_header: str | None) -> dict[str, str]:
    if not cookie_header:
        return {}
    simple: http.cookies.SimpleCookie = http.cookies.SimpleCookie()
    try:
        simple.load(cookie_header)
        return {k: morsel.value for k, morsel in simple.items()}
    except http.cookies.CookieError:
        result: dict[str, str] = {}
        for item in cookie_header.split(";"):
            if "=" in item:
                k, v = item.split("=", 1)
                result[k.strip()] = v.strip()
        return result


def build_large_json(target_bytes: int) -> bytes:
    """Generate deterministic valid JSON payload of approximately `target_bytes` size."""
    target_bytes = max(32, min(target_bytes, 50 * 1024 * 1024))
    prefix = b'{"ok":true,"items":['
    suffix = b"]}"
    if target_bytes <= len(prefix) + len(suffix) + 16:
        body = json.dumps({"ok": True, "pad": "x" * max(0, target_bytes - 22)}).encode("utf-8")
        return body

    chunks: list[bytes] = [prefix]
    cur_len = len(prefix) + len(suffix)
    idx = 0
    while cur_len < target_bytes:
        item = f'{{"i":{idx},"v":"0123456789abcdef"}}'.encode("utf-8")
        sep = b"," if idx > 0 else b""
        if cur_len + len(sep) + len(item) > target_bytes and idx > 0:
            break
        chunks.append(sep)
        chunks.append(item)
        cur_len += len(sep) + len(item)
        idx += 1
    chunks.append(suffix)
    return b"".join(chunks)


class MockHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "PostmanMockServer/1.0"

    def log_message(self, format: str, *args: Any) -> None:
        if getattr(self.server, "verbose", False):
            super().log_message(format, *args)

    def _read_body(self) -> bytes:
        transfer_encoding = (self.headers.get("Transfer-Encoding") or "").lower()
        if "chunked" in transfer_encoding:
            chunks: list[bytes] = []
            while True:
                line = self.rfile.readline()
                if not line:
                    break
                size = int(line.strip().split(b";", 1)[0], 16)
                if size == 0:
                    self.rfile.readline()
                    break
                chunks.append(self.rfile.read(size))
                self.rfile.read(2)
            return b"".join(chunks)
        length_str = self.headers.get("Content-Length")
        if not length_str:
            return b""
        length = int(length_str)
        return self.rfile.read(length) if length > 0 else b""

    def _send_bytes(
        self,
        status: int,
        body: bytes,
        content_type: str = "application/json; charset=utf-8",
        extra_headers: list[tuple[str, str]] | None = None,
        head_only: bool = False,
    ) -> None:
        try:
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Connection", "close")
            if extra_headers:
                for k, v in extra_headers:
                    self.send_header(k, v)
            self.end_headers()
            if not head_only and body:
                self.wfile.write(body)
            self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError, ssl.SSLError):
            pass

    def _send_json(
        self,
        status: int,
        payload: Any,
        extra_headers: list[tuple[str, str]] | None = None,
        head_only: bool = False,
    ) -> None:
        raw = json.dumps(payload, separators=(",", ":")).encode("utf-8")
        self._send_bytes(status, raw, "application/json; charset=utf-8", extra_headers, head_only=head_only)

    def _build_echo(self, method: str, parsed_url: urllib.parse.ParseResult, raw_body: bytes) -> dict[str, Any]:
        query_list = urllib.parse.parse_qsl(parsed_url.query, keep_blank_values=True)
        query_dict = urllib.parse.parse_qs(parsed_url.query, keep_blank_values=True)
        headers_lower = {k.lower(): v for k, v in self.headers.items()}
        header_list = [[k, v] for k, v in self.headers.items()]
        cookies = parse_cookies_header(self.headers.get("Cookie"))

        content_type = self.headers.get("Content-Type") or ""
        ct_lower = content_type.lower()

        body_text: str | None
        try:
            body_text = raw_body.decode("utf-8")
        except UnicodeDecodeError:
            body_text = None

        body_json = None
        if raw_body and "json" in ct_lower and body_text is not None:
            try:
                body_json = json.loads(body_text)
            except json.JSONDecodeError:
                body_json = None

        form_urlencoded: list[list[str]] | None = None
        if "application/x-www-form-urlencoded" in ct_lower and body_text is not None:
            form_urlencoded = [[k, v] for k, v in urllib.parse.parse_qsl(body_text, keep_blank_values=True)]

        form_multipart: list[dict[str, Any]] | None = None
        if "multipart/form-data" in ct_lower:
            form_multipart = parse_multipart(content_type, raw_body)

        return {
            "method": method,
            "path": parsed_url.path,
            "raw_path": self.path,
            "query": query_dict,
            "query_list": [[k, v] for k, v in query_list],
            "headers": headers_lower,
            "header_list": header_list,
            "cookies": cookies,
            "body_raw": body_text if body_text is not None else base64.b64encode(raw_body).decode("ascii"),
            "body_json": body_json,
            "form_urlencoded": form_urlencoded,
            "form_multipart": form_multipart,
        }

    def _handle(self, method: str) -> None:
        head_only = method == "HEAD"
        raw_body = b"" if head_only else self._read_body()
        parsed = urllib.parse.urlsplit(self.path)
        path = parsed.path
        qs = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)

        def q1(key: str, default: str | None = None) -> str | None:
            vals = qs.get(key)
            return vals[0] if vals else default

        # Auth: Bearer
        if path == "/auth/bearer":
            auth = self.headers.get("Authorization") or ""
            expected = q1("expected")
            if auth.startswith("Bearer "):
                token = auth[len("Bearer ") :].strip()
                if token and (expected is None or token == expected):
                    self._send_json(200, {"authenticated": True, "scheme": "bearer", "token": token}, head_only=head_only)
                    return
            self._send_json(401, {"authenticated": False, "error": "missing or invalid bearer token"}, head_only=head_only)
            return

        # Auth: Basic
        if path == "/auth/basic":
            auth = self.headers.get("Authorization") or ""
            exp_user = q1("username")
            exp_pass = q1("password")
            if auth.startswith("Basic "):
                b64_part = auth[len("Basic ") :].strip()
                try:
                    decoded = base64.b64decode(b64_part, validate=True).decode("utf-8")
                    if ":" in decoded:
                        user, pw = decoded.split(":", 1)
                        if (exp_user is None or user == exp_user) and (exp_pass is None or pw == exp_pass):
                            self._send_json(
                                200,
                                {"authenticated": True, "scheme": "basic", "username": user, "password": pw},
                                head_only=head_only,
                            )
                            return
                except Exception:
                    pass
            self._send_json(401, {"authenticated": False, "error": "missing or invalid basic credentials"}, head_only=head_only)
            return

        # Auth: API Key in Header
        if path == "/auth/apikey-header":
            header_name = q1("header_name", "X-API-Key") or "X-API-Key"
            expected = q1("expected")
            val = self.headers.get(header_name)
            if val and (expected is None or val == expected):
                self._send_json(
                    200,
                    {"authenticated": True, "scheme": "apikey-header", "header": header_name, "value": val},
                    head_only=head_only,
                )
                return
            self._send_json(401, {"authenticated": False, "error": "missing or invalid api key header"}, head_only=head_only)
            return

        # Auth: API Key in Query
        if path == "/auth/apikey-query":
            param_name = q1("param_name", "api_key") or "api_key"
            expected = q1("expected")
            val = q1(param_name)
            if val and (expected is None or val == expected):
                self._send_json(
                    200,
                    {"authenticated": True, "scheme": "apikey-query", "param": param_name, "value": val},
                    head_only=head_only,
                )
                return
            self._send_json(401, {"authenticated": False, "error": "missing or invalid api key query"}, head_only=head_only)
            return

        # Multiple Set-Cookie headers
        if path == "/cookies/set":
            cookie_headers = [
                ("Set-Cookie", "session_id=abc123xyz; Path=/; Domain=127.0.0.1; HttpOnly; Secure; SameSite=Strict"),
                ("Set-Cookie", "theme=dark; Path=/app; SameSite=Lax; Expires=Wed, 21 Oct 2037 07:28:00 GMT"),
                ("Set-Cookie", "prefs=compact; Path=/; HttpOnly"),
            ]
            self._send_json(
                200,
                {"cookies_set": ["session_id", "theme", "prefs"]},
                extra_headers=cookie_headers,
                head_only=head_only,
            )
            return

        # Redirect hops
        if path == "/redirect/2":
            self._send_json(
                302,
                {"redirect": "/redirect/1"},
                extra_headers=[("Location", "/redirect/1"), ("X-Redirect-Hop", "2")],
                head_only=head_only,
            )
            return

        if path == "/redirect/1":
            self._send_json(
                302,
                {"redirect": "/redirect/final"},
                extra_headers=[("Location", "/redirect/final"), ("X-Redirect-Hop", "1")],
                head_only=head_only,
            )
            return

        if path == "/redirect/final":
            echo = self._build_echo(method, parsed, raw_body)
            echo["redirected"] = True
            echo["final"] = True
            self._send_json(
                200,
                echo,
                extra_headers=[("X-Redirect-Hop", "final")],
                head_only=head_only,
            )
            return

        if path == "/redirect/cookie-hop":
            self._send_json(
                302,
                {"redirect": "/redirect/cookie-final"},
                extra_headers=[
                    ("Location", "/redirect/cookie-final"),
                    ("X-Intermediate-Only", "should-not-be-final"),
                    ("Set-Cookie", "intermediate_cookie=leak_check; Path=/"),
                ],
                head_only=head_only,
            )
            return

        if path == "/redirect/cookie-final":
            echo = self._build_echo(method, parsed, raw_body)
            echo["redirected"] = True
            self._send_json(
                200,
                echo,
                extra_headers=[
                    ("X-Final-Only", "final-ok"),
                    ("Set-Cookie", "final_session=ok_val; Path=/; HttpOnly; SameSite=Lax"),
                ],
                head_only=head_only,
            )
            return

        # Slow endpoint for async & cancellation tests
        if path == "/delay":
            try:
                ms = int(q1("ms", "1500") or "1500")
            except ValueError:
                ms = 1500
            ms = max(0, min(ms, 30000))
            stop_evt: threading.Event | None = getattr(self.server, "stop_event", None)
            if stop_evt is not None:
                stop_evt.wait(ms / 1000.0)
            else:
                time.sleep(ms / 1000.0)
            self._send_json(200, {"delayed_ms": ms}, head_only=head_only)
            return

        # Binary endpoint containing NUL bytes
        if path == "/binary":
            payload = b"\x00\x01\x02\x03\x04\x05\xff\xfe\xfdPNG\r\n\x1a\n\x00\x00hello\x00world"
            self._send_bytes(200, payload, content_type="application/octet-stream", head_only=head_only)
            return

        # Deterministic large JSON endpoint
        if path == "/large":
            try:
                req_bytes = int(q1("bytes", "65536") or "65536")
            except ValueError:
                req_bytes = 65536
            payload = build_large_json(req_bytes)
            self._send_bytes(200, payload, content_type="application/json; charset=utf-8", head_only=head_only)
            return

        # Login + Profile endpoints for extraction & single-chain execution
        if path == "/login":
            token = "mock-jwt-token-987654321"
            self._send_json(
                200,
                {
                    "ok": True,
                    "token": token,
                    "data": {"token": token, "user": "alice"},
                },
                head_only=head_only,
            )
            return

        if path == "/profile":
            auth = self.headers.get("Authorization") or ""
            if auth == "Bearer mock-jwt-token-987654321":
                self._send_json(200, {"ok": True, "user": "alice", "role": "tester"}, head_only=head_only)
            else:
                self._send_json(401, {"ok": False, "error": "unauthorized"}, head_only=head_only)
            return

        # Default: echo all request details for all 7 methods
        extra = [("Allow", "GET, POST, PUT, PATCH, DELETE, HEAD, OPTIONS")] if method == "OPTIONS" else None
        echo = self._build_echo(method, parsed, raw_body)
        self._send_json(200, echo, extra_headers=extra, head_only=head_only)

    def do_GET(self) -> None:
        self._handle("GET")

    def do_POST(self) -> None:
        self._handle("POST")

    def do_PUT(self) -> None:
        self._handle("PUT")

    def do_PATCH(self) -> None:
        self._handle("PATCH")

    def do_DELETE(self) -> None:
        self._handle("DELETE")

    def do_HEAD(self) -> None:
        self._handle("HEAD")

    def do_OPTIONS(self) -> None:
        self._handle("OPTIONS")


class MockHTTPServer(http.server.ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True

    def __init__(self, server_address: tuple[str, int], verbose: bool, stop_event: threading.Event) -> None:
        self.verbose = verbose
        self.stop_event = stop_event
        super().__init__(server_address, MockHandler)


def generate_self_signed_cert(cert_dir: str) -> tuple[str, str] | None:
    openssl = shutil.which("openssl")
    if not openssl:
        return None
    key_path = os.path.join(cert_dir, "key.pem")
    cert_path = os.path.join(cert_dir, "cert.pem")
    cmd = [
        openssl,
        "req",
        "-x509",
        "-newkey",
        "rsa:2048",
        "-keyout",
        key_path,
        "-out",
        cert_path,
        "-days",
        "1",
        "-nodes",
        "-subj",
        "/CN=127.0.0.1",
        "-addext",
        "subjectAltName=IP:127.0.0.1,DNS:localhost",
    ]
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0:
        # Fallback for older OpenSSL without -addext
        cmd_fallback = cmd[:-2]
        res = subprocess.run(cmd_fallback, capture_output=True, text=True)
        if res.returncode != 0:
            sys.stderr.write(f"openssl cert generation failed: {res.stderr}\n")
            return None
    return cert_path, key_path


def main() -> int:
    parser = argparse.ArgumentParser(description="Mock HTTP/HTTPS server for lua/postman tests")
    parser.add_argument("--http-port", type=int, default=0, help="HTTP port (default: 0 ephemeral)")
    parser.add_argument("--https-port", type=int, default=0, help="HTTPS port (default: 0 ephemeral)")
    parser.add_argument("--no-https", action="store_true", help="Disable HTTPS listener")
    parser.add_argument("--json", action="store_true", help="Print READY line as JSON")
    parser.add_argument("--verbose", action="store_true", help="Log HTTP requests to stderr")
    args = parser.parse_args()

    stop_event = threading.Event()
    http_srv = MockHTTPServer(("127.0.0.1", args.http_port), args.verbose, stop_event)
    http_port = http_srv.server_address[1]

    https_srv: MockHTTPServer | None = None
    https_port = 0
    cert_dir: str | None = None
    cert_path: str | None = None

    if not args.no_https:
        cert_dir = tempfile.mkdtemp(prefix="postman_mock_tls_")
        certs = generate_self_signed_cert(cert_dir)
        if certs is not None:
            cert_path, key_path = certs
            https_srv = MockHTTPServer(("127.0.0.1", args.https_port), args.verbose, stop_event)
            ssl_ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            ssl_ctx.load_cert_chain(certfile=cert_path, keyfile=key_path)
            https_srv.socket = ssl_ctx.wrap_socket(https_srv.socket, server_side=True)
            https_port = https_srv.server_address[1]
        else:
            sys.stderr.write("WARNING: openssl unavailable; starting HTTP-only mock server\n")
            shutil.rmtree(cert_dir, ignore_errors=True)
            cert_dir = None

    threads: list[threading.Thread] = []
    t_http = threading.Thread(target=http_srv.serve_forever, daemon=True)
    t_http.start()
    threads.append(t_http)

    if https_srv is not None:
        t_https = threading.Thread(target=https_srv.serve_forever, daemon=True)
        t_https.start()
        threads.append(t_https)

    if args.json:
        print(
            json.dumps(
                {
                    "status": "READY",
                    "http": http_port,
                    "https": https_port,
                    "cert": cert_path,
                }
            ),
            flush=True,
        )
    else:
        print(f"READY http={http_port} https={https_port} cert={cert_path or 'none'}", flush=True)

    def handle_signal(_signum: int, _frame: Any) -> None:
        stop_event.set()

    signal.signal(signal.SIGINT, handle_signal)
    signal.signal(signal.SIGTERM, handle_signal)

    try:
        while not stop_event.is_set():
            stop_event.wait(0.2)
    finally:
        stop_event.set()
        http_srv.shutdown()
        http_srv.server_close()
        if https_srv is not None:
            https_srv.shutdown()
            https_srv.server_close()
        if cert_dir:
            shutil.rmtree(cert_dir, ignore_errors=True)

    return 0


if __name__ == "__main__":
    sys.exit(main())
