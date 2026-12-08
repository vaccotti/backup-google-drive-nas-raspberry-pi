#!/usr/bin/env bash
# Espejo de NAS1 hacia NAS2.
# --delete refleja los borrados de NAS1. --backup guarda lo reemplazado
# en una carpeta por día, y después se purgan las que pasan de RETENTION_DAYS.
set -euo pipefail
export LC_ALL=C

# Borra carpetas YYYY-MM-DD anteriores al límite. No sigue enlaces.
purge_old_backups() {
  local root="$1"
  local days="$2"
  local lim d n target real_root real_d
  [[ -d "$root" ]] || return 0
  real_root="$(readlink -f "$root")"
  lim="$(date -d "${days} days ago" +%F)"
  for d in "$root"/*/; do
    [[ -d "$d" ]] || continue
    target="${d%/}"
    n="$(basename "$target")"
    [[ "$n" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || continue
    if [[ -L "$target" ]]; then
      log_line "no borro ${n}: es un enlace"
      continue
    fi
    real_d="$(readlink -f "$target")"
    case "$real_d" in
      "$real_root"/*) ;;
      *)
        log_line "no borro ${n}: quedó afuera de ${real_root}"
        continue
        ;;
    esac
    if [[ "$n" < "$lim" ]]; then
      log_line "borro respaldo viejo ${n}"
      rm -rf -- "$target"
    fi
  done
}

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

load_config
validate_abs_path "$NAS1_MOUNT" "NAS1"
validate_abs_path "$NAS2_MOUNT" "NAS2"
if [[ "$NAS1_MOUNT" == "$NAS2_MOUNT" ]]; then
  die "NAS1 y NAS2 no pueden ser el mismo punto de montaje."
fi

prepare_log "${LOG_DIR}/nas.log"
log_line "inicio espejo NAS1 -> NAS2 (usuario de la config: ${BACKUP_USER})"

require_mount "$NAS1_MOUNT" "NAS1"
require_mount "$NAS2_MOUNT" "NAS2"

src="$NAS1_MOUNT"
dest="$NAS2_MOUNT"

if ! source_has_payload "$src"; then
  log_line "origen vacío o solo con basura de disco (${src}). Cancelo para no borrar el destino con --delete."
  exit 1
fi

# Espera a que termine la copia de Drive si todavía tiene el lock.
acquire_lock wait

require_mount "$NAS1_MOUNT" "NAS1"
require_mount "$NAS2_MOUNT" "NAS2"
if ! source_has_payload "$src"; then
  log_line "origen vacío o solo con basura de disco (${src}). Cancelo para no borrar el destino con --delete."
  exit 1
fi

mkdir -p -- "$dest"
hoy="$(date +%F)"
backup_root="$(join_path "$dest" "$BACKUP_DIR_NAME")"
backup_today="${backup_root}/${hoy}"
mkdir -p -- "$backup_root"

args=(
  -rt
  --modify-window="$RSYNC_MODIFY_WINDOW"
  --delete
  --backup
  --backup-dir="$backup_today"
  --stats
)
for pat in "${RSYNC_EXCLUDES[@]}"; do
  args+=(--exclude="$pat")
done
args+=(--exclude="/${BACKUP_DIR_NAME}")
args+=("${src}/" "${dest}/")

log_line "rsync ${src}/ -> ${dest}/ respaldo ${backup_today}"

set +e
rsync "${args[@]}" 2>&1 | tee -a "$LOG_FILE"
rc="${PIPESTATUS[0]}"
set -e

log_line "rsync terminó con código ${rc}"
purge_old_backups "$backup_root" "$RETENTION_DAYS"
exit "$rc"
