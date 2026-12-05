"""SQLite + FTS5 trigram filesystem indexer and Windows-style search engine."""

from __future__ import annotations

import os
import sqlite3
import threading
import time
from pathlib import Path
from typing import Any, Optional

from explorer.config import ConfigManager, DB_PATH
from explorer.file_types import TEXT_PREVIEW_EXTS, classify_kind, human_type_label
from explorer.search_parser import ParsedQuery, parse_query

# Prevent indexing virtual/recursive macOS pseudo-filesystems when root is "/"
HARD_SKIP_PATHS = {
    "/dev",
    "/System/Volumes/Data/dev",
    "/net",
    "/home",
    "/private/var/vm",
    "/Volumes/Macintosh HD",
}


class FileIndexer:
    """Background filesystem crawler and fast trigram/filter search engine."""

    def __init__(self, config_mgr: ConfigManager, db_path: Path = DB_PATH) -> None:
        self.config_mgr = config_mgr
        self.db_path = db_path
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self._write_lock = threading.Lock()
        self._scan_thread: Optional[threading.Thread] = None
        self._stop_event = threading.Event()
        self._status_lock = threading.Lock()
        self._status: dict[str, Any] = {
            "scanning": False,
            "indexed_count": 0,
            "current_root": "",
            "last_indexed_at": None,
            "last_duration_sec": 0.0,
            "errors": 0,
        }
        self._init_db()
        self._refresh_count()

    def _connect(self) -> sqlite3.Connection:
        conn = sqlite3.connect(str(self.db_path), timeout=30.0, check_same_thread=False)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA journal_mode=WAL")
        conn.execute("PRAGMA synchronous=NORMAL")
        conn.execute("PRAGMA temp_store=MEMORY")
        return conn

    def _init_db(self) -> None:
        with self._write_lock:
            conn = self._connect()
            try:
                conn.executescript(
                    """
                    CREATE TABLE IF NOT EXISTS files (
                        path TEXT PRIMARY KEY,
                        name TEXT NOT NULL,
                        name_lower TEXT NOT NULL,
                        parent TEXT NOT NULL,
                        ext TEXT NOT NULL,
                        kind TEXT NOT NULL,
                        is_dir INTEGER NOT NULL,
                        size INTEGER NOT NULL,
                        mtime REAL NOT NULL,
                        ctime REAL NOT NULL,
                        hidden INTEGER NOT NULL,
                        scan_id INTEGER NOT NULL
                    );
                    CREATE INDEX IF NOT EXISTS idx_files_parent ON files(parent);
                    CREATE INDEX IF NOT EXISTS idx_files_name_lower ON files(name_lower);
                    CREATE INDEX IF NOT EXISTS idx_files_ext ON files(ext);
                    CREATE INDEX IF NOT EXISTS idx_files_kind ON files(kind);
                    CREATE INDEX IF NOT EXISTS idx_files_mtime ON files(mtime);
                    CREATE INDEX IF NOT EXISTS idx_files_size ON files(size);
                    CREATE INDEX IF NOT EXISTS idx_files_scan ON files(scan_id);

                    CREATE VIRTUAL TABLE IF NOT EXISTS files_fts USING fts5(
                        path UNINDEXED,
                        name,
                        tokenize='trigram'
                    );
                    """
                )
                conn.commit()
            finally:
                conn.close()

    def _refresh_count(self) -> None:
        conn = self._connect()
        try:
            row = conn.execute("SELECT COUNT(*) AS cnt FROM files").fetchone()
            with self._status_lock:
                self._status["indexed_count"] = int(row["cnt"]) if row else 0
        finally:
            conn.close()

    def get_status(self) -> dict[str, Any]:
        with self._status_lock:
            return dict(self._status)

    def start_scan(self, force_rebuild: bool = False) -> bool:
        """Start background indexing if not already running."""
        with self._status_lock:
            if self._status["scanning"]:
                return False
            self._stop_event.clear()
            self._status["scanning"] = True
            self._status["errors"] = 0

        self._scan_thread = threading.Thread(
            target=self._run_scan,
            args=(force_rebuild,),
            daemon=True,
            name="WinMacIndexer",
        )
        self._scan_thread.start()
        return True

    def stop_scan(self) -> None:
        self._stop_event.set()

    def _should_skip_entry(
        self,
        name: str,
        full_path: str,
        excludes: list[str],
        include_hidden: bool,
    ) -> bool:
        if not include_hidden and name.startswith("."):
            return True
        if full_path in HARD_SKIP_PATHS:
            return True
        for ex in excludes:
            if not ex:
                continue
            if "/" in ex:
                if full_path.endswith("/" + ex) or ("/" + ex + "/") in full_path:
                    return True
            else:
                if name == ex:
                    return True
        return False

    def _flush_batch(
        self,
        conn: sqlite3.Connection,
        batch: list[tuple[Any, ...]],
    ) -> None:
        if not batch:
            return
        with self._write_lock:
            conn.executemany(
                """
                INSERT INTO files (
                    path, name, name_lower, parent, ext, kind,
                    is_dir, size, mtime, ctime, hidden, scan_id
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(path) DO UPDATE SET
                    name=excluded.name,
                    name_lower=excluded.name_lower,
                    parent=excluded.parent,
                    ext=excluded.ext,
                    kind=excluded.kind,
                    is_dir=excluded.is_dir,
                    size=excluded.size,
                    mtime=excluded.mtime,
                    ctime=excluded.ctime,
                    hidden=excluded.hidden,
                    scan_id=excluded.scan_id
                """,
                batch,
            )
            conn.executemany(
                "DELETE FROM files_fts WHERE path = ?",
                [(row[0],) for row in batch],
            )
            conn.executemany(
                "INSERT INTO files_fts (path, name) VALUES (?, ?)",
                [(row[0], row[1]) for row in batch],
            )
            conn.commit()

    def _run_scan(self, force_rebuild: bool) -> None:
        started = time.time()
        scan_id = int(started * 1000)
        cfg = self.config_mgr.get()
        roots: list[str] = cfg.get("roots", [])
        excludes: list[str] = cfg.get("excludes", [])
        include_hidden: bool = bool(cfg.get("include_hidden", False))

        conn = self._connect()
        try:
            if force_rebuild:
                with self._write_lock:
                    conn.execute("DELETE FROM files")
                    conn.execute("DELETE FROM files_fts")
                    conn.commit()

            batch: list[tuple[Any, ...]] = []
            seen_count = 0
            errors = 0
            visited_dirs: set[str] = set()

            for root in roots:
                if self._stop_event.is_set():
                    break
                if not os.path.isdir(root):
                    continue
                with self._status_lock:
                    self._status["current_root"] = root

                stack = [os.path.abspath(root)]
                while stack and not self._stop_event.is_set():
                    current = stack.pop()
                    real_cur = os.path.realpath(current)
                    if real_cur in visited_dirs:
                        continue
                    visited_dirs.add(real_cur)

                    try:
                        with os.scandir(current) as it:
                            for entry in it:
                                if self._stop_event.is_set():
                                    break
                                name = entry.name
                                full_path = entry.path
                                if self._should_skip_entry(
                                    name, full_path, excludes, include_hidden
                                ):
                                    continue

                                try:
                                    is_dir = entry.is_dir(follow_symlinks=False)
                                    st = entry.stat(follow_symlinks=False)
                                except OSError:
                                    errors += 1
                                    continue

                                ext = ""
                                if "." in name and not name.startswith("."):
                                    ext = name.rsplit(".", 1)[-1].lower()
                                kind = classify_kind(ext, is_dir)
                                hidden = 1 if name.startswith(".") else 0
                                size = 0 if is_dir else int(st.st_size)

                                batch.append(
                                    (
                                        full_path,
                                        name,
                                        name.lower(),
                                        current,
                                        ext,
                                        kind,
                                        1 if is_dir else 0,
                                        size,
                                        float(st.st_mtime),
                                        float(st.st_ctime),
                                        hidden,
                                        scan_id,
                                    )
                                )
                                seen_count += 1

                                # Avoid descending into .app bundles unless desired; treat .app as package
                                if is_dir and ext != "app":
                                    stack.append(full_path)

                                if len(batch) >= 1000:
                                    self._flush_batch(conn, batch)
                                    batch.clear()
                                    with self._status_lock:
                                        self._status["indexed_count"] = max(
                                            self._status["indexed_count"], seen_count
                                        )
                                        self._status["errors"] = errors
                    except OSError:
                        errors += 1
                        continue

            if batch:
                self._flush_batch(conn, batch)
                batch.clear()

            # Prune stale entries from previous scans when scan completed cleanly
            if not self._stop_event.is_set():
                with self._write_lock:
                    conn.execute(
                        "DELETE FROM files_fts WHERE path IN (SELECT path FROM files WHERE scan_id != ?)",
                        (scan_id,),
                    )
                    conn.execute("DELETE FROM files WHERE scan_id != ?", (scan_id,))
                    conn.commit()

            row = conn.execute("SELECT COUNT(*) AS cnt FROM files").fetchone()
            total_count = int(row["cnt"]) if row else seen_count
            with self._status_lock:
                self._status["indexed_count"] = total_count
                self._status["last_indexed_at"] = time.time()
                self._status["last_duration_sec"] = round(time.time() - started, 2)
                self._status["errors"] = errors
        finally:
            conn.close()
            with self._status_lock:
                self._status["scanning"] = False
                self._status["current_root"] = ""

    def upsert_path(self, path: str) -> None:
        """Immediately add or update a single file/folder in the index."""
        abs_path = os.path.abspath(path)
        if not os.path.exists(abs_path):
            self.remove_path(abs_path)
            return
        try:
            st = os.lstat(abs_path)
        except OSError:
            return
        is_dir = os.path.isdir(abs_path) and not os.path.islink(abs_path)
        name = os.path.basename(abs_path)
        parent = os.path.dirname(abs_path)
        ext = name.rsplit(".", 1)[-1].lower() if "." in name and not name.startswith(".") else ""
        kind = classify_kind(ext, is_dir)
        hidden = 1 if name.startswith(".") else 0
        size = 0 if is_dir else int(st.st_size)
        scan_id = int(time.time() * 1000)

        conn = self._connect()
        try:
            self._flush_batch(
                conn,
                [
                    (
                        abs_path,
                        name,
                        name.lower(),
                        parent,
                        ext,
                        kind,
                        1 if is_dir else 0,
                        size,
                        float(st.st_mtime),
                        float(st.st_ctime),
                        hidden,
                        scan_id,
                    )
                ],
            )
        finally:
            conn.close()
        self._refresh_count()

    def remove_path(self, path: str) -> None:
        """Immediately remove a file or subtree from the index."""
        abs_path = os.path.abspath(path)
        prefix = abs_path.rstrip("/") + "/%"
        conn = self._connect()
        try:
            with self._write_lock:
                conn.execute(
                    "DELETE FROM files_fts WHERE path = ? OR path LIKE ?",
                    (abs_path, prefix),
                )
                conn.execute(
                    "DELETE FROM files WHERE path = ? OR path LIKE ?",
                    (abs_path, prefix),
                )
                conn.commit()
        finally:
            conn.close()
        self._refresh_count()

    def _build_sql_where(
        self,
        pq: ParsedQuery,
        scope: str,
        current_dir: Optional[str],
        include_hidden: bool,
    ) -> tuple[str, list[Any], bool]:
        clauses: list[str] = []
        params: list[Any] = []
        used_fts = False

        if not include_hidden:
            clauses.append("f.hidden = 0")

        if current_dir:
            norm_dir = os.path.abspath(current_dir)
            if scope == "folder":
                clauses.append("f.parent = ?")
                params.append(norm_dir)
            elif scope == "subtree":
                if norm_dir == "/":
                    pass
                else:
                    clauses.append("(f.parent = ? OR f.parent LIKE ?)")
                    params.append(norm_dir)
                    params.append(norm_dir.rstrip("/") + "/%")

        # Use FTS5 trigram for >=3-char terms for blazing-fast substring matches
        trigram_terms = [t for t in pq.include_terms if len(t) >= 3]
        short_terms = [t for t in pq.include_terms if len(t) < 3]

        if trigram_terms:
            used_fts = True
            fts_expr = " AND ".join(
                '"' + t.replace('"', '""') + '"' for t in trigram_terms
            )
            clauses.append(
                "f.path IN (SELECT path FROM files_fts WHERE files_fts MATCH ?)"
            )
            params.append(fts_expr)

        for term in short_terms:
            clauses.append("f.name_lower LIKE ?")
            params.append(f"%{term.lower()}%")

        for ex_term in pq.exclude_terms:
            clauses.append("f.name_lower NOT LIKE ?")
            params.append(f"%{ex_term.lower()}%")

        if pq.extensions:
            placeholders = ",".join("?" for _ in pq.extensions)
            clauses.append(f"f.ext IN ({placeholders})")
            params.extend(pq.extensions)

        if pq.exclude_extensions:
            placeholders = ",".join("?" for _ in pq.exclude_extensions)
            clauses.append(f"f.ext NOT IN ({placeholders})")
            params.extend(pq.exclude_extensions)

        if pq.only_type == "folder":
            clauses.append("f.is_dir = 1")
        elif pq.only_type == "file":
            clauses.append("f.is_dir = 0")

        if pq.kinds:
            placeholders = ",".join("?" for _ in pq.kinds)
            clauses.append(f"f.kind IN ({placeholders})")
            params.extend(pq.kinds)

        for sf in pq.size_filters:
            clauses.append("f.is_dir = 0")
            clauses.append(f"f.size {sf.op} ?")
            params.append(sf.value)

        for df in pq.date_filters:
            clauses.append(f"f.mtime {df.op} ?")
            params.append(df.timestamp)

        for pf in pq.path_filters:
            clauses.append("LOWER(f.parent) LIKE ?")
            params.append(f"%{pf}%")

        where_sql = " AND ".join(clauses) if clauses else "1=1"
        return where_sql, params, used_fts

    def _file_contains_all(self, path: str, terms: list[str], max_bytes: int) -> bool:
        ext = path.rsplit(".", 1)[-1].lower() if "." in os.path.basename(path) else ""
        if ext and ext not in TEXT_PREVIEW_EXTS:
            # Still allow extensionless small text files, skip known binaries
            if ext not in ("", "txt", "log", "conf", "cfg"):
                return False
        try:
            if os.path.getsize(path) > max_bytes:
                return False
            with open(path, "rb") as fh:
                raw = fh.read(max_bytes)
            if b"\x00" in raw[:1024]:
                return False
            text = raw.decode("utf-8", errors="ignore").lower()
            return all(t.lower() in text for t in terms)
        except OSError:
            return False

    def search(
        self,
        query: str,
        scope: str = "all",
        current_dir: Optional[str] = None,
        limit: int = 300,
        include_hidden: Optional[bool] = None,
        sort_by: str = "relevance",
        sort_dir: str = "asc",
        content_search: bool = False,
    ) -> dict[str, Any]:
        """Run a Windows-style indexed search with optional live fallback."""
        started = time.time()
        cfg = self.config_mgr.get()
        if include_hidden is None:
            include_hidden = bool(cfg.get("include_hidden", False))
        max_content_bytes = int(cfg.get("max_content_search_bytes", 512 * 1024))

        pq = parse_query(query)
        has_content_terms = bool(pq.content_terms) or (
            content_search and bool(pq.include_terms)
        )
        content_terms = pq.content_terms if pq.content_terms else (
            pq.include_terms if content_search else []
        )

        # If content_search toggle is on and user only typed plain words without name matches,
        # avoid restricting name to those words unless they weren't purely content terms.
        pq_for_sql = pq
        if content_search and not pq.content_terms and pq.include_terms:
            pq_for_sql = ParsedQuery(
                raw=pq.raw,
                include_terms=[],
                exclude_terms=pq.exclude_terms,
                extensions=pq.extensions,
                exclude_extensions=pq.exclude_extensions,
                only_type="file",
                kinds=pq.kinds,
                size_filters=pq.size_filters,
                date_filters=pq.date_filters,
                path_filters=pq.path_filters,
                content_terms=pq.include_terms,
            )

        where_sql, params, _ = self._build_sql_where(
            pq_for_sql, scope, current_dir, include_hidden
        )

        order_map = {
            "name": "f.is_dir DESC, f.name_lower",
            "size": "f.is_dir DESC, f.size",
            "mtime": "f.is_dir DESC, f.mtime",
            "type": "f.is_dir DESC, f.ext, f.name_lower",
        }
        direction = "DESC" if sort_dir.lower() == "desc" else "ASC"
        if sort_by in order_map:
            order_sql = f"{order_map[sort_by]} {direction}"
        else:
            # Relevance: folders/exact-ish prefix first, then shorter names, then recent mtime
            if pq_for_sql.include_terms:
                first = pq_for_sql.include_terms[0].lower()
                order_sql = (
                    "CASE WHEN f.name_lower = ? THEN 0 "
                    "WHEN f.name_lower LIKE ? THEN 1 ELSE 2 END, "
                    "f.is_dir DESC, LENGTH(f.name) ASC, f.mtime DESC"
                )
                params.extend([first, f"{first}%"])
            else:
                order_sql = "f.is_dir DESC, f.mtime DESC"

        sql_limit = min(limit * 4, 2000) if has_content_terms else limit
        sql = f"""
            SELECT f.path, f.name, f.parent, f.ext, f.kind, f.is_dir,
                   f.size, f.mtime, f.ctime, f.hidden
            FROM files f
            WHERE {where_sql}
            ORDER BY {order_sql}
            LIMIT ?
        """
        params.append(sql_limit)

        conn = self._connect()
        try:
            rows = conn.execute(sql, params).fetchall()
        finally:
            conn.close()

        items: list[dict[str, Any]] = []
        for r in rows:
            if has_content_terms:
                if r["is_dir"]:
                    continue
                if not self._file_contains_all(r["path"], content_terms, max_content_bytes):
                    continue
            items.append(
                {
                    "path": r["path"],
                    "name": r["name"],
                    "parent": r["parent"],
                    "ext": r["ext"],
                    "kind": r["kind"],
                    "type_label": human_type_label(r["ext"], bool(r["is_dir"])),
                    "is_dir": bool(r["is_dir"]),
                    "size": r["size"],
                    "mtime": r["mtime"],
                    "ctime": r["ctime"],
                    "hidden": bool(r["hidden"]),
                }
            )
            if len(items) >= limit:
                break

        # Live fallback if scoped to a directory not yet in index (e.g., before first scan finishes)
        used_live_fallback = False
        if not items and current_dir and scope in ("folder", "subtree"):
            items = self._live_scan_search(
                current_dir=current_dir,
                pq=pq_for_sql,
                recursive=(scope == "subtree"),
                include_hidden=include_hidden,
                limit=limit,
                content_terms=content_terms if has_content_terms else [],
                max_content_bytes=max_content_bytes,
            )
            used_live_fallback = True

        elapsed_ms = round((time.time() - started) * 1000, 1)
        return {
            "query": query,
            "scope": scope,
            "count": len(items),
            "elapsed_ms": elapsed_ms,
            "live_fallback": used_live_fallback,
            "items": items,
        }

    def _matches_parsed_query(
        self,
        name: str,
        parent: str,
        ext: str,
        kind: str,
        is_dir: bool,
        size: int,
        mtime: float,
        pq: ParsedQuery,
    ) -> bool:
        nl = name.lower()
        pl = parent.lower()
        if any(t.lower() not in nl for t in pq.include_terms):
            return False
        if any(t.lower() in nl for t in pq.exclude_terms):
            return False
        if pq.extensions and ext not in pq.extensions:
            return False
        if pq.exclude_extensions and ext in pq.exclude_extensions:
            return False
        if pq.only_type == "folder" and not is_dir:
            return False
        if pq.only_type == "file" and is_dir:
            return False
        if pq.kinds and kind not in pq.kinds:
            return False
        if pq.path_filters and any(pf not in pl for pf in pq.path_filters):
            return False
        for sf in pq.size_filters:
            if is_dir:
                return False
            if sf.op == ">" and not (size > sf.value):
                return False
            if sf.op == ">=" and not (size >= sf.value):
                return False
            if sf.op == "<" and not (size < sf.value):
                return False
            if sf.op == "<=" and not (size <= sf.value):
                return False
            if sf.op == "=" and not (size == sf.value):
                return False
        for df in pq.date_filters:
            if df.op == ">" and not (mtime > df.timestamp):
                return False
            if df.op == ">=" and not (mtime >= df.timestamp):
                return False
            if df.op == "<" and not (mtime < df.timestamp):
                return False
            if df.op == "<=" and not (mtime <= df.timestamp):
                return False
        return True

    def _live_scan_search(
        self,
        current_dir: str,
        pq: ParsedQuery,
        recursive: bool,
        include_hidden: bool,
        limit: int,
        content_terms: list[str],
        max_content_bytes: int,
    ) -> list[dict[str, Any]]:
        results: list[dict[str, Any]] = []
        stack = [os.path.abspath(current_dir)]
        visited: set[str] = set()
        scanned = 0
        max_live_entries = 25000

        while stack and len(results) < limit and scanned < max_live_entries:
            cur = stack.pop()
            real = os.path.realpath(cur)
            if real in visited:
                continue
            visited.add(real)
            try:
                with os.scandir(cur) as it:
                    for entry in it:
                        scanned += 1
                        if scanned > max_live_entries or len(results) >= limit:
                            break
                        name = entry.name
                        if not include_hidden and name.startswith("."):
                            continue
                        try:
                            is_dir = entry.is_dir(follow_symlinks=False)
                            st = entry.stat(follow_symlinks=False)
                        except OSError:
                            continue
                        ext = (
                            name.rsplit(".", 1)[-1].lower()
                            if "." in name and not name.startswith(".")
                            else ""
                        )
                        kind = classify_kind(ext, is_dir)
                        size = 0 if is_dir else int(st.st_size)

                        if recursive and is_dir and ext != "app":
                            stack.append(entry.path)

                        if not self._matches_parsed_query(
                            name, cur, ext, kind, is_dir, size, float(st.st_mtime), pq
                        ):
                            continue
                        if content_terms:
                            if is_dir or not self._file_contains_all(
                                entry.path, content_terms, max_content_bytes
                            ):
                                continue
                        results.append(
                            {
                                "path": entry.path,
                                "name": name,
                                "parent": cur,
                                "ext": ext,
                                "kind": kind,
                                "type_label": human_type_label(ext, is_dir),
                                "is_dir": is_dir,
                                "size": size,
                                "mtime": float(st.st_mtime),
                                "ctime": float(st.st_ctime),
                                "hidden": name.startswith("."),
                            }
                        )
            except OSError:
                continue
        return results
