#!/usr/bin/env bash
# Starts LLM-Leitstand and opens the browser. If it is already running, only the
# browser is opened. Set up with ./einrichten.sh.
#   ./run.sh               start in the background (log: daten/leitstand.log)
#   ./run.sh --vordergrund run in the terminal (Ctrl+C quits)
set -euo pipefail
DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
BIN="$DIR/bin/llm-leitstand"
URL="http://127.0.0.1:8765/"
mkdir -p "$DIR/daten"

if [ ! -x "$BIN" ]; then
  meldung="The program is missing. Please run ./einrichten.sh in a terminal first ($DIR)."
  echo "$meldung" >&2
  if command -v notify-send >/dev/null 2>&1; then notify-send "LLM-Leitstand" "$meldung" || true; fi
  exit 1
fi

if curl -fsS -m 2 "${URL}api/ping" >/dev/null 2>&1; then
  xdg-open "$URL" >/dev/null 2>&1 &
  exit 0
fi

if [ "${1:-}" = "--vordergrund" ]; then
  exec "$BIN" -daten "$DIR/daten" -oeffnen
fi
setsid "$BIN" -daten "$DIR/daten" -oeffnen >>"$DIR/daten/leitstand.log" 2>&1 </dev/null &
