"""Windows Explorer-style search query parser."""

from __future__ import annotations

import re
import shlex
import time
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from typing import Optional

from explorer.file_types import KIND_EXTENSIONS

SIZE_UNITS = {
    "b": 1,
    "kb": 1024,
    "k": 1024,
    "mb": 1024 ** 2,
    "m": 1024 ** 2,
    "gb": 1024 ** 3,
    "g": 1024 ** 3,
    "tb": 1024 ** 4,
    "t": 1024 ** 4,
}

KIND_ALIASES = {
    "image": "image",
    "images": "image",
    "pic": "image",
    "pics": "image",
    "photo": "image",
    "resim": "image",
    "video": "video",
    "videos": "video",
    "movie": "video",
    "audio": "audio",
    "music": "audio",
    "ses": "audio",
    "doc": "doc",
    "docs": "doc",
    "document": "doc",
    "documents": "doc",
    "belge": "doc",
    "code": "code",
    "kod": "code",
    "archive": "archive",
    "zip": "archive",
    "arsiv": "archive",
    "app": "app",
    "apps": "app",
    "uygulama": "app",
}


@dataclass
class SizeFilter:
    op: str  # '>', '>=', '<', '<=', '='
    value: int


@dataclass
class DateFilter:
    op: str  # '>=', '<=', '>', '<'
    timestamp: float


@dataclass
class ParsedQuery:
    raw: str
    include_terms: list[str] = field(default_factory=list)
    exclude_terms: list[str] = field(default_factory=list)
    extensions: list[str] = field(default_factory=list)
    exclude_extensions: list[str] = field(default_factory=list)
    only_type: Optional[str] = None  # 'folder' or 'file'
    kinds: list[str] = field(default_factory=list)
    size_filters: list[SizeFilter] = field(default_factory=list)
    date_filters: list[DateFilter] = field(default_factory=list)
    path_filters: list[str] = field(default_factory=list)
    content_terms: list[str] = field(default_factory=list)


def _tokenize(raw: str) -> list[str]:
    try:
        return shlex.split(raw)
    except ValueError:
        return raw.split()


def _parse_size_token(spec: str) -> list[SizeFilter]:
    s = spec.strip().lower()
    presets = {
        "empty": [SizeFilter("=", 0)],
        "bos": [SizeFilter("=", 0)],
        "tiny": [SizeFilter(">", 0), SizeFilter("<=", 16 * 1024)],
        "small": [SizeFilter("<", 100 * 1024)],
        "kucuk": [SizeFilter("<", 100 * 1024)],
        "medium": [SizeFilter(">=", 100 * 1024), SizeFilter("<=", 10 * 1024 * 1024)],
        "orta": [SizeFilter(">=", 100 * 1024), SizeFilter("<=", 10 * 1024 * 1024)],
        "large": [SizeFilter(">", 10 * 1024 * 1024)],
        "buyuk": [SizeFilter(">", 10 * 1024 * 1024)],
        "huge": [SizeFilter(">", 100 * 1024 * 1024)],
    }
    if s in presets:
        return presets[s]

    m = re.match(r"^(>=|<=|>|<|=)?\s*(\d+(?:\.\d+)?)\s*([kmgt]?b?)?$", s)
    if not m:
        return []
    op = m.group(1) or ">="
    num = float(m.group(2))
    unit = (m.group(3) or "b").lower()
    mult = SIZE_UNITS.get(unit, 1)
    return [SizeFilter(op, int(num * mult))]


def _parse_date_token(spec: str, now_ts: Optional[float] = None) -> list[DateFilter]:
    s = spec.strip().lower()
    now = datetime.fromtimestamp(now_ts if now_ts is not None else time.time())
    start_of_today = datetime(now.year, now.month, now.day)

    if s in ("today", "bugun"):
        return [DateFilter(">=", start_of_today.timestamp())]
    if s in ("yesterday", "dun"):
        yest = start_of_today - timedelta(days=1)
        return [
            DateFilter(">=", yest.timestamp()),
            DateFilter("<", start_of_today.timestamp()),
        ]
    if s in ("week", "thisweek", "hafta", "7d"):
        return [DateFilter(">=", (start_of_today - timedelta(days=7)).timestamp())]
    if s in ("month", "thismonth", "ay", "30d"):
        return [DateFilter(">=", (start_of_today - timedelta(days=30)).timestamp())]
    if s in ("year", "thisyear", "yil"):
        return [DateFilter(">=", datetime(now.year, 1, 1).timestamp())]

    m = re.match(r"^(>=|<=|>|<|=)?\s*(\d{4}-\d{2}-\d{2})$", s)
    if m:
        op = m.group(1) or ">="
        dt = datetime.strptime(m.group(2), "%Y-%m-%d")
        if op == "=":
            next_day = dt + timedelta(days=1)
            return [
                DateFilter(">=", dt.timestamp()),
                DateFilter("<", next_day.timestamp()),
            ]
        return [DateFilter(op, dt.timestamp())]
    return []


def parse_query(raw: str, now_ts: Optional[float] = None) -> ParsedQuery:
    """Parse a Windows Explorer-style search string into structured filters."""
    pq = ParsedQuery(raw=raw)
    if not raw or not raw.strip():
        return pq

    for token in _tokenize(raw):
        negated = token.startswith("-") and len(token) > 1
        body = token[1:] if negated else token

        # Wildcard extension shorthand like *.pdf
        if body.startswith("*.") and len(body) > 2 and "/" not in body:
            exts = [e.strip().lower().lstrip(".") for e in body[2:].split(",") if e.strip()]
            if negated:
                pq.exclude_extensions.extend(exts)
            else:
                pq.extensions.extend(exts)
            continue

        if ":" in body:
            key, val = body.split(":", 1)
            key_l = key.lower()
            val_clean = val.strip()
            if not val_clean:
                continue

            if key_l in ("ext", "extension", "uzanti"):
                exts = [e.strip().lower().lstrip("*.") for e in val_clean.split(",") if e.strip()]
                if negated:
                    pq.exclude_extensions.extend(exts)
                else:
                    pq.extensions.extend(exts)
                continue

            if key_l in ("type", "is", "tip"):
                vl = val_clean.lower()
                if vl in ("folder", "dir", "directory", "klasor"):
                    pq.only_type = "folder"
                elif vl in ("file", "dosya"):
                    pq.only_type = "file"
                continue

            if key_l in ("kind", "tur"):
                for part in val_clean.split(","):
                    mapped = KIND_ALIASES.get(part.strip().lower())
                    if mapped and mapped in KIND_EXTENSIONS:
                        pq.kinds.append(mapped)
                continue

            if key_l in ("size", "boyut"):
                pq.size_filters.extend(_parse_size_token(val_clean))
                continue

            if key_l in ("modified", "date", "datemodified", "tarih"):
                pq.date_filters.extend(_parse_date_token(val_clean, now_ts=now_ts))
                continue

            if key_l in ("in", "path", "folder", "yol"):
                pq.path_filters.append(val_clean.lower())
                continue

            if key_l in ("content", "text", "icerik"):
                pq.content_terms.append(val_clean)
                continue

        if negated:
            pq.exclude_terms.append(body.lower())
        else:
            pq.include_terms.append(body)

    return pq
