#!/usr/bin/env bash
# Falla si el repo incluye datos de una máquina real.
# Este archivo está fuera del escaneo: los patrones viven acá.
set -euo pipefail

root="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
cd "$root"

fail() {
  printf 'FALLO: %s\n' "$*" >&2
  exit 1
}

# El escaneo no se incluye a sí mismo, porque acá están los patrones.
mapfile -d '' files < <(find . -type f \
  ! -path './.git/*' \
  ! -path './tests/test-privacy.sh' \
  -print0)

if [[ "${#files[@]}" -eq 0 ]]; then
  fail "no encontré archivos para escanear"
fi

scan() {
  local label="$1"
  local pattern="$2"
  local hits
  # -a trata el archivo como texto. El patrón es regex de grep -E.
  hits="$(grep -a -n -E -e "$pattern" "${files[@]}" || true)"
  if [[ -n "$hits" ]]; then
    printf '%s\n' "$hits" >&2
    fail "apareció ${label}"
  fi
}

# Las agujas se arman en partes para que este archivo tampoco
# contenga las cadenas que no queremos en el repositorio.
scan "una ruta real del script de origen" '/srv/'"nas"
scan "una marca de un disco concreto" 'we'"line"'|sd'"vn"'|pape'"lera"
scan "el nombre viejo de la carpeta de retención" 'BORRADOS-'"30"'|backup-'"nas1"
scan "un usuario o una red personal" 'vac'"cotti"'|tail'"scale"'|ts\.'"net"
scan "un correo" '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'
scan "una IPv4" '(^|[^0-9])([0-9]{1,3}\.){3}[0-9]{1,3}([^0-9]|$)'
scan "una raya larga" $'\u2014|\u2013'

printf '%s\n' "ok: privacidad"
