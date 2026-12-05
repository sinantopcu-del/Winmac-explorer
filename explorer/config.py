"""Configuration management for WinMac Explorer."""

from __future__ import annotations

import json
import os
from pathlib import Path
from threading import Lock
from typing import Any

APP_DIR = Path(__file__).resolve().parent.parent
DATA_DIR = APP_DIR / "data"
CONFIG_PATH = DATA_DIR / "config.json"
DB_PATH = DATA_DIR / "index.db"

DEFAULT_EXCLUDES = [
    ".git",
    "node_modules",
    "__pycache__",
    ".venv",
    "venv",
    ".Trash",
    "Library/Caches",
    "Library/Logs",
    "Library/Developer/CoreSimulator",
    "System/Volumes/Data/.Spotlight-V100",
    ".Spotlight-V100",
    ".fseventsd",
]


def default_roots() -> list[str]:
    """Return sensible default index roots for macOS."""
    home = str(Path.home())
    roots = [home]
    if os.path.isdir("/Applications"):
        roots.append("/Applications")
    # Include mounted external volumes (excluding root symlink)
    volumes_dir = Path("/Volumes")
    if volumes_dir.is_dir():
        try:
            for entry in sorted(volumes_dir.iterdir()):
                if entry.is_dir() and not entry.is_symlink():
                    roots.append(str(entry))
        except OSError:
            pass
    return roots


def default_pins() -> list[dict[str, str]]:
    """Return default Quick Access pinned folders."""
    home = Path.home()
    candidates = [
        ("Masaüstü", home / "Desktop", "desktop"),
        ("İndirilenler", home / "Downloads", "downloads"),
        ("Belgeler", home / "Documents", "documents"),
        ("Resimler", home / "Pictures", "pictures"),
        ("Müzik", home / "Music", "music"),
        ("Videolar", home / "Movies", "videos"),
    ]
    pins = []
    for label, path, icon in candidates:
        if path.exists():
            pins.append({"name": label, "path": str(path), "icon": icon})
    return pins


def get_default_config() -> dict[str, Any]:
    return {
        "roots": default_roots(),
        "excludes": list(DEFAULT_EXCLUDES),
        "include_hidden": False,
        "pinned": default_pins(),
        "max_content_search_bytes": 512 * 1024,
        "theme": "dark",
        "port": 8765,
    }


class ConfigManager:
    """Thread-safe JSON configuration persistence."""

    def __init__(self, config_path: Path = CONFIG_PATH) -> None:
        self.config_path = config_path
        self._lock = Lock()
        self._config = self._load()

    def _load(self) -> dict[str, Any]:
        defaults = get_default_config()
        if not self.config_path.exists():
            self._save_raw(defaults)
            return defaults
        try:
            with self.config_path.open("r", encoding="utf-8") as fh:
                loaded = json.load(fh)
            if isinstance(loaded, dict):
                merged = {**defaults, **loaded}
                return merged
        except (OSError, json.JSONDecodeError):
            pass
        return defaults

    def _save_raw(self, data: dict[str, Any]) -> None:
        self.config_path.parent.mkdir(parents=True, exist_ok=True)
        tmp_path = self.config_path.with_suffix(".tmp")
        with tmp_path.open("w", encoding="utf-8") as fh:
            json.dump(data, fh, indent=2, ensure_ascii=False)
        tmp_path.replace(self.config_path)

    def get(self) -> dict[str, Any]:
        with self._lock:
            return json.loads(json.dumps(self._config))

    def update(self, patch: dict[str, Any]) -> dict[str, Any]:
        with self._lock:
            for key in (
                "roots",
                "excludes",
                "include_hidden",
                "pinned",
                "max_content_search_bytes",
                "theme",
            ):
                if key in patch:
                    self._config[key] = patch[key]
            # Normalize roots to unique existing absolute paths
            if "roots" in patch:
                seen: set[str] = set()
                cleaned: list[str] = []
                for raw in self._config["roots"]:
                    p = os.path.abspath(os.path.expanduser(str(raw)))
                    if p not in seen and os.path.exists(p):
                        seen.add(p)
                        cleaned.append(p)
                self._config["roots"] = cleaned
            self._save_raw(self._config)
            return json.loads(json.dumps(self._config))
