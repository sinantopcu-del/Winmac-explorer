#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PORT="${1:-8765}"

PYTHON_BIN="python3"
if command -v /opt/homebrew/bin/python3.14 >/dev/null 2>&1; then
  PYTHON_BIN="/opt/homebrew/bin/python3.14"
fi

echo "WinMac Explorer başlatılıyor: http://127.0.0.1:${PORT}"
(sleep 1 && open "http://127.0.0.1:${PORT}") &

exec "${PYTHON_BIN}" "${DIR}/server.py" --port "${PORT}"
