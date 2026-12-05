"""Shared file-kind classification helpers."""

from __future__ import annotations

KIND_EXTENSIONS: dict[str, set[str]] = {
    "image": {
        "png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "ico",
        "heic", "heif", "tiff", "tif", "raw", "cr2", "nef", "avif",
    },
    "video": {
        "mp4", "mov", "mkv", "avi", "webm", "wmv", "flv", "m4v", "mpeg", "mpg",
    },
    "audio": {
        "mp3", "wav", "flac", "aac", "ogg", "m4a", "wma", "aiff", "opus",
    },
    "doc": {
        "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "rtf",
        "md", "markdown", "csv", "tsv", "pages", "numbers", "key", "odt", "ods", "epub",
    },
    "code": {
        "py", "js", "jsx", "ts", "tsx", "html", "htm", "css", "scss", "json",
        "yaml", "yml", "toml", "xml", "sql", "sh", "bash", "zsh", "swift",
        "go", "rs", "c", "cpp", "h", "hpp", "java", "kt", "rb", "php", "env",
        "ini", "cfg", "conf", "log",
    },
    "archive": {
        "zip", "tar", "gz", "bz2", "xz", "7z", "rar", "dmg", "iso", "pkg",
    },
    "app": {"app", "exe", "msi", "deb"},
}

EXT_TO_KIND: dict[str, str] = {
    ext: kind for kind, exts in KIND_EXTENSIONS.items() for ext in exts
}

KIND_LABELS_TR: dict[str, str] = {
    "folder": "Dosya Klasörü",
    "image": "Resim",
    "video": "Video",
    "audio": "Ses",
    "doc": "Belge",
    "code": "Kod / Metin",
    "archive": "Arşiv",
    "app": "Uygulama",
    "other": "Dosya",
}

TEXT_PREVIEW_EXTS: set[str] = (
    KIND_EXTENSIONS["code"]
    | {"txt", "md", "markdown", "csv", "tsv", "rtf", "gitignore", "dockerfile"}
)


def classify_kind(ext: str, is_dir: bool) -> str:
    """Classify a file extension into a canonical kind."""
    if is_dir:
        return "app" if ext.lower() == "app" else "folder"
    return EXT_TO_KIND.get(ext.lower().lstrip("."), "other")


def human_type_label(ext: str, is_dir: bool) -> str:
    """Return a human-readable Turkish type label for details view."""
    kind = classify_kind(ext, is_dir)
    if kind == "folder":
        return KIND_LABELS_TR["folder"]
    if ext:
        base = KIND_LABELS_TR.get(kind, "Dosya")
        return f"{ext.upper()} {base}"
    return KIND_LABELS_TR.get(kind, "Dosya")
