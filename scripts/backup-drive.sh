#!/usr/bin/env bash
# Copia de solo lectura de Google Drive hacia NAS1.
# rclone copy, nunca sync: si algo desaparece de Drive, queda en el NAS.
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

load_config
validate_abs_path "$NAS1_MOUNT" "NAS1"
prepare_log "${LOG_DIR}/drive.log"

log_line "inicio copia de Drive (usuario de la config: ${BACKUP_USER})"

require_mount "$NAS1_MOUNT" "NAS1"
command -v rclone >/dev/null 2>&1 || die "No está instalado rclone."

# No espera: el corte de systemd está pensado para la copia, no para una espera larga.
# Si el espejo sigue corriendo, esta corrida falla y el timer lo reintenta a la noche siguiente.
acquire_lock nowait
require_mount "$NAS1_MOUNT" "NAS1"

dest="$(join_path "$NAS1_MOUNT" "$DRIVE_SUBDIR")"
if [[ -n "$DRIVE_SUBDIR" ]]; then
  validate_abs_path "$dest" "destino de Drive"
fi

src="${RCLONE_REMOTE}:"
if [[ -n "${RCLONE_SOURCE_PATH}" ]]; then
  src="${RCLONE_REMOTE}:${RCLONE_SOURCE_PATH#/}"
fi

log_line "origen ${src} destino ${dest} límite ${RCLONE_MAX_DURATION}"

before=0
if [[ -f "$LOG_FILE" ]]; then
  before="$(stat -c '%s' "$LOG_FILE")"
fi

set +e
rclone copy "$src" "$dest" \
  --drive-export-formats "$RCLONE_EXPORT_FORMATS" \
  --transfers "$RCLONE_TRANSFERS" \
  --checkers "$RCLONE_CHECKERS" \
  --tpslimit "$RCLONE_TPSLIMIT" \
  --local-encoding "$RCLONE_LOCAL_ENCODING" \
  --max-duration "$RCLONE_MAX_DURATION" \
  --cutoff-mode hard \
  --log-file "$LOG_FILE" \
  --log-level "$RCLONE_LOG_LEVEL" \
  --stats 5m
rc=$?
set -e

if [[ "$rc" -eq 0 ]]; then
  log_line "copia completa"
  exit 0
fi

# 10: rclone 1.64 o más nuevo llegó a --max-duration.
# 7: en rclone más viejo el mismo corte salía como error fatal.
# Solo aceptamos el 7 si ESTA corrida lo escribió en el log.
# Un 7 de una noche anterior, o un 7 de verdad (cuenta suspendida), no.
incomplete=0
if [[ "$rc" -eq 10 ]]; then
  incomplete=1
elif [[ "$rc" -eq 7 ]]; then
  # pipefail apagado: grep -q puede cerrar el tubo antes y tail recibe SIGPIPE.
  set +o pipefail
  if tail -c +"$((before + 1))" "$LOG_FILE" 2>/dev/null | grep -q "max transfer duration reached"; then
    incomplete=1
  fi
  set -o pipefail
fi

if [[ "$incomplete" -eq 1 ]]; then
  log_line "copia incompleta: rclone cortó por --max-duration (código ${rc}). La próxima corrida sigue con lo que falta."
  exit "$rc"
fi

log_line "rclone terminó con error (código ${rc})."
exit "$rc"
