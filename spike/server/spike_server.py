# /// script
# requires-python = ">=3.11"
# dependencies = ["cryptography>=46,<49"]  # 49+ has no Intel Mac wheel (same pin as cutman-ai)
# ///
"""CutManAI mobile, M0 spike server (T16.2). THROWAWAY CODE.

A minimal HTTPS receiver for the M0 technical spike: it measures what the
spike app on the iPhone does with a background URLSession, a self-signed
certificate pinned by its SPKI, and a big file sent in numbered parts. It is
NOT the real server (that is `cutman-ai/cutman/mobile/`) and nothing here is
reused by it.

    uv run spike/server/spike_server.py --port 8711 --dir <out>
    uv run spike/server/spike_server.py --selftest

(the dependency, cryptography < 49, is declared in the script header above:
49 and later ship no package for Intel Macs, and `uv run --with cryptography`
alone would try to compile it there).

SECURITY: there is no authentication beyond the TLS pin the phone checks.
Anyone on the same network can upload files into <out>. Run it ONLY on a
private LAN (home Wi-Fi, your own router or hotspot), NEVER on a public or
shared network, and stop it (Ctrl+C) when the test is over.

What it does:
- creates once, next to this file, a P-256 self-signed certificate with the
  same profile as the real server (`identity._issue`), and prints its pin:
  base64url(sha256(SubjectPublicKeyInfo DER)), no padding;
- prints the LAN addresses and a `cutmanprova://` line to paste in the app;
- serves HTTPS (TLS >= 1.2, HTTP/1.1 keep-alive), one thread per connection,
  the TLS handshake inside that thread (a slow phone never blocks the others):
    GET  /health              -> {"ok": true, ...}
    POST /u                   {name, size, part_size, part_count, sha256} -> {id}
    PUT  /u/{id}/p/{n}        raw body, header X-Part-SHA256 (hex) -> the part is
                              streamed into its own temporary file, hashed on the
                              way, and renamed to <id>.pNNNNN if the hash matches
    GET  /u/{id}              -> received and missing parts, status
  when the last part arrives the parts are joined in order into <id>_<name>
  while hashing (one pass, in a thread): status `complete` or `corrupt`.
  One file per part, not one preallocated file: on Windows preallocating
  2 GB with truncate() took 29 s (longer than the app's 15 s request
  timeout), and the same part arriving on two connections at once (a
  resend over a dying connection) simply writes two temporary files;
- options for the tests: `--throttle-mbps X` caps each connection at X MB/s
  (a slow Wi-Fi, or time to send the app to the background), `--no-keepalive`
  closes the connection after every part, so every part needs a NEW TLS
  handshake and the phone must answer a NEW pin challenge (risk 1);
- logs one line per request (client, part, bytes, duration, MB/s), a summary
  per upload and per client, and writes every event to <out>/events.csv with
  a wall-clock time in ms (joinable with the app's log).
"""

from __future__ import annotations

import argparse
import base64
import csv
import hashlib
import http.client
import ipaddress
import json
import os
import random
import re
import secrets
import socket
import socketserver
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
from datetime import UTC, datetime, timedelta
from http.server import BaseHTTPRequestHandler
from pathlib import Path
from typing import Any

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID

HERE = Path(__file__).resolve().parent
CHUNK = 1024 * 1024
SOCKET_TIMEOUT = 60.0  # seconds of silence before a connection is dropped
MAX_PART = 256 * 1024 * 1024
MAX_SIZE = 64 * 1024 * 1024 * 1024
MAX_PARTS = 10_000  # bounds every per-upload list (missing/received) and the {n} route
URL_SCHEME = "cutmanprova"


def now_ms() -> int:
    return int(time.time() * 1000)


def iso(ms: int) -> str:
    return datetime.fromtimestamp(ms / 1000, UTC).strftime("%Y-%m-%dT%H:%M:%S.") + f"{ms % 1000:03d}Z"


# --- identity -------------------------------------------------------------------


def spki_pin(public_key: Any) -> str:
    der = public_key.public_bytes(
        serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo
    )
    return base64.urlsafe_b64encode(hashlib.sha256(der).digest()).rstrip(b"=").decode("ascii")


def pin_of_der_cert(der: bytes) -> str:
    return spki_pin(x509.load_der_x509_certificate(der).public_key())


def ensure_identity(directory: Path, ips: list[str]) -> tuple[Path, Path, str]:
    """The spike's certificate and key (created once). Same profile as the
    real server's `identity._issue`: P-256, CN "CutManAI regia", SAN
    localhost + IPs, serverAuth, 397 days."""
    cert_path = directory / "spike_cert.pem"
    key_path = directory / "spike_key.pem"
    if cert_path.exists() and key_path.exists():
        cert = x509.load_pem_x509_certificate(cert_path.read_bytes())
        return cert_path, key_path, spki_pin(cert.public_key())
    key = ec.generate_private_key(ec.SECP256R1())
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "CutManAI regia")])
    alt: list[x509.GeneralName] = [x509.DNSName("localhost")]
    for ip in dict.fromkeys(["127.0.0.1", *ips]):
        alt.append(x509.IPAddress(ipaddress.ip_address(ip)))
    start = datetime.now(UTC) - timedelta(hours=1)
    cert = (
        x509.CertificateBuilder()
        .subject_name(name)
        .issuer_name(name)
        .public_key(key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(start)
        .not_valid_after(start + timedelta(days=397))
        .add_extension(x509.BasicConstraints(ca=False, path_length=None), critical=True)
        .add_extension(
            x509.KeyUsage(
                digital_signature=True,
                content_commitment=False,
                key_encipherment=False,
                data_encipherment=False,
                key_agreement=False,
                key_cert_sign=False,
                crl_sign=False,
                encipher_only=False,
                decipher_only=False,
            ),
            critical=True,
        )
        .add_extension(x509.ExtendedKeyUsage([ExtendedKeyUsageOID.SERVER_AUTH]), critical=False)
        .add_extension(x509.SubjectAlternativeName(alt), critical=False)
        .add_extension(x509.SubjectKeyIdentifier.from_public_key(key.public_key()), critical=False)
        .sign(key, hashes.SHA256())
    )
    key_path.write_bytes(
        key.private_bytes(
            serialization.Encoding.PEM,
            serialization.PrivateFormat.PKCS8,
            serialization.NoEncryption(),
        )
    )
    if os.name != "nt":
        key_path.chmod(0o600)
    cert_path.write_bytes(cert.public_bytes(serialization.Encoding.PEM))
    return cert_path, key_path, spki_pin(cert.public_key())


def lan_ipv4() -> list[str]:
    found: list[str] = []
    try:  # the address of the default route (no packet is sent)
        probe = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            probe.connect(("192.0.2.1", 9))
            found.append(probe.getsockname()[0])
        finally:
            probe.close()
    except OSError:
        pass
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            found.append(str(info[4][0]))
    except OSError:
        pass
    return [ip for ip in dict.fromkeys(found) if not ip.startswith("127.")]


def local_hostname() -> str:
    """The `.local` name the phone can try (risk 3)."""
    if sys.platform == "darwin":
        try:
            out = subprocess.run(
                ["scutil", "--get", "LocalHostName"],
                capture_output=True,
                text=True,
                timeout=5,
                check=False,
            )
            if out.returncode == 0 and out.stdout.strip():
                return out.stdout.strip() + ".local"
        except OSError:
            pass
    return socket.gethostname().split(".")[0] + ".local"


# --- event log ------------------------------------------------------------------

CSV_FIELDS = [
    "ts_ms",
    "ts",
    "event",
    "client",
    "conn",
    "upload",
    "part",
    "bytes",
    "duration_s",
    "mbps",
    "http",
    "detail",
]


class EventLog:
    """events.csv (every event) + the console (ASCII only, for Windows)."""

    def __init__(self, path: Path, quiet: bool = False) -> None:
        self._lock = threading.Lock()
        self._quiet = quiet
        new = not path.exists()
        self._file = path.open("a", newline="", encoding="utf-8")
        self._csv = csv.DictWriter(self._file, fieldnames=CSV_FIELDS)
        if new:
            self._csv.writeheader()
            self._file.flush()

    def event(self, event: str, line: str | None = None, **fields: Any) -> None:
        ms = now_ms()
        row = {k: "" for k in CSV_FIELDS}
        row.update({k: ("" if v is None else v) for k, v in fields.items()})
        row["ts_ms"] = ms
        row["ts"] = iso(ms)
        row["event"] = event
        with self._lock:
            self._csv.writerow(row)
            self._file.flush()
            if line is not None and not self._quiet:
                stamp = datetime.fromtimestamp(ms / 1000).strftime("%H:%M:%S.") + f"{ms % 1000:03d}"
                print(f"{stamp} {line}".encode("ascii", "replace").decode("ascii"), flush=True)

    def say(self, text: str) -> None:
        if not self._quiet:
            with self._lock:
                print(text.encode("ascii", "replace").decode("ascii"), flush=True)

    def close(self) -> None:
        with self._lock:
            self._file.close()


# --- statistics (risk 5) -------------------------------------------------------


class Stats:
    """Bytes and active time per client, and in total."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self.clients: dict[str, dict[str, Any]] = {}
        self.first_ms: int | None = None
        self.last_ms: int | None = None
        self.total_bytes = 0
        self.probe_ms: list[float] = []
        self.probe_failures = 0

    def probe(self, ms: float | None) -> None:
        with self._lock:
            if ms is None:
                self.probe_failures += 1
            else:
                self.probe_ms.append(ms)

    def part_started(self, client: str) -> None:
        with self._lock:
            c = self._client(client)
            c["active"] += 1
            c["max_active"] = max(c["max_active"], c["active"])

    def part_ended(self, client: str, start_ms: int, end_ms: int, nbytes: int, ok: bool) -> None:
        with self._lock:
            c = self._client(client)
            c["active"] -= 1
            if ok:
                c["parts"] += 1
                c["bytes"] += nbytes
                self.total_bytes += nbytes
                c["first_ms"] = start_ms if c["first_ms"] is None else min(c["first_ms"], start_ms)
                c["last_ms"] = end_ms if c["last_ms"] is None else max(c["last_ms"], end_ms)
                self.first_ms = start_ms if self.first_ms is None else min(self.first_ms, start_ms)
                self.last_ms = end_ms if self.last_ms is None else max(self.last_ms, end_ms)
            else:
                c["failed"] += 1

    def connection(self, client: str, ok: bool) -> None:
        with self._lock:
            c = self._client(client)
            c["tls_ok" if ok else "tls_failed"] += 1

    def _client(self, client: str) -> dict[str, Any]:
        if client not in self.clients:
            self.clients[client] = {
                "active": 0,
                "max_active": 0,
                "parts": 0,
                "failed": 0,
                "bytes": 0,
                "first_ms": None,
                "last_ms": None,
                "tls_ok": 0,
                "tls_failed": 0,
            }
        return self.clients[client]

    def summary_lines(self) -> list[str]:
        with self._lock:
            lines = ["---- clients (bytes of verified parts / span from first to last part) ----"]
            for client, c in sorted(self.clients.items()):
                span = ((c["last_ms"] or 0) - (c["first_ms"] or 0)) / 1000
                rate = c["bytes"] / span / 1e6 if span > 0 else 0.0
                lines.append(
                    f"  {client}: {c['parts']} parts ok, {c['failed']} failed, "
                    f"{c['bytes'] / 1e6:.1f} MB in {span:.1f} s = {rate:.2f} MB/s, "
                    f"max {c['max_active']} parts at once, "
                    f"TLS handshakes {c['tls_ok']} ok / {c['tls_failed']} failed"
                )
            if self.first_ms is not None and self.last_ms is not None:
                span = (self.last_ms - self.first_ms) / 1000
                rate = self.total_bytes / span / 1e6 if span > 0 else 0.0
                lines.append(
                    f"  TOTAL: {self.total_bytes / 1e6:.1f} MB in {span:.1f} s = {rate:.2f} MB/s "
                    f"({len(self.clients)} clients)"
                )
            if self.probe_ms or self.probe_failures:
                ordered = sorted(self.probe_ms)

                def pct(q: float) -> float:
                    return ordered[min(len(ordered) - 1, int(q * len(ordered)))] if ordered else 0.0

                lines.append(
                    f"  PROBE: {len(ordered)} answers, {self.probe_failures} failures; latency ms "
                    f"p50 {pct(0.5):.0f}, p95 {pct(0.95):.0f}, max {ordered[-1] if ordered else 0:.0f}"
                )
            return lines


# --- uploads --------------------------------------------------------------------

ID_RE = re.compile(r"^[0-9a-f]{16}$")


def strict_int(value: Any, field: str) -> int:
    """A JSON integer: not a bool, not a float (`Infinity` included), not a string."""
    if isinstance(value, bool) or not isinstance(value, int):
        raise ValueError(f"{field} must be an integer")
    return value
HEX64 = re.compile(r"^[0-9a-f]{64}$")


def safe_name(name: str) -> str:
    base = re.split(r"[\\/]", name)[-1]
    base = re.sub(r"[^A-Za-z0-9._-]", "_", base).strip("._") or "video"
    return base[:120]


class Upload:
    def __init__(self, meta: dict[str, Any], directory: Path) -> None:
        self.meta = meta
        self.directory = directory
        self.lock = threading.Lock()

    @property
    def id(self) -> str:
        return str(self.meta["id"])

    def part_path(self, n: int) -> Path:
        return self.directory / f"{self.id}.p{n:05d}"

    @property
    def final_path(self) -> Path:
        return self.directory / f"{self.id}_{safe_name(self.meta['name'])}"

    @property
    def meta_path(self) -> Path:
        return self.directory / f"{self.id}.json"

    def part_length(self, n: int) -> int:
        size = int(self.meta["size"])
        ps = int(self.meta["part_size"])
        return min(ps, size - n * ps)

    def missing(self) -> list[int]:
        got = set(self.meta["received"])
        return [n for n in range(int(self.meta["part_count"])) if n not in got]

    def save(self) -> None:
        tmp = self.meta_path.with_suffix(".json.tmp")
        tmp.write_text(json.dumps(self.meta, indent=1), encoding="utf-8")
        os.replace(tmp, self.meta_path)

    def public(self) -> dict[str, Any]:
        m = self.meta
        return {
            "id": m["id"],
            "name": m["name"],
            "size": m["size"],
            "part_size": m["part_size"],
            "part_count": m["part_count"],
            "received": sorted(m["received"]),
            "missing": self.missing(),
            "status": m["status"],
        }


class Store:
    def __init__(self, directory: Path, log: EventLog, stats: Stats) -> None:
        self.directory = directory
        self.log = log
        self.stats = stats
        self._lock = threading.Lock()
        self.uploads: dict[str, Upload] = {}
        for meta_file in sorted(directory.glob("*.json")):
            try:
                meta = json.loads(meta_file.read_text(encoding="utf-8"))
                if ID_RE.match(str(meta.get("id", ""))):
                    self.uploads[str(meta["id"])] = Upload(meta, directory)
            except (OSError, ValueError):
                continue
        if self.uploads:
            log.say(f"reloaded {len(self.uploads)} uploads from {directory}")
        # A restart during the join (or with every part already in) would leave
        # the upload stuck: nothing would ever trigger the join again.
        for up in self.uploads.values():
            if up.meta["status"] in ("receiving", "verifying") and not up.missing():
                up.meta["status"] = "verifying"
                log.event("upload_rejoin", f"UPLOAD {up.id}: all parts present, joining again", upload=up.id)
                self.verify_async(up)

    def create(self, body: dict[str, Any], client: str) -> Upload:
        # The name comes from the LAN: printable characters only (it is printed
        # on the console and written to the CSV), at most 200.
        name = "".join(ch for ch in str(body.get("name", "")) if ch.isprintable())[:200]
        size = strict_int(body["size"], "size")
        part_size = strict_int(body["part_size"], "part_size")
        part_count = strict_int(body["part_count"], "part_count")
        sha = str(body["sha256"]).lower()
        if not (0 < size <= MAX_SIZE and 0 < part_size <= MAX_PART):
            raise ValueError("size or part_size out of range")
        if not 0 < part_count <= MAX_PARTS:
            raise ValueError(f"part_count must be 1..{MAX_PARTS}")
        if part_count != -(-size // part_size):
            raise ValueError(f"part_count must be ceil(size / part_size) = {-(-size // part_size)}")
        if not HEX64.match(sha):
            raise ValueError("sha256 must be 64 lowercase hex characters")
        meta = {
            "id": secrets.token_hex(8),
            "name": name or "video",
            "size": size,
            "part_size": part_size,
            "part_count": part_count,
            "sha256": sha,
            "client": client,
            "created_ms": now_ms(),
            "first_part_ms": None,
            "last_part_ms": None,
            "received": [],
            "status": "receiving",
        }
        up = Upload(meta, self.directory)
        up.save()
        with self._lock:
            self.uploads[up.id] = up
        return up

    def get(self, upload_id: str) -> Upload | None:
        with self._lock:
            return self.uploads.get(upload_id)

    def verify_async(self, up: Upload) -> None:
        threading.Thread(target=self._verify, args=(up,), daemon=True).start()

    def _verify(self, up: Upload) -> None:
        try:
            self._join(up)
        except Exception as exc:  # noqa: BLE001 - any failure must be visible, not a stuck upload
            with up.lock:
                up.meta["status"] = "error"
                up.save()
            self.log.event(
                "upload_error",
                f"UPLOAD {up.id} ERROR while joining: {type(exc).__name__}: {exc}",
                upload=up.id,
                detail=f"{type(exc).__name__}: {exc}",
            )

    def _join(self, up: Upload) -> None:
        """Joins the parts in order into the final file, hashing on the way."""
        start = time.monotonic()
        digest = hashlib.sha256()
        joining = self.directory / f"{up.id}.joining"
        with open(joining, "wb") as out:
            for n in range(int(up.meta["part_count"])):
                with open(up.part_path(n), "rb") as f:
                    while block := f.read(8 * CHUNK):
                        digest.update(block)
                        out.write(block)
        ok = digest.hexdigest() == up.meta["sha256"]
        with up.lock:
            up.meta["status"] = "complete" if ok else "corrupt"
            if ok:
                os.replace(joining, up.final_path)
                for n in range(int(up.meta["part_count"])):
                    up.part_path(n).unlink(missing_ok=True)
            up.save()
        m = up.meta
        span = ((m["last_part_ms"] or 0) - (m["first_part_ms"] or 0)) / 1000
        rate = m["size"] / span / 1e6 if span > 0 else 0.0
        self.log.event(
            "upload_complete" if ok else "upload_corrupt",
            f"UPLOAD {up.id} {'COMPLETE, sha256 OK' if ok else 'CORRUPT: sha256 differs'}: "
            f"{m['name']} {m['size'] / 1e6:.1f} MB, {m['part_count']} parts, "
            f"{span:.1f} s from first to last part = {rate:.2f} MB/s "
            f"(joined and hashed in {time.monotonic() - start:.1f} s)",
            client=m["client"],
            upload=up.id,
            bytes=m["size"],
            duration_s=f"{span:.3f}",
            mbps=f"{rate:.3f}",
            detail=str(up.final_path if ok else joining),
        )
        for line in self.stats.summary_lines():
            self.log.say(line)


# --- HTTP -----------------------------------------------------------------------


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "CutmanSpike/0"
    sys_version = ""
    server: SpikeServer

    def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
        pass  # our own log only

    @property
    def client(self) -> str:
        return str(self.client_address[0])

    def send_json(self, code: int, payload: dict[str, Any], close: bool = False) -> None:
        body = json.dumps(payload).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        if close:
            self.send_header("Connection", "close")
            self.close_connection = True
        self.end_headers()
        self.wfile.write(body)

    def refuse(self, code: int, reason: str, body_left: int = 0) -> None:
        """An error answer. A body that was not read is drained first (up to
        one part), so the client reads a clean answer instead of a reset
        connection; a bigger or unknown body closes the connection."""
        close = body_left > MAX_PART
        if 0 < body_left <= MAX_PART:
            try:
                left = body_left
                while left > 0:
                    block = self.rfile.read(min(CHUNK, left))
                    if not block:
                        break
                    left -= len(block)
                close = left > 0
            except OSError:
                close = True
        self.server.log.event(
            "refused",
            f"{self.client} {self.command} {self.path} -> {code} {reason}",
            client=self.client,
            conn=self.server.conn_id(),
            http=code,
            detail=reason,
        )
        try:
            self.send_json(code, {"error": reason}, close=close)
        except OSError:
            self.close_connection = True

    def content_length(self) -> int | None:
        raw = self.headers.get("Content-Length")
        if raw is None or not raw.isdigit():
            return None
        return int(raw)

    def read_json(self) -> dict[str, Any] | None:
        length = self.content_length()
        if length is None or length > 65536:
            return None
        try:
            data = json.loads(self.rfile.read(length) or b"{}")
        except ValueError:
            return None
        return data if isinstance(data, dict) else None

    # routes

    def do_GET(self) -> None:  # noqa: N802
        if self.path == "/health":
            self.server.log.event("health", f"{self.client} GET /health", client=self.client, http=200)
            self.send_json(200, {"ok": True, "server": "cutman-spike", "time_ms": now_ms()})
            return
        m = re.fullmatch(r"/u/([0-9a-f]{16})", self.path)
        if m:
            up = self.server.store.get(m.group(1))
            if up is None:
                self.refuse(404, "unknown upload")
                return
            with up.lock:
                payload = up.public()
            self.server.log.event(
                "status",
                f"{self.client} GET /u/{up.id}: {len(payload['received'])}/{payload['part_count']} "
                f"parts, {payload['status']}",
                client=self.client,
                upload=up.id,
                http=200,
                detail=f"missing={payload['missing']}",
            )
            self.send_json(200, payload)
            return
        self.refuse(404, "no such route")

    def do_POST(self) -> None:  # noqa: N802
        if self.path != "/u":
            self.refuse(404, "no such route", self.content_length() or 0)
            return
        body = self.read_json()
        if body is None:
            self.refuse(400, "JSON body required", MAX_PART + 1)
            return
        try:
            up = self.server.store.create(body, self.client)
        except (KeyError, TypeError, ValueError, OverflowError) as exc:
            self.refuse(400, f"bad upload: {exc}")
            return
        m = up.meta
        self.server.log.event(
            "upload_open",
            f"{self.client} OPEN {up.id}: {m['name']} {m['size'] / 1e6:.1f} MB in "
            f"{m['part_count']} parts of {m['part_size'] / 1e6:.0f} MB",
            client=self.client,
            upload=up.id,
            bytes=m["size"],
            http=200,
            detail=f"part_size={m['part_size']} part_count={m['part_count']}",
        )
        self.send_json(200, {"id": up.id})

    def do_PUT(self) -> None:  # noqa: N802
        length = self.content_length()
        m = re.fullmatch(r"/u/([0-9a-f]{16})/p/(\d{1,4})", self.path)  # 0..9999 = MAX_PARTS
        if not m:
            self.refuse(404, "no such route", MAX_PART + 1 if length is None else length)
            return
        up = self.server.store.get(m.group(1))
        n = int(m.group(2))
        if up is None:
            self.refuse(404, "unknown upload", MAX_PART + 1 if length is None else length)
            return
        if length is None:
            self.refuse(411, "Content-Length required", MAX_PART + 1)
            return
        if not 0 <= n < int(up.meta["part_count"]):
            self.refuse(404, f"part {n} out of range", length)
            return
        expected = up.part_length(n)
        if length != expected:
            self.refuse(400, f"part {n} must be {expected} bytes, got {length}", length)
            return
        want = (self.headers.get("X-Part-SHA256") or "").lower()
        if not HEX64.match(want):
            self.refuse(400, "X-Part-SHA256 (64 hex) required", length)
            return
        with up.lock:
            duplicate = n in up.meta["received"]
        self.receive_part(up, n, length, want, duplicate)

    def receive_part(self, up: Upload, n: int, length: int, want: str, duplicate: bool) -> None:
        client = self.client
        conn = self.server.conn_id()
        stats = self.server.stats
        stats.part_started(client)
        start_ms = now_ms()
        t0 = time.monotonic()
        digest = hashlib.sha256()
        got = 0
        ok = False
        # Each attempt has its own temporary file: two connections sending the
        # same part never write into each other.
        tmp = self.server.store.directory / f"{up.id}.p{n:05d}.{conn}.tmp"
        try:
            handle = None if duplicate else open(tmp, "wb")
            try:
                throttle = self.server.throttle_bps
                while got < length:
                    block = self.rfile.read(min(CHUNK if not throttle else 256 * 1024, length - got))
                    if not block:
                        break
                    digest.update(block)
                    if handle is not None:
                        handle.write(block)
                    got += len(block)
                    if throttle:
                        ahead = got / throttle - (time.monotonic() - t0)
                        if ahead > 0:
                            time.sleep(ahead)
            finally:
                if handle is not None:
                    handle.close()
        except (OSError, TimeoutError) as exc:
            secs = time.monotonic() - t0
            stats.part_ended(client, start_ms, now_ms(), got, ok=False)
            tmp.unlink(missing_ok=True)
            self.server.log.event(
                "part_aborted",
                f"{client} PART {up.id}/{n} ABORTED after {got / 1e6:.1f}/{length / 1e6:.1f} MB "
                f"in {secs:.1f} s: {type(exc).__name__}",
                client=client,
                conn=conn,
                upload=up.id,
                part=n,
                bytes=got,
                duration_s=f"{secs:.3f}",
                detail=f"{type(exc).__name__}: {exc}",
            )
            self.close_connection = True
            return
        secs = max(time.monotonic() - t0, 1e-6)
        end_ms = now_ms()
        rate = got / secs / 1e6
        if got < length:
            stats.part_ended(client, start_ms, end_ms, got, ok=False)
            tmp.unlink(missing_ok=True)
            self.server.log.event(
                "part_aborted",
                f"{client} PART {up.id}/{n} ABORTED: connection closed after "
                f"{got / 1e6:.1f}/{length / 1e6:.1f} MB",
                client=client,
                conn=conn,
                upload=up.id,
                part=n,
                bytes=got,
                duration_s=f"{secs:.3f}",
                detail="eof",
            )
            self.close_connection = True
            return
        if digest.hexdigest() != want:
            stats.part_ended(client, start_ms, end_ms, got, ok=False)
            tmp.unlink(missing_ok=True)
            self.server.log.event(
                "part_bad_hash",
                f"{client} PART {up.id}/{n} BAD HASH ({got / 1e6:.1f} MB)",
                client=client,
                conn=conn,
                upload=up.id,
                part=n,
                bytes=got,
                duration_s=f"{secs:.3f}",
                mbps=f"{rate:.3f}",
                http=422,
            )
            self.send_json(422, {"error": "part sha256 mismatch", "part": n})
            return
        ok = True
        complete_now = False
        with up.lock:
            if not duplicate and n in up.meta["received"]:
                duplicate = True  # the same part finished first on another connection
            if duplicate:
                tmp.unlink(missing_ok=True)
            else:
                os.replace(tmp, up.part_path(n))
                up.meta["received"].append(n)
                meta = up.meta
                meta["first_part_ms"] = (
                    start_ms if meta["first_part_ms"] is None else min(meta["first_part_ms"], start_ms)
                )
                meta["last_part_ms"] = end_ms
                if len(meta["received"]) == meta["part_count"] and meta["status"] == "receiving":
                    meta["status"] = "verifying"
                    complete_now = True
                up.save()
            received = len(up.meta["received"])
            status = up.meta["status"]
        stats.part_ended(client, start_ms, end_ms, got, ok=not duplicate)
        self.server.log.event(
            "part_duplicate" if duplicate else "part_ok",
            f"{client} PART {up.id}/{n}{' (duplicate, not written)' if duplicate else ''} "
            f"{got / 1e6:.1f} MB in {secs:.2f} s = {rate:.2f} MB/s "
            f"[{received}/{up.meta['part_count']}]",
            client=client,
            conn=conn,
            upload=up.id,
            part=n,
            bytes=got,
            duration_s=f"{secs:.3f}",
            mbps=f"{rate:.3f}",
            http=200,
        )
        self.send_json(
            200,
            {"part": n, "duplicate": duplicate, "received": received, "status": status},
            close=self.server.no_keepalive,
        )
        if complete_now:
            self.server.store.verify_async(up)


class SpikeServer(socketserver.ThreadingMixIn, socketserver.TCPServer):
    """TLS in the connection's own thread; one thread per connection."""

    daemon_threads = True
    allow_reuse_address = os.name != "nt"  # on Windows it would let 2 servers share the port
    request_queue_size = 64

    def __init__(
        self,
        address: tuple[str, int],
        context: ssl.SSLContext,
        store: Store,
        log: EventLog,
        stats: Stats,
    ) -> None:
        self.context = context
        self.throttle_bps = 0.0
        self.no_keepalive = False
        self.store = store
        self.log = log
        self.stats = stats
        self._local = threading.local()
        self._next_conn = 0
        self._conn_lock = threading.Lock()
        super().__init__(address, Handler)

    def conn_id(self) -> int:
        return int(getattr(self._local, "conn", 0))

    def finish_request(self, request: Any, client_address: Any) -> None:
        with self._conn_lock:
            self._next_conn += 1
            conn = self._next_conn
        self._local.conn = conn
        client = str(client_address[0])
        request.settimeout(SOCKET_TIMEOUT)
        t0 = time.monotonic()
        try:
            tls = self.context.wrap_socket(request, server_side=True)
        except (OSError, ssl.SSLError) as exc:
            self.stats.connection(client, ok=False)
            # A phone that refuses the pin aborts the handshake: this line is
            # the server-side trace of a rejected (or unanswered) challenge.
            self.log.event(
                "tls_failed",
                f"{client} TLS handshake failed (conn {conn}): {type(exc).__name__}: {exc}",
                client=client,
                conn=conn,
                duration_s=f"{time.monotonic() - t0:.3f}",
                detail=f"{type(exc).__name__}: {exc}",
            )
            return
        self.stats.connection(client, ok=True)
        self.log.event(
            "tls_ok",
            f"{client} TLS {tls.version()} conn {conn}"
            f"{' (session resumed)' if tls.session_reused else ''} "
            f"in {time.monotonic() - t0:.2f} s",
            client=client,
            conn=conn,
            duration_s=f"{time.monotonic() - t0:.3f}",
            detail=f"{tls.version()} {tls.cipher()[0] if tls.cipher() else ''} "
            f"reused={tls.session_reused}",
        )
        try:
            Handler(tls, client_address, self)
        except (OSError, ssl.SSLError) as exc:
            self.log.event(
                "conn_error",
                None,
                client=client,
                conn=conn,
                detail=f"{type(exc).__name__}: {exc}",
            )
        finally:
            try:
                tls.close()
            except OSError:
                pass
            self.log.event("conn_closed", None, client=client, conn=conn)

    def handle_error(self, request: Any, client_address: Any) -> None:
        self.log.event("server_error", None, client=str(client_address[0]), detail=repr(sys.exc_info()[1]))


def run_probe(url: str, log: EventLog, stats: Stats, stop: threading.Event) -> None:
    """Risk 5: GET `url` once a second and log the latency, so "is the regia
    page still responsive" is a number (for example the CutManAI page's
    `http://127.0.0.1:8000/api/queue`, polled like the page does). Plain
    http only (checked in main): the regia page is http on loopback."""
    while not stop.wait(1.0):
        t0 = time.monotonic()
        try:
            with urllib.request.urlopen(url, timeout=10) as answer:  # noqa: S310
                answer.read()
                code = answer.status
            ms = (time.monotonic() - t0) * 1000
            stats.probe(ms)
            log.event("probe", None, duration_s=f"{ms / 1000:.4f}", http=code, detail=url)
        except urllib.error.HTTPError as exc:
            # An answer all the same (e.g. no evening open): its time counts.
            ms = (time.monotonic() - t0) * 1000
            stats.probe(ms)
            log.event("probe", None, duration_s=f"{ms / 1000:.4f}", http=exc.code, detail=url)
        except (OSError, ValueError) as exc:
            stats.probe(None)
            log.event("probe_failed", None, detail=f"{url}: {type(exc).__name__}: {exc}")


def make_context(cert: Path, key: Path) -> ssl.SSLContext:
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.load_cert_chain(cert, key)
    return context


def start_server(
    directory: Path, port: int, bind: str, quiet: bool = False
) -> tuple[SpikeServer, str, EventLog, Stats]:
    directory.mkdir(parents=True, exist_ok=True)
    ips = lan_ipv4()
    cert, key, pin = ensure_identity(HERE if not quiet else directory, ips)
    log = EventLog(directory / "events.csv", quiet=quiet)
    stats = Stats()
    store = Store(directory, log, stats)
    server = SpikeServer((bind, port), make_context(cert, key), store, log, stats)
    return server, pin, log, stats


# --- self-test ------------------------------------------------------------------


class PinnedClient:
    """A client that checks the pin BEFORE sending anything (like the app)."""

    def __init__(self, port: int, pin: str) -> None:
        self.port = port
        self.pin = pin
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE  # trust = the pin, checked below
        self.ctx = ctx
        self.conn: http.client.HTTPSConnection | None = None

    def _connect(self) -> http.client.HTTPSConnection:
        if self.conn is None:
            conn = http.client.HTTPSConnection("127.0.0.1", self.port, context=self.ctx, timeout=30)
            conn.connect()
            der = conn.sock.getpeercert(binary_form=True) if conn.sock else None
            if der is None or pin_of_der_cert(der) != self.pin:
                conn.close()
                raise ssl.SSLError("pin mismatch: refused before sending")
            self.conn = conn
        return self.conn

    def request(
        self, method: str, path: str, body: bytes | None = None, headers: dict[str, str] | None = None
    ) -> tuple[int, dict[str, Any]]:
        conn = self._connect()
        conn.request(method, path, body=body, headers=headers or {})
        resp = conn.getresponse()
        data = resp.read()
        if resp.getheader("Connection", "").lower() == "close":
            conn.close()
            self.conn = None
        return resp.status, (json.loads(data) if data else {})

    def close(self) -> None:
        if self.conn is not None:
            self.conn.close()
            self.conn = None


def selftest() -> int:
    failures = 0

    def check(name: str, cond: bool, detail: str = "") -> None:
        nonlocal failures
        print(f"{'PASS' if cond else 'FAIL'}  {name}{('  ' + detail) if detail and not cond else ''}")
        if not cond:
            failures += 1

    with tempfile.TemporaryDirectory(prefix="cutman-spike-selftest-") as tmp:
        out = Path(tmp)
        server, pin, log, _stats = start_server(out, 0, "127.0.0.1", quiet=True)
        port = server.server_address[1]
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            check("pin is 43 base64url chars", re.fullmatch(r"[A-Za-z0-9_-]{43}", pin) is not None, pin)

            bad = PinnedClient(port, "A" * 43)
            try:
                bad.request("GET", "/health")
                check("wrong pin refused before any request", False)
            except ssl.SSLError:
                check("wrong pin refused before any request", True)

            raw = socket.create_connection(("127.0.0.1", port), timeout=5)
            raw.sendall(b"GET /health HTTP/1.0\r\n\r\n")  # plain HTTP on the TLS port
            try:
                raw.recv(100)
            except OSError:
                pass  # the server drops it (Windows: a reset)
            raw.close()

            client = PinnedClient(port, pin)
            status, body = client.request("GET", "/health")
            check("GET /health over TLS with pin", status == 200 and body.get("ok") is True, str(body))
            tls_version = client.conn.sock.version() if client.conn and client.conn.sock else None
            check("TLS >= 1.2", tls_version in ("TLSv1.2", "TLSv1.3"), str(tls_version))

            rng = random.Random(16)
            size = 5 * CHUNK + 123_457  # last part is partial
            part_size = CHUNK
            data = rng.randbytes(size)
            count = -(-size // part_size)
            parts = [data[i * part_size : (i + 1) * part_size] for i in range(count)]
            status, body = client.request(
                "POST",
                "/u",
                json.dumps(
                    {
                        "name": "../selftest clip.mov",
                        "size": size,
                        "part_size": part_size,
                        "part_count": count,
                        "sha256": hashlib.sha256(data).hexdigest(),
                    }
                ).encode(),
                {"Content-Type": "application/json"},
            )
            check("POST /u opens an upload", status == 200 and "id" in body, str(body))
            uid = body.get("id", "")

            def put_raw(c: PinnedClient, upload: str, n: int) -> int:
                code, _ = c.request("PUT", f"/u/{upload}/p/{n}", b"x", {"X-Part-SHA256": "0" * 64})
                return code

            status, _ = client.request(
                "POST",
                "/u",
                json.dumps(
                    {"name": "x", "size": size, "part_size": part_size, "part_count": 2, "sha256": "0" * 64}
                ).encode(),
            )
            check("POST /u with a wrong part_count -> 400", status == 400)

            def open_upload(body: dict[str, Any]) -> int:
                code, _ = client.request("POST", "/u", json.dumps(body).encode())
                return code

            check(
                f"POST /u with more than {MAX_PARTS} parts -> 400",
                open_upload(
                    {"name": "x", "size": MAX_PARTS + 1, "part_size": 1, "part_count": MAX_PARTS + 1, "sha256": "0" * 64}
                )
                == 400,
            )
            code_inf, _ = client.request(
                "POST",
                "/u",
                b'{"name": "x", "size": Infinity, "part_size": 1048576, "part_count": 1, "sha256": "' + b"0" * 64 + b'"}',
            )
            check("POST /u with size Infinity -> 400", code_inf == 400)
            check(
                "POST /u with a string size -> 400",
                open_upload({"name": "x", "size": "5", "part_size": 1, "part_count": 5, "sha256": "0" * 64}) == 400,
            )
            check("part number past the route bound -> 404", put_raw(client, uid, 10_000) == 404)

            def put(c: PinnedClient, n: int, payload: bytes, sha: str | None = None) -> int:
                code, _ = c.request(
                    "PUT",
                    f"/u/{uid}/p/{n}",
                    payload,
                    {"X-Part-SHA256": sha or hashlib.sha256(payload).hexdigest()},
                )
                return code

            check("bad part hash -> 422", put(client, 0, parts[0], "f" * 64) == 422)
            check("wrong part length -> 400", put(client, 1, parts[1][:-1]) == 400)
            check("part out of range -> 404", put(client, count, b"x") == 404)

            order = list(range(count))
            rng.shuffle(order)
            first, rest = order[:2], order[2:]
            for n in first:
                check(f"part {n} accepted", put(client, n, parts[n]) == 200)
            status, body = client.request("GET", f"/u/{uid}")
            check(
                "GET /u/{id} lists the missing parts",
                status == 200 and sorted(body["missing"]) == sorted(rest),
                str(body),
            )
            check("a duplicate part is accepted and not rewritten", put(client, first[0], parts[first[0]]) == 200)

            same = rest.pop()  # the same part on two connections at once
            codes: list[int] = []

            def same_part() -> None:
                c = PinnedClient(port, pin)
                try:
                    codes.append(put(c, same, parts[same]))
                finally:
                    c.close()

            pair = [threading.Thread(target=same_part) for _ in range(2)]
            for t in pair:
                t.start()
            for t in pair:
                t.join()
            check("the same part on two connections at once: both 200", codes == [200, 200], str(codes))

            results: dict[int, int] = {}

            def worker(ns: list[int]) -> None:
                c = PinnedClient(port, pin)
                try:
                    for k in ns:
                        results[k] = put(c, k, parts[k])
                finally:
                    c.close()

            threads = [threading.Thread(target=worker, args=(rest[i::3],)) for i in range(3)]
            for t in threads:
                t.start()
            for t in threads:
                t.join()
            check("remaining parts on 3 parallel connections", all(v == 200 for v in results.values()), str(results))

            final: dict[str, Any] = {}
            for _ in range(100):
                _, final = client.request("GET", f"/u/{uid}")
                if final.get("status") in ("complete", "corrupt"):
                    break
                time.sleep(0.05)
            check("full sha256 verified -> complete", final.get("status") == "complete", str(final))
            files = list(out.glob(f"{uid}_*"))
            check(
                "final file is byte-identical, name sanitised",
                len(files) == 1 and files[0].read_bytes() == data and ".." not in files[0].name,
                str(files),
            )
            leftovers = [f.name for f in out.iterdir() if f.suffix in (".tmp", ".joining") or ".p0" in f.name]
            check("no part or temporary file left", leftovers == [], str(leftovers))

            # a server restart with every part in but the join not done: the
            # reload joins again instead of leaving the upload stuck
            small = rng.randbytes(3000)
            stuck = server.store.create(
                {
                    "name": "bell\x07\x1b[31mred.mov",
                    "size": 3000,
                    "part_size": 1000,
                    "part_count": 3,
                    "sha256": hashlib.sha256(small).hexdigest(),
                },
                "127.0.0.1",
            )
            check(
                "control characters stripped from the name",
                all(ch.isprintable() for ch in stuck.meta["name"]),
                repr(stuck.meta["name"]),
            )
            for n in range(3):
                stuck.part_path(n).write_bytes(small[n * 1000 : (n + 1) * 1000])
            stuck.meta["received"] = [0, 1, 2]
            stuck.meta["status"] = "verifying"
            stuck.save()
            reloaded = Store(out, log, _stats)
            again = reloaded.get(stuck.id)
            for _ in range(100):
                if again is not None and again.meta["status"] != "verifying":
                    break
                time.sleep(0.05)
            check(
                "an upload stuck in the join is joined again on reload",
                again is not None and again.meta["status"] == "complete" and again.final_path.exists(),
                str(again.meta["status"] if again else None),
            )
            client.close()

            with (out / "events.csv").open(encoding="utf-8") as f:
                events = {row["event"] for row in csv.DictReader(f)}
            check(
                "events.csv records TLS, parts, refusals and completion",
                {"tls_ok", "tls_failed", "part_ok", "part_bad_hash", "refused", "upload_complete"} <= events,
                str(sorted(events)),
            )
        finally:
            server.shutdown()
            server.server_close()
            log.close()
    print("SELFTEST " + ("OK" if failures == 0 else f"FAILED ({failures})"))
    return 0 if failures == 0 else 1


# --- main -----------------------------------------------------------------------


def main() -> int:
    parser = argparse.ArgumentParser(description="CutManAI M0 spike server (throwaway, LAN only).")
    parser.add_argument("--port", type=int, default=8711)
    parser.add_argument("--dir", type=Path, help="output folder (received files, events.csv)")
    parser.add_argument("--bind", default="0.0.0.0", help="address to listen on (default: all)")
    parser.add_argument("--selftest", action="store_true", help="upload a few MB to itself and exit")
    parser.add_argument(
        "--throttle-mbps", type=float, default=0.0, help="cap every connection at this many MB/s (0 = no cap)"
    )
    parser.add_argument(
        "--probe",
        metavar="URL",
        help="GET this URL every second and log its latency (risk 5: is the regia page still responsive?)",
    )
    parser.add_argument(
        "--no-keepalive",
        action="store_true",
        help="close the connection after every part: each part needs a new TLS handshake (risk 1)",
    )
    args = parser.parse_args()
    if args.selftest:
        return selftest()
    if args.dir is None:
        parser.error("--dir is required (where the received files and events.csv go)")
    if args.probe is not None and not args.probe.startswith("http://"):
        parser.error("--probe takes an http:// URL (the regia page, e.g. http://127.0.0.1:8000/api/queue)")

    server, pin, log, stats = start_server(args.dir.resolve(), args.port, args.bind)
    server.throttle_bps = args.throttle_mbps * 1e6
    server.no_keepalive = args.no_keepalive
    port = server.server_address[1]
    ips = lan_ipv4()
    local = local_hostname()
    log.say("=" * 72)
    log.say("CutManAI M0 SPIKE SERVER - throwaway, NO authentication: private LAN only")
    log.say(f"output : {args.dir.resolve()}  (events.csv)")
    log.say(f"port   : {port}")
    log.say(
        f"tests  : throttle {args.throttle_mbps or 'off'} MB/s per connection, "
        f"keep-alive {'OFF (new TLS handshake per part)' if args.no_keepalive else 'on'}"
    )
    log.say(f"pin    : {pin}")
    for ip in ips or ["(no LAN address found)"]:
        log.say(f"IP     : {ip}")
    log.say(f".local : {local}  (may or may not resolve: that is part of risk 3)")
    log.say("paste in the app (Impostazioni > Incolla riga del server):")
    for host in [*ips[:1], local]:
        log.say(f"  {URL_SCHEME}://{host}:{port}?pin={pin}")
    log.say("Ctrl+C stops the server and prints the per-client summary")
    log.say("=" * 72)
    probe_stop = threading.Event()
    if args.probe:
        log.say(f"probe  : GET {args.probe} every second (latency in events.csv, summary at the end)")
        threading.Thread(target=run_probe, args=(args.probe, log, stats, probe_stop), daemon=True).start()
    log.event(
        "server_start",
        None,
        detail=f"port={port} pin={pin} ips={ips} local={local} "
        f"throttle_mbps={args.throttle_mbps} no_keepalive={args.no_keepalive}",
    )
    try:
        server.serve_forever(poll_interval=0.5)
    except KeyboardInterrupt:
        pass
    finally:
        probe_stop.set()
        server.server_close()
        for line in stats.summary_lines():
            log.say(line)
        log.event("server_stop", None)
        log.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
