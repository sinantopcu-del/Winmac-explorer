"""Filesystem browsing, drive discovery, previews, and safe file operations."""

from __future__ import annotations

import mimetypes
import os
import shutil
import subprocess
import time
from pathlib import Path
from typing import Any

from explorer.file_types import TEXT_PREVIEW_EXTS, classify_kind, human_type_label
from explorer.indexer import FileIndexer


def normalize_path(raw_path: str) -> str:
    """Expand ~ and resolve to an absolute path."""
    if not raw_path or not raw_path.strip():
        return str(Path.home())
    expanded = os.path.expanduser(raw_path.strip())
    return os.path.abspath(expanded)


def build_breadcrumbs(path: str) -> list[dict[str, str]]:
    """Build clickable Windows-style breadcrumb segments for a POSIX path."""
    abs_path = os.path.abspath(path)
    if abs_path == "/":
        return [{"name": "Macintosh HD", "path": "/"}]

    crumbs = [{"name": "Macintosh HD", "path": "/"}]
    parts = [p for p in abs_path.split("/") if p]
    acc = ""
    for part in parts:
        acc += "/" + part
        crumbs.append({"name": part, "path": acc})
    return crumbs


def list_drives() -> list[dict[str, Any]]:
    """Return macOS root disk, home, applications, and mounted volumes."""
    drives: list[dict[str, Any]] = []
    seen_paths: set[str] = set()

    def add_drive(name: str, path: str, kind: str) -> None:
        if path in seen_paths or not os.path.exists(path):
            return
        seen_paths.add(path)
        total = used = free = 0
        try:
            usage = shutil.disk_usage(path)
            total = usage.total
            used = usage.used
            free = usage.free
        except OSError:
            pass
        drives.append(
            {
                "name": name,
                "path": path,
                "kind": kind,
                "total": total,
                "used": used,
                "free": free,
            }
        )

    add_drive("Macintosh HD", "/", "system")
    add_drive(f"Ana Klasör ({Path.home().name})", str(Path.home()), "home")
    if os.path.isdir("/Applications"):
        add_drive("Uygulamalar", "/Applications", "apps")

    volumes_dir = Path("/Volumes")
    if volumes_dir.is_dir():
        try:
            for entry in sorted(volumes_dir.iterdir(), key=lambda p: p.name.lower()):
                if entry.is_dir() and not entry.is_symlink():
                    add_drive(entry.name, str(entry), "volume")
        except OSError:
            pass

    return drives


def list_subfolders(path: str, include_hidden: bool = False) -> list[dict[str, Any]]:
    """Return immediate child folders for the left navigation tree."""
    target = normalize_path(path)
    if not os.path.isdir(target):
        return []
    folders: list[dict[str, Any]] = []
    try:
        with os.scandir(target) as it:
            for entry in it:
                name = entry.name
                if not include_hidden and name.startswith("."):
                    continue
                try:
                    if not entry.is_dir(follow_symlinks=False):
                        continue
                except OSError:
                    continue
                if name.endswith(".app"):
                    continue
                has_children = False
                try:
                    with os.scandir(entry.path) as sub_it:
                        for sub in sub_it:
                            if not include_hidden and sub.name.startswith("."):
                                continue
                            try:
                                if sub.is_dir(follow_symlinks=False) and not sub.name.endswith(".app"):
                                    has_children = True
                                    break
                            except OSError:
                                continue
                except OSError:
                    pass
                folders.append(
                    {
                        "name": name,
                        "path": entry.path,
                        "has_children": has_children,
                    }
                )
    except OSError as exc:
        raise PermissionError(f"Klasör okunamadı: {exc}") from exc

    folders.sort(key=lambda x: x["name"].lower())
    return folders


def list_directory(
    path: str,
    include_hidden: bool = False,
    sort_by: str = "name",
    sort_dir: str = "asc",
) -> dict[str, Any]:
    """List directory contents with metadata and breadcrumbs."""
    target = normalize_path(path)
    if not os.path.exists(target):
        raise FileNotFoundError(f"Yol bulunamadı: {target}")
    if not os.path.isdir(target):
        raise NotADirectoryError(f"Klasör değil: {target}")

    items: list[dict[str, Any]] = []
    try:
        with os.scandir(target) as it:
            for entry in it:
                name = entry.name
                if not include_hidden and name.startswith("."):
                    continue
                try:
                    is_link = entry.is_symlink()
                    is_dir = entry.is_dir(follow_symlinks=True)
                    st = entry.stat(follow_symlinks=True)
                except OSError:
                    # Handle broken symlinks gracefully
                    try:
                        st = entry.stat(follow_symlinks=False)
                        is_dir = False
                        is_link = True
                    except OSError:
                        continue

                ext = (
                    name.rsplit(".", 1)[-1].lower()
                    if "." in name and not name.startswith(".")
                    else ""
                )
                kind = classify_kind(ext, is_dir)
                size = 0 if is_dir else int(st.st_size)

                items.append(
                    {
                        "path": entry.path,
                        "name": name,
                        "parent": target,
                        "ext": ext,
                        "kind": kind,
                        "type_label": human_type_label(ext, is_dir),
                        "is_dir": is_dir,
                        "is_symlink": is_link,
                        "size": size,
                        "mtime": float(st.st_mtime),
                        "ctime": float(st.st_ctime),
                        "hidden": name.startswith("."),
                    }
                )
    except PermissionError as exc:
        raise PermissionError(f"Bu klasöre erişim izni yok: {target}") from exc

    reverse = sort_dir.lower() == "desc"

    def sort_key(item: dict[str, Any]) -> tuple[Any, ...]:
        if sort_by == "size":
            val: Any = item["size"]
        elif sort_by == "mtime":
            val = item["mtime"]
        elif sort_by == "type":
            val = (item["ext"], item["name"].lower())
        else:
            val = item["name"].lower()
        return (val, item["name"].lower())

    # Always keep folders grouped before files like Windows File Explorer
    folders = [i for i in items if i["is_dir"]]
    files = [i for i in items if not i["is_dir"]]
    folders.sort(key=sort_key, reverse=reverse)
    files.sort(key=sort_key, reverse=reverse)
    sorted_items = folders + files

    parent = os.path.dirname(target) if target != "/" else None
    return {
        "path": target,
        "parent": parent,
        "name": os.path.basename(target) or "Macintosh HD",
        "breadcrumbs": build_breadcrumbs(target),
        "count": len(sorted_items),
        "items": sorted_items,
    }


def get_preview(path: str, max_bytes: int = 128 * 1024) -> dict[str, Any]:
    """Return preview payload for a file or folder."""
    target = normalize_path(path)
    if not os.path.exists(target):
        raise FileNotFoundError(f"Öğe bulunamadı: {target}")

    st = os.stat(target)
    name = os.path.basename(target) or target
    is_dir = os.path.isdir(target)
    ext = name.rsplit(".", 1)[-1].lower() if "." in name and not name.startswith(".") else ""
    kind = classify_kind(ext, is_dir)
    mime, _ = mimetypes.guess_type(target)

    info: dict[str, Any] = {
        "path": target,
        "name": name,
        "parent": os.path.dirname(target),
        "ext": ext,
        "kind": kind,
        "type_label": human_type_label(ext, is_dir),
        "is_dir": is_dir,
        "size": 0 if is_dir else int(st.st_size),
        "mtime": float(st.st_mtime),
        "ctime": float(st.st_ctime),
        "mime": mime or "application/octet-stream",
        "preview_type": "none",
    }

    if is_dir:
        folder_count = 0
        file_count = 0
        try:
            with os.scandir(target) as it:
                for i, entry in enumerate(it):
                    if i >= 2000:
                        break
                    try:
                        if entry.is_dir(follow_symlinks=False):
                            folder_count += 1
                        else:
                            file_count += 1
                    except OSError:
                        continue
        except OSError:
            pass
        info["preview_type"] = "folder"
        info["folder_count"] = folder_count
        info["file_count"] = file_count
        return info

    if kind == "image" and ext not in ("heic", "heif", "raw", "cr2", "nef"):
        info["preview_type"] = "image"
        return info
    if ext == "pdf":
        info["preview_type"] = "pdf"
        return info
    if kind == "video" and ext in ("mp4", "webm", "mov", "m4v"):
        info["preview_type"] = "video"
        return info
    if kind == "audio":
        info["preview_type"] = "audio"
        return info

    # Text/code preview
    is_text_ext = ext in TEXT_PREVIEW_EXTS or (mime and mime.startswith("text/"))
    if is_text_ext or st.st_size <= 32 * 1024:
        try:
            with open(target, "rb") as fh:
                raw = fh.read(max_bytes)
            if b"\x00" not in raw[:2048]:
                text = raw.decode("utf-8", errors="replace")
                info["preview_type"] = "text"
                info["text"] = text
                info["truncated"] = st.st_size > max_bytes
                return info
        except OSError:
            pass

    return info


def _unique_dest(dest_dir: str, name: str) -> str:
    candidate = os.path.join(dest_dir, name)
    if not os.path.exists(candidate):
        return candidate
    stem, ext = os.path.splitext(name)
    counter = 2
    while True:
        alt = os.path.join(dest_dir, f"{stem} ({counter}){ext}")
        if not os.path.exists(alt):
            return alt
        counter += 1


def create_folder(parent_dir: str, name: str, indexer: FileIndexer) -> dict[str, Any]:
    parent = normalize_path(parent_dir)
    clean_name = name.strip().replace("/", "-")
    if not clean_name:
        raise ValueError("Klasör adı boş olamaz.")
    dest = os.path.join(parent, clean_name)
    if os.path.exists(dest):
        raise FileExistsError(f"Bu isimde öğe zaten var: {clean_name}")
    os.makedirs(dest, exist_ok=False)
    indexer.upsert_path(dest)
    return {"path": dest, "name": clean_name}


def create_file(parent_dir: str, name: str, indexer: FileIndexer) -> dict[str, Any]:
    parent = normalize_path(parent_dir)
    clean_name = name.strip().replace("/", "-")
    if not clean_name:
        raise ValueError("Dosya adı boş olamaz.")
    dest = os.path.join(parent, clean_name)
    if os.path.exists(dest):
        raise FileExistsError(f"Bu isimde öğe zaten var: {clean_name}")
    with open(dest, "w", encoding="utf-8"):
        pass
    indexer.upsert_path(dest)
    return {"path": dest, "name": clean_name}


def rename_item(path: str, new_name: str, indexer: FileIndexer) -> dict[str, Any]:
    src = normalize_path(path)
    clean_name = new_name.strip().replace("/", "-")
    if not clean_name:
        raise ValueError("Yeni ad boş olamaz.")
    if not os.path.exists(src):
        raise FileNotFoundError(f"Öğe bulunamadı: {src}")
    dest = os.path.join(os.path.dirname(src), clean_name)
    if dest == src:
        return {"path": dest, "name": clean_name}
    if os.path.exists(dest):
        raise FileExistsError(f"Hedef ad zaten mevcut: {clean_name}")
    os.rename(src, dest)
    indexer.remove_path(src)
    indexer.upsert_path(dest)
    return {"path": dest, "name": clean_name}


def copy_items(paths: list[str], dest_dir: str, indexer: FileIndexer) -> list[str]:
    target_dir = normalize_path(dest_dir)
    if not os.path.isdir(target_dir):
        raise NotADirectoryError(f"Hedef klasör bulunamadı: {target_dir}")
    created: list[str] = []
    for raw in paths:
        src = normalize_path(raw)
        if not os.path.exists(src):
            continue
        dest = _unique_dest(target_dir, os.path.basename(src))
        if os.path.isdir(src):
            shutil.copytree(src, dest, symlinks=True)
        else:
            shutil.copy2(src, dest)
        indexer.upsert_path(dest)
        created.append(dest)
    return created


def move_items(paths: list[str], dest_dir: str, indexer: FileIndexer) -> list[str]:
    target_dir = normalize_path(dest_dir)
    if not os.path.isdir(target_dir):
        raise NotADirectoryError(f"Hedef klasör bulunamadı: {target_dir}")
    moved: list[str] = []
    for raw in paths:
        src = normalize_path(raw)
        if not os.path.exists(src):
            continue
        if os.path.dirname(src) == target_dir:
            continue
        dest = _unique_dest(target_dir, os.path.basename(src))
        shutil.move(src, dest)
        indexer.remove_path(src)
        indexer.upsert_path(dest)
        moved.append(dest)
    return moved


def trash_items(paths: list[str], indexer: FileIndexer) -> list[str]:
    """Safely move items to ~/.Trash instead of permanent deletion."""
    trash_dir = os.path.join(str(Path.home()), ".Trash")
    os.makedirs(trash_dir, exist_ok=True)
    trashed: list[str] = []
    for raw in paths:
        src = normalize_path(raw)
        if not os.path.exists(src) or src == "/":
            continue
        base = os.path.basename(src)
        dest = os.path.join(trash_dir, base)
        if os.path.exists(dest):
            stem, ext = os.path.splitext(base)
            dest = os.path.join(trash_dir, f"{stem}_{int(time.time())}{ext}")
        shutil.move(src, dest)
        indexer.remove_path(src)
        trashed.append(src)
    return trashed


def open_in_macos(path: str, action: str = "open") -> None:
    """Trigger native macOS actions (open file, reveal in Finder, open Terminal)."""
    target = normalize_path(path)
    if not os.path.exists(target):
        raise FileNotFoundError(f"Öğe bulunamadı: {target}")
    if action == "reveal":
        subprocess.Popen(["open", "-R", target])
    elif action == "terminal":
        folder = target if os.path.isdir(target) else os.path.dirname(target)
        subprocess.Popen(["open", "-a", "Terminal", folder])
    else:
        subprocess.Popen(["open", target])
