"""Local HTTP server and REST API for WinMac Explorer."""

from __future__ import annotations

import argparse
import json
import mimetypes
import os
import sys
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from urllib.parse import parse_qs, urlparse

from explorer import fs_ops
from explorer.config import ConfigManager
from explorer.indexer import FileIndexer

STATIC_DIR = Path(__file__).resolve().parent / "static"


class ExplorerApp:
    """Shared application state injected into HTTP handlers."""

    def __init__(self, config_mgr: ConfigManager, indexer: FileIndexer) -> None:
        self.config_mgr = config_mgr
        self.indexer = indexer


class ExplorerHandler(BaseHTTPRequestHandler):
    """Handles static UI assets and JSON/media API endpoints."""

    app: ExplorerApp  # Set on subclass via factory
    protocol_version = "HTTP/1.1"

    def log_message(self, format: str, *args: Any) -> None:
        # Suppress noisy per-request logs unless DEBUG_HTTP=1
        if os.environ.get("DEBUG_HTTP") == "1":
            super().log_message(format, *args)

    def _send_json(self, payload: Any, status: int = HTTPStatus.OK) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _send_error_json(self, message: str, status: int = HTTPStatus.BAD_REQUEST) -> None:
        self._send_json({"error": message}, status=status)

    def _read_json_body(self) -> dict[str, Any]:
        length = int(self.headers.get("Content-Length", "0") or "0")
        if length <= 0:
            return {}
        raw = self.rfile.read(length)
        data = json.loads(raw.decode("utf-8"))
        return data if isinstance(data, dict) else {}

    def _serve_static(self, rel_path: str) -> None:
        clean = rel_path.lstrip("/") or "index.html"
        target = (STATIC_DIR / clean).resolve()
        if not str(target).startswith(str(STATIC_DIR.resolve())) or not target.is_file():
            self.send_error(HTTPStatus.NOT_FOUND, "Not Found")
            return
        mime, _ = mimetypes.guess_type(str(target))
        content = target.read_bytes()
        self.send_response(HTTPStatus.OK)
        self.send_header("Content-Type", mime or "application/octet-stream")
        self.send_header("Content-Length", str(len(content)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(content)

    def _serve_raw_file(self, raw_path: str) -> None:
        target = fs_ops.normalize_path(raw_path)
        if not os.path.isfile(target):
            self.send_error(HTTPStatus.NOT_FOUND, "File not found")
            return
        mime, _ = mimetypes.guess_type(target)
        file_size = os.path.getsize(target)
        range_header = self.headers.get("Range")

        try:
            if range_header and range_header.startswith("bytes="):
                spec = range_header[6:].split(",")[0].strip()
                start_s, end_s = spec.split("-", 1)
                start = int(start_s) if start_s else 0
                end = int(end_s) if end_s else file_size - 1
                end = min(end, file_size - 1)
                if start > end or start < 0:
                    self.send_error(HTTPStatus.REQUESTED_RANGE_NOT_SATISFIABLE)
                    return
                chunk_len = end - start + 1
                self.send_response(HTTPStatus.PARTIAL_CONTENT)
                self.send_header("Content-Type", mime or "application/octet-stream")
                self.send_header("Content-Range", f"bytes {start}-{end}/{file_size}")
                self.send_header("Accept-Ranges", "bytes")
                self.send_header("Content-Length", str(chunk_len))
                self.end_headers()
                with open(target, "rb") as fh:
                    fh.seek(start)
                    remaining = chunk_len
                    while remaining > 0:
                        buf = fh.read(min(65536, remaining))
                        if not buf:
                            break
                        self.wfile.write(buf)
                        remaining -= len(buf)
            else:
                self.send_response(HTTPStatus.OK)
                self.send_header("Content-Type", mime or "application/octet-stream")
                self.send_header("Accept-Ranges", "bytes")
                self.send_header("Content-Length", str(file_size))
                self.end_headers()
                with open(target, "rb") as fh:
                    while True:
                        buf = fh.read(65536)
                        if not buf:
                            break
                        self.wfile.write(buf)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_GET(self) -> None:
        parsed = urlparse(self.path)
        route = parsed.path
        qs = parse_qs(parsed.query)

        def q1(key: str, default: str = "") -> str:
            vals = qs.get(key)
            return vals[0] if vals else default

        def qbool(key: str, default: bool = False) -> bool:
            val = q1(key, "")
            if not val:
                return default
            return val.lower() in ("1", "true", "yes", "on")

        try:
            if route == "/api/init":
                cfg = self.app.config_mgr.get()
                self._send_json(
                    {
                        "home": str(Path.home()),
                        "config": cfg,
                        "drives": fs_ops.list_drives(),
                        "index_status": self.app.indexer.get_status(),
                    }
                )
                return

            if route == "/api/list":
                target = q1("path", str(Path.home()))
                include_hidden = qbool(
                    "include_hidden",
                    bool(self.app.config_mgr.get().get("include_hidden", False)),
                )
                data = fs_ops.list_directory(
                    target,
                    include_hidden=include_hidden,
                    sort_by=q1("sort_by", "name"),
                    sort_dir=q1("sort_dir", "asc"),
                )
                self._send_json(data)
                return

            if route == "/api/tree":
                target = q1("path", "/")
                include_hidden = qbool(
                    "include_hidden",
                    bool(self.app.config_mgr.get().get("include_hidden", False)),
                )
                self._send_json(
                    {
                        "path": target,
                        "folders": fs_ops.list_subfolders(
                            target, include_hidden=include_hidden
                        ),
                    }
                )
                return

            if route == "/api/drives":
                self._send_json({"drives": fs_ops.list_drives()})
                return

            if route == "/api/search":
                query = q1("q", "")
                scope = q1("scope", "all")
                current_dir = q1("dir", "") or None
                limit = max(1, min(1000, int(q1("limit", "300") or "300")))
                include_hidden = qbool(
                    "include_hidden",
                    bool(self.app.config_mgr.get().get("include_hidden", False)),
                )
                result = self.app.indexer.search(
                    query=query,
                    scope=scope,
                    current_dir=current_dir,
                    limit=limit,
                    include_hidden=include_hidden,
                    sort_by=q1("sort_by", "relevance"),
                    sort_dir=q1("sort_dir", "asc"),
                    content_search=qbool("content_search", False),
                )
                self._send_json(result)
                return

            if route == "/api/preview":
                target = q1("path", "")
                if not target:
                    self._send_error_json("path parametresi gerekli")
                    return
                self._send_json(fs_ops.get_preview(target))
                return

            if route == "/api/raw":
                target = q1("path", "")
                if not target:
                    self.send_error(HTTPStatus.BAD_REQUEST, "Missing path")
                    return
                self._serve_raw_file(target)
                return

            if route == "/api/index/status":
                self._send_json(self.app.indexer.get_status())
                return

            if route == "/api/config":
                self._send_json(self.app.config_mgr.get())
                return

            if route.startswith("/api/"):
                self._send_error_json("Bilinmeyen endpoint", HTTPStatus.NOT_FOUND)
                return

            self._serve_static(route)
        except FileNotFoundError as exc:
            self._send_error_json(str(exc), HTTPStatus.NOT_FOUND)
        except PermissionError as exc:
            self._send_error_json(str(exc), HTTPStatus.FORBIDDEN)
        except Exception as exc:
            self._send_error_json(str(exc), HTTPStatus.INTERNAL_SERVER_ERROR)

    def do_POST(self) -> None:
        parsed = urlparse(self.path)
        route = parsed.path

        try:
            body = self._read_json_body()

            if route == "/api/index/scan":
                rebuild = bool(body.get("rebuild", False))
                started = self.app.indexer.start_scan(force_rebuild=rebuild)
                self._send_json(
                    {"started": started, "status": self.app.indexer.get_status()}
                )
                return

            if route == "/api/index/stop":
                self.app.indexer.stop_scan()
                self._send_json({"status": self.app.indexer.get_status()})
                return

            if route == "/api/config":
                updated = self.app.config_mgr.update(body)
                if body.get("rescan"):
                    self.app.indexer.start_scan(force_rebuild=False)
                self._send_json(updated)
                return

            if route == "/api/fs/mkdir":
                res = fs_ops.create_folder(
                    str(body.get("parent", "")),
                    str(body.get("name", "")),
                    self.app.indexer,
                )
                self._send_json(res)
                return

            if route == "/api/fs/mkfile":
                res = fs_ops.create_file(
                    str(body.get("parent", "")),
                    str(body.get("name", "")),
                    self.app.indexer,
                )
                self._send_json(res)
                return

            if route == "/api/fs/rename":
                res = fs_ops.rename_item(
                    str(body.get("path", "")),
                    str(body.get("new_name", "")),
                    self.app.indexer,
                )
                self._send_json(res)
                return

            if route == "/api/fs/copy":
                created = fs_ops.copy_items(
                    list(body.get("paths", [])),
                    str(body.get("dest_dir", "")),
                    self.app.indexer,
                )
                self._send_json({"created": created})
                return

            if route == "/api/fs/move":
                moved = fs_ops.move_items(
                    list(body.get("paths", [])),
                    str(body.get("dest_dir", "")),
                    self.app.indexer,
                )
                self._send_json({"moved": moved})
                return

            if route == "/api/fs/trash":
                trashed = fs_ops.trash_items(
                    list(body.get("paths", [])), self.app.indexer
                )
                self._send_json({"trashed": trashed})
                return

            if route == "/api/fs/open":
                fs_ops.open_in_macos(
                    str(body.get("path", "")), str(body.get("action", "open"))
                )
                self._send_json({"ok": True})
                return

            self._send_error_json("Bilinmeyen endpoint", HTTPStatus.NOT_FOUND)
        except FileNotFoundError as exc:
            self._send_error_json(str(exc), HTTPStatus.NOT_FOUND)
        except FileExistsError as exc:
            self._send_error_json(str(exc), HTTPStatus.CONFLICT)
        except PermissionError as exc:
            self._send_error_json(str(exc), HTTPStatus.FORBIDDEN)
        except ValueError as exc:
            self._send_error_json(str(exc), HTTPStatus.BAD_REQUEST)
        except Exception as exc:
            self._send_error_json(str(exc), HTTPStatus.INTERNAL_SERVER_ERROR)


def create_server(
    host: str = "127.0.0.1",
    port: int = 8765,
    config_mgr: ConfigManager | None = None,
    indexer: FileIndexer | None = None,
    auto_scan: bool = True,
) -> ThreadingHTTPServer:
    cfg = config_mgr or ConfigManager()
    idx = indexer or FileIndexer(cfg)
    app = ExplorerApp(cfg, idx)

    class BoundHandler(ExplorerHandler):
        pass

    BoundHandler.app = app
    server = ThreadingHTTPServer((host, port), BoundHandler)
    if auto_scan:
        idx.start_scan(force_rebuild=False)
    return server


def main() -> int:
    parser = argparse.ArgumentParser(description="WinMac Explorer server")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--no-auto-scan", action="store_true")
    args = parser.parse_args()

    server = create_server(
        host=args.host,
        port=args.port,
        auto_scan=not args.no_auto_scan,
    )
    print(f"WinMac Explorer çalışıyor: http://{args.host}:{args.port}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nKapatılıyor...", flush=True)
        server.shutdown()
    return 0


if __name__ == "__main__":
    sys.exit(main())
