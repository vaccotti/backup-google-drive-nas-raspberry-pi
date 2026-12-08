#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

root="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
script="$root/scripts/unpack-takeout.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fail() {
  printf 'FALLO: %s\n' "$*" >&2
  exit 1
}

python3 - "$tmp" <<'PY'
import sys, zipfile
from pathlib import Path
tmp = Path(sys.argv[1])
with zipfile.ZipFile(tmp / "ok.zip", "w") as z:
    z.writestr("fotos/a.txt", "hola")
    z.writestr("fotos/sub/b.txt", "chau")
with zipfile.ZipFile(tmp / "escape.zip", "w") as z:
    z.writestr("../escape.txt", "no")
with zipfile.ZipFile(tmp / "absoluto.zip", "w") as z:
    z.writestr("/tmp/backup-drive-nas-unpack-pwn.txt", "no")
with zipfile.ZipFile(tmp / "barra.zip", "w") as z:
    z.writestr("fotos\\..\\escape.txt", "no")
PY

dest="$tmp/dest"
mkdir -p "$dest"
bash "$script" "$tmp/ok.zip" "$dest" >"$tmp/ok.out"
[[ "$(cat "$dest/fotos/a.txt")" == "hola" ]] || fail "no descomprimió a.txt"
[[ "$(cat "$dest/fotos/sub/b.txt")" == "chau" ]] || fail "no descomprimió b.txt"

printf '%s\n' "cambiado" >"$dest/fotos/a.txt"
bash "$script" "$tmp/ok.zip" "$dest" >"$tmp/otra.out"
[[ "$(cat "$dest/fotos/a.txt")" == "cambiado" ]] || fail "pisó un archivo que ya existía"
grep -q 'Listo' "$tmp/otra.out" || fail "la segunda pasada no terminó bien"

fuera="$tmp/escape.txt"
rm -f "$fuera" /tmp/backup-drive-nas-unpack-pwn.txt
set +e
bash "$script" "$tmp/escape.zip" "$dest" >"$tmp/escape.out" 2>&1
rc=$?
set -e
[[ "$rc" -ne 0 ]] || fail "aceptó un zip con .."
[[ ! -e "$fuera" ]] || fail "escribió fuera del destino"
grep -q 'insegura' "$tmp/escape.out" || fail "no explicó la ruta insegura"

set +e
bash "$script" "$tmp/absoluto.zip" "$dest" >"$tmp/abs.out" 2>&1
rc=$?
set -e
[[ "$rc" -ne 0 ]] || fail "aceptó un zip con ruta absoluta"
[[ ! -e /tmp/backup-drive-nas-unpack-pwn.txt ]] || fail "escribió una ruta absoluta"
rm -f /tmp/backup-drive-nas-unpack-pwn.txt

set +e
bash "$script" "$tmp/barra.zip" "$dest" >"$tmp/barra.out" 2>&1
rc=$?
set -e
[[ "$rc" -ne 0 ]] || fail "aceptó un zip con barras invertidas"

set +e
bash "$script" "$tmp/ok.zip" /tmp >"$tmp/amplio.out" 2>&1
rc=$?
set -e
[[ "$rc" -ne 0 ]] || fail "aceptó /tmp como destino"

# Carpeta con varios zip buenos.
mkdir -p "$tmp/lote" "$tmp/lote-dest"
cp "$tmp/ok.zip" "$tmp/lote/uno.zip"
bash "$script" "$tmp/lote" "$tmp/lote-dest" >"$tmp/lote.out"
[[ -f "$tmp/lote-dest/fotos/a.txt" ]] || fail "no descomprimió la carpeta"

printf '%s\n' "ok: takeout"
