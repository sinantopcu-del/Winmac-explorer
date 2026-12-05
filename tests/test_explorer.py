"""Automated unit and integration tests for WinMac Explorer."""

from __future__ import annotations

import io
import json
import os
import tempfile
import time
import unittest
from pathlib import Path

from explorer import fs_ops
from explorer.config import ConfigManager
from explorer.indexer import FileIndexer
from explorer.search_parser import parse_query
from server import ExplorerApp, ExplorerHandler


class TestSearchParser(unittest.TestCase):
    def test_extensions_and_negation(self) -> None:
        pq = parse_query("fatura *.pdf ext:docx,txt -taslak -ext:tmp")
        self.assertEqual(pq.include_terms, ["fatura"])
        self.assertEqual(pq.exclude_terms, ["taslak"])
        self.assertEqual(pq.extensions, ["pdf", "docx", "txt"])
        self.assertEqual(pq.exclude_extensions, ["tmp"])

    def test_size_date_kind_type_and_path(self) -> None:
        now = 1796400000.0
        pq = parse_query(
            'kind:image type:file size:>2MB modified:week in:Downloads content:"TODO fix"',
            now_ts=now,
        )
        self.assertEqual(pq.kinds, ["image"])
        self.assertEqual(pq.only_type, "file")
        self.assertEqual(pq.size_filters[0].op, ">")
        self.assertEqual(pq.size_filters[0].value, 2 * 1024 * 1024)
        self.assertEqual(len(pq.date_filters), 1)
        self.assertEqual(pq.path_filters, ["downloads"])
        self.assertEqual(pq.content_terms, ["TODO fix"])


class TestIndexerAndFsOps(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name) / "workspace"
        self.root.mkdir()
        (self.root / "docs").mkdir()
        (self.root / "images").mkdir()
        (self.root / ".hidden_dir").mkdir()

        (self.root / "docs" / "Final_Report_2026_v2.pdf").write_bytes(b"%PDF-1.4\n" + b"x" * 2048)
        (self.root / "docs" / "notes_todo.md").write_text(
            "# Plan\nTODO: Fix Mac file search\n", encoding="utf-8"
        )
        (self.root / "docs" / "draft_report.tmp").write_text("temp", encoding="utf-8")
        (self.root / "images" / "vacation_2026.png").write_bytes(b"\x89PNG\r\n" + b"0" * 512)
        (self.root / ".hidden_dir" / ".secret.txt").write_text("secret", encoding="utf-8")

        self.cfg_path = Path(self.tmp.name) / "config.json"
        self.db_path = Path(self.tmp.name) / "index.db"
        self.cfg = ConfigManager(config_path=self.cfg_path)
        self.cfg.update({"roots": [str(self.root)], "include_hidden": False})
        self.indexer = FileIndexer(self.cfg, db_path=self.db_path)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def _run_sync_scan(self, rebuild: bool = False) -> None:
        self.indexer.start_scan(force_rebuild=rebuild)
        deadline = time.time() + 10.0
        while self.indexer.get_status()["scanning"] and time.time() < deadline:
            time.sleep(0.05)

    def test_scan_and_trigram_substring_search(self) -> None:
        self._run_sync_scan()
        status = self.indexer.get_status()
        self.assertFalse(status["scanning"])
        self.assertGreaterEqual(status["indexed_count"], 6)

        # Substring inside underscore-delimited filename
        res = self.indexer.search("report", scope="all")
        names = [i["name"] for i in res["items"]]
        self.assertIn("Final_Report_2026_v2.pdf", names)
        self.assertIn("draft_report.tmp", names)

        # Negation + extension filter
        res2 = self.indexer.search("report ext:pdf -draft", scope="all")
        self.assertEqual([i["name"] for i in res2["items"]], ["Final_Report_2026_v2.pdf"])

        # Short 2-char token
        res3 = self.indexer.search("v2", scope="all")
        self.assertEqual([i["name"] for i in res3["items"]], ["Final_Report_2026_v2.pdf"])

        # Size and kind filters
        res4 = self.indexer.search("kind:image size:>100B", scope="all")
        self.assertEqual([i["name"] for i in res4["items"]], ["vacation_2026.png"])

        # Content search
        res5 = self.indexer.search("content:Mac", scope="all")
        self.assertEqual([i["name"] for i in res5["items"]], ["notes_todo.md"])

    def test_live_fallback_before_scan(self) -> None:
        # Index is empty; searching scoped to folder uses live scan fallback
        res = self.indexer.search("Report", scope="subtree", current_dir=str(self.root))
        self.assertTrue(res["live_fallback"])
        self.assertEqual(
            {i["name"] for i in res["items"]},
            {"Final_Report_2026_v2.pdf", "draft_report.tmp"},
        )
        res_pdf = self.indexer.search("Report ext:pdf", scope="subtree", current_dir=str(self.root))
        self.assertEqual([i["name"] for i in res_pdf["items"]], ["Final_Report_2026_v2.pdf"])

    def test_fs_crud_and_index_sync(self) -> None:
        self._run_sync_scan()
        created = fs_ops.create_folder(str(self.root), "YeniKlasor", self.indexer)
        self.assertTrue(os.path.isdir(created["path"]))

        fcreated = fs_ops.create_file(created["path"], "merhaba.txt", self.indexer)
        Path(fcreated["path"]).write_text("selam dunya", encoding="utf-8")
        self.indexer.upsert_path(fcreated["path"])

        res = self.indexer.search("merhaba", scope="all")
        self.assertEqual(len(res["items"]), 1)

        renamed = fs_ops.rename_item(fcreated["path"], "gunaydin.txt", self.indexer)
        self.assertEqual(self.indexer.search("merhaba", scope="all")["count"], 0)
        self.assertEqual(self.indexer.search("gunaydin", scope="all")["count"], 1)

        copied = fs_ops.copy_items([renamed["path"]], str(self.root / "docs"), self.indexer)
        self.assertEqual(len(copied), 1)
        self.assertEqual(self.indexer.search("gunaydin", scope="all")["count"], 2)

        preview = fs_ops.get_preview(renamed["path"])
        self.assertEqual(preview["preview_type"], "text")
        self.assertIn("selam dunya", preview["text"])


class _FakeSocket:
    """In-memory socket for testing BaseHTTPRequestHandler without TCP binding."""

    def __init__(self, raw_request: bytes) -> None:
        self._rfile = io.BytesIO(raw_request)
        self._wfile = io.BytesIO()

    def makefile(self, mode: str, *args, **kwargs):
        return self._rfile if "r" in mode else self._wfile

    def sendall(self, data: bytes) -> None:
        self._wfile.write(data)

    def close(self) -> None:
        pass

    @property
    def raw_response(self) -> bytes:
        return self._wfile.getvalue()


class TestHttpServerApi(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name) / "files"
        self.root.mkdir()
        (self.root / "alpha.txt").write_text("hello winmac", encoding="utf-8")
        (self.root / "sub").mkdir()
        (self.root / "sub" / "beta_2026.md").write_text("# beta", encoding="utf-8")

        cfg = ConfigManager(config_path=Path(self.tmp.name) / "cfg.json")
        cfg.update({"roots": [str(self.root)]})
        idx = FileIndexer(cfg, db_path=Path(self.tmp.name) / "idx.db")
        idx.start_scan(force_rebuild=True)
        while idx.get_status()["scanning"]:
            time.sleep(0.02)

        app = ExplorerApp(cfg, idx)

        class BoundHandler(ExplorerHandler):
            pass

        BoundHandler.app = app
        self.handler_cls = BoundHandler

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def _request(self, method: str, path: str, body: dict | None = None) -> tuple[int, bytes]:
        payload = json.dumps(body).encode("utf-8") if body is not None else b""
        headers = f"{method} {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n"
        if body is not None:
            headers += f"Content-Type: application/json\r\nContent-Length: {len(payload)}\r\n"
        raw = headers.encode("utf-8") + b"\r\n" + payload
        sock = _FakeSocket(raw)
        self.handler_cls(sock, ("127.0.0.1", 0), None)
        head, _, resp_body = sock.raw_response.partition(b"\r\n\r\n")
        status_line = head.split(b"\r\n", 1)[0].decode("utf-8")
        status_code = int(status_line.split(" ")[1])
        return status_code, resp_body

    def _get_json(self, path: str) -> dict:
        status, body = self._request("GET", path)
        self.assertEqual(status, 200)
        return json.loads(body.decode("utf-8"))

    def test_endpoints(self) -> None:
        init_data = self._get_json("/api/init")
        self.assertIn("drives", init_data)
        self.assertIn("index_status", init_data)

        listing = self._get_json(f"/api/list?path={self.root}")
        self.assertEqual(listing["count"], 2)
        self.assertEqual(listing["items"][0]["name"], "sub")  # Folder first

        search = self._get_json("/api/search?q=beta+ext:md&scope=all")
        self.assertEqual(search["count"], 1)
        self.assertEqual(search["items"][0]["name"], "beta_2026.md")

        preview = self._get_json(f"/api/preview?path={self.root / 'alpha.txt'}")
        self.assertEqual(preview["preview_type"], "text")
        self.assertEqual(preview["text"], "hello winmac")

        # POST mkdir & rename via REST API
        status, mk_body = self._request(
            "POST", "/api/fs/mkdir", {"parent": str(self.root), "name": "api_dir"}
        )
        self.assertEqual(status, 200)
        self.assertTrue(os.path.isdir(json.loads(mk_body.decode("utf-8"))["path"]))

        # Static index.html serves cleanly
        status, html_bytes = self._request("GET", "/")
        self.assertEqual(status, 200)
        self.assertIn("WinMac Explorer", html_bytes.decode("utf-8"))


if __name__ == "__main__":
    unittest.main()
