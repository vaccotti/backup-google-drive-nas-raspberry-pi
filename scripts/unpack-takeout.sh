#!/usr/bin/env bash
# Descomprime archivos .zip de Google Takeout en una carpeta del NAS.
# No borra nada del destino y no pisa archivos que ya existen.
set -euo pipefail
export LC_ALL=C

dir="$(dirname "$(readlink -f "$0")")"
if [[ -f "$dir/lib/common.sh" ]]; then
  # shellcheck source=lib/common.sh
  source "$dir/lib/common.sh"
elif [[ -f "$dir/../lib/backup-drive-nas/lib/common.sh" ]]; then
  # shellcheck source=/dev/null
  source "$dir/../lib/backup-drive-nas/lib/common.sh"
else
  printf '%s\n' "No encuentro common.sh" >&2
  exit 1
fi

usage() {
  cat <<'EOF'
Uso: unpack-takeout.sh ORIGEN DESTINO

  ORIGEN   un archivo .zip, o una carpeta con archivos .zip
  DESTINO  carpeta absoluta donde se desarman, por ejemplo /mnt/nas1/google-photos

No borra archivos del destino. Si un archivo ya existe, lo deja como está.
Si algún zip trae una ruta que se sale de la carpeta, no lo abre.
EOF
}

entry_is_unsafe() {
  local name="$1"
  [[ "$name" == /* ]] && return 0
  [[ "$name" == *\\* ]] && return 0
  [[ "$name" == ".." || "$name" == ../* || "$name" == */.. || "$name" == */../* ]] && return 0
  return 1
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" || "$#" -ne 2 ]]; then
  usage
  exit 2
fi

origen="$1"
destino="$2"

[[ -e "$origen" ]] || die "No existe el origen: $origen"
validate_abs_path "$destino" "destino"
parent="$(dirname "$destino")"
[[ -d "$parent" ]] || die "No existe la carpeta padre del destino: $parent"
mkdir -p -- "$destino"

command -v unzip >/dev/null 2>&1 || die "No está instalado unzip. En Raspberry Pi OS: sudo apt install unzip"

shopt -s nullglob
files=()
if [[ -d "$origen" ]]; then
  files=("$origen"/*.zip "$origen"/*.ZIP)
elif [[ -f "$origen" ]]; then
  case "$origen" in
    *.zip | *.ZIP) files=("$origen") ;;
    *) die "Solo acepto archivos .zip. Si Takeout te dio .tgz, pedí el formato zip o descomprimilo con tar." ;;
  esac
else
  die "El origen tiene que ser un archivo .zip o una carpeta: $origen"
fi
shopt -u nullglob

[[ "${#files[@]}" -gt 0 ]] || die "No encontré archivos .zip en $origen"

for zip in "${files[@]}"; do
  printf '%s\n' "Reviso $zip"
  if ! unzip -tqq "$zip" >/dev/null; then
    die "El zip está dañado o no se puede leer: $zip"
  fi
  while IFS= read -r name || [[ -n "${name:-}" ]]; do
    [[ -z "${name:-}" ]] && continue
    if entry_is_unsafe "$name"; then
      die "Ruta insegura dentro de $zip: $name"
    fi
  done < <(unzip -Z1 "$zip")

  printf '%s\n' "Descomprimo $zip"
  set +e
  unzip -n -d "$destino" "$zip"
  rc=$?
  set -e
  # 0 está bien. 1 es una advertencia: con -n, unzip avisa si el archivo ya existía.
  # El zip ya pasó unzip -t, así que no seguimos si el código es más grave.
  if [[ "$rc" -gt 1 ]]; then
    die "unzip falló con código ${rc} en $zip"
  fi
done

printf '%s\n' "Listo. No se pisó ningún archivo que ya existía."
