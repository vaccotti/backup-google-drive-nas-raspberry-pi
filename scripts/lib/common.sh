#!/usr/bin/env bash
# Funciones compartidas. No se ejecuta solo: lo incluyen los otros scripts.

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  printf '%s\n' "Este archivo se incluye desde otros scripts, no se ejecuta solo." >&2
  exit 1
fi

die() {
  printf 'ERROR: %s\n' "$*" >&2
  if [[ -n "${LOG_FILE:-}" ]]; then
    printf '%s ERROR: %s\n' "$(date '+%F %T')" "$*" >>"$LOG_FILE" || true
  fi
  exit 1
}

log_line() {
  local line
  line="$(date '+%F %T') $*"
  printf '%s\n' "$line"
  if [[ -n "${LOG_FILE:-}" ]]; then
    printf '%s\n' "$line" >>"$LOG_FILE"
  fi
}

# Carga BACKUP_CONFIG (por defecto /etc/backup-drive-nas/backup.conf).
load_config() {
  local file perm other
  file="${BACKUP_CONFIG:-/etc/backup-drive-nas/backup.conf}"
  [[ -f "$file" ]] || die "No existe el archivo de configuración: $file"

  perm="$(stat -c '%a' "$file")"
  other="${perm: -1}"
  case "$other" in
    2 | 3 | 6 | 7)
      die "La configuración no puede ser escribible por otros: $file (modo $perm)."
      ;;
  esac

  # Valores por si el archivo no los trae. El source los pisa.
  BACKUP_USER="${BACKUP_USER:-}"
  RCLONE_REMOTE="${RCLONE_REMOTE:-drive}"
  RCLONE_SOURCE_PATH="${RCLONE_SOURCE_PATH:-}"
  NAS1_MOUNT="${NAS1_MOUNT:-}"
  NAS2_MOUNT="${NAS2_MOUNT:-}"
  DRIVE_SUBDIR="${DRIVE_SUBDIR-google-drive}"
  BACKUP_DIR_NAME="${BACKUP_DIR_NAME:-_BORRADOS}"
  RETENTION_DAYS="${RETENTION_DAYS:-30}"
  LOG_DIR="${LOG_DIR:-/var/log/backup-drive-nas}"
  RCLONE_TRANSFERS="${RCLONE_TRANSFERS:-4}"
  RCLONE_CHECKERS="${RCLONE_CHECKERS:-8}"
  RCLONE_TPSLIMIT="${RCLONE_TPSLIMIT:-8}"
  RCLONE_MAX_DURATION="${RCLONE_MAX_DURATION:-48m}"
  RCLONE_LOG_LEVEL="${RCLONE_LOG_LEVEL:-INFO}"
  RCLONE_EXPORT_FORMATS="${RCLONE_EXPORT_FORMATS:-docx,xlsx,pptx,svg}"
  RCLONE_LOCAL_ENCODING="${RCLONE_LOCAL_ENCODING:-Slash,LtGt,DoubleQuote,Colon,Question,Asterisk,Pipe,BackSlash,Ctl,RightSpace,RightPeriod,InvalidUtf8,Dot}"
  RSYNC_MODIFY_WINDOW="${RSYNC_MODIFY_WINDOW:-2}"
  SERVICE_TIMEOUT_DRIVE="${SERVICE_TIMEOUT_DRIVE:-55min}"
  SERVICE_TIMEOUT_NAS="${SERVICE_TIMEOUT_NAS:-24h}"
  LOCK_WAIT_SECONDS="${LOCK_WAIT_SECONDS:-4200}"
  DRIVE_CALENDAR="${DRIVE_CALENDAR:-*-*-* 02:00:00}"
  NAS_CALENDAR="${NAS_CALENDAR:-*-*-* 03:00:00}"
  if [[ -z "${RSYNC_EXCLUDES+x}" ]]; then
    RSYNC_EXCLUDES=()
  fi

  # shellcheck disable=SC1090
  source "$file"

  [[ -n "${BACKUP_USER}" ]] || die "Falta BACKUP_USER en $file"
  [[ -n "${RCLONE_REMOTE}" ]] || die "Falta RCLONE_REMOTE en $file"
  [[ -n "${NAS1_MOUNT}" ]] || die "Falta NAS1_MOUNT en $file"
  [[ -n "${NAS2_MOUNT}" ]] || die "Falta NAS2_MOUNT en $file"
  [[ -n "${BACKUP_DIR_NAME}" ]] || die "Falta BACKUP_DIR_NAME en $file"
  [[ -n "${LOG_DIR}" ]] || die "Falta LOG_DIR en $file"
  [[ "${RETENTION_DAYS}" =~ ^[0-9]+$ ]] || die "RETENTION_DAYS tiene que ser un número entero."
  [[ "${RSYNC_MODIFY_WINDOW}" =~ ^[0-9]+$ ]] || die "RSYNC_MODIFY_WINDOW tiene que ser un número entero."
  [[ "${LOCK_WAIT_SECONDS}" =~ ^[0-9]+$ ]] || die "LOCK_WAIT_SECONDS tiene que ser un número entero."
  [[ "${RCLONE_TRANSFERS}" =~ ^[0-9]+$ ]] || die "RCLONE_TRANSFERS tiene que ser un número entero."
  [[ "${RCLONE_CHECKERS}" =~ ^[0-9]+$ ]] || die "RCLONE_CHECKERS tiene que ser un número entero."
  [[ "${RCLONE_TPSLIMIT}" =~ ^[0-9]+$ ]] || die "RCLONE_TPSLIMIT tiene que ser un número entero."
  [[ "${RCLONE_REMOTE}" =~ ^[A-Za-z0-9._-]+$ ]] || die "RCLONE_REMOTE tiene caracteres no permitidos."
  [[ "${BACKUP_DIR_NAME}" =~ ^[A-Za-z0-9._-]+$ ]] || die "BACKUP_DIR_NAME tiene caracteres no permitidos."
  [[ "${BACKUP_USER}" =~ ^[A-Za-z0-9._-]+$ ]] || die "BACKUP_USER tiene caracteres no permitidos."

  if [[ -z "${RSYNC_EXCLUDES+x}" ]]; then
    RSYNC_EXCLUDES=()
  fi
}

join_path() {
  local base="${1%/}"
  local sub="${2#/}"
  if [[ -z "$sub" ]]; then
    printf '%s\n' "$base"
  else
    printf '%s/%s\n' "$base" "$sub"
  fi
}

# Rechaza /, /mnt, /home y otras raíces donde un --delete sería un desastre.
validate_abs_path() {
  local p="$1"
  local label="$2"
  local stripped
  [[ "$p" == /* ]] || die "${label}: la ruta tiene que ser absoluta ($p)."
  [[ "$p" != *".."* ]] || die "${label}: la ruta no puede contener .. ($p)."
  [[ "$p" != *" "* ]] || die "${label}: la ruta no puede tener espacios ($p). Usá un punto de montaje simple, por ejemplo /mnt/nas1."
  case "$p" in
    *'|' | *'&' | *'`' | *$'\n'* | *$'\t'* | *\\*)
      die "${label}: la ruta tiene caracteres no permitidos ($p)."
      ;;
  esac
  stripped="${p%/}"
  case "$stripped" in
    "" | / | /bin | /boot | /dev | /etc | /home | /lib | /lib64 | /media | /mnt | /opt | /proc | /root | /run | /sbin | /srv | /sys | /tmp | /usr | /var | /usr/local | /usr/bin | /usr/local/bin)
      die "${label}: $p es demasiado general para un backup que puede borrar archivos."
      ;;
  esac
}

require_mount() {
  local path="$1"
  local label="$2"
  if [[ "${BACKUP_SKIP_MOUNT_CHECK:-0}" == "1" ]]; then
    [[ -d "$path" ]] || die "${label} no existe: $path. Cancelo."
    return 0
  fi
  if ! mountpoint -q "$path"; then
    die "${label} no está montado ($path). Cancelo para no borrar datos por error."
  fi
}

# True si el nombre de la raíz del disco es basura conocida o la carpeta de retención.
is_ignored_name() {
  local base="$1"
  local pat name
  [[ "$base" == "$BACKUP_DIR_NAME" ]] && return 0
  for pat in "${RSYNC_EXCLUDES[@]}"; do
    name="${pat#/}"
    name="${name%%/*}"
    # Sin comillas a la derecha: el patrón de la config puede traer un glob.
    # shellcheck disable=SC2053
    [[ "$base" == $name ]] && return 0
  done
  return 1
}

# Hay al menos un archivo regular que no vive en una carpeta de basura.
# Un disco solo con "System Volume Information", o un directorio vacío,
# no alcanza: si no, el --delete del espejo vaciaría el otro disco.
source_has_payload() {
  local path="$1"
  local entry base found
  [[ -d "$path" ]] || return 1
  local dotglob_was=0
  shopt -q dotglob && dotglob_was=1
  shopt -s nullglob dotglob
  local entries=("$path"/*)
  shopt -u nullglob
  if [[ "$dotglob_was" -eq 0 ]]; then
    shopt -u dotglob
  fi
  [[ ${#entries[@]} -gt 0 ]] || return 1
  for entry in "${entries[@]}"; do
    base="$(basename "$entry")"
    if is_ignored_name "$base"; then
      continue
    fi
    if [[ -f "$entry" && ! -L "$entry" ]]; then
      return 0
    fi
    if [[ -d "$entry" && ! -L "$entry" ]]; then
      found="$(find "$entry" -xdev -type f -print -quit 2>/dev/null || true)"
      if [[ -n "$found" ]]; then
        return 0
      fi
    fi
  done
  return 1
}

prepare_log() {
  LOG_FILE="$1"
  if ! mkdir -p -- "$LOG_DIR"; then
    die "No puedo crear el directorio de logs $LOG_DIR."
  fi
  if ! touch -- "$LOG_FILE"; then
    die "No puedo escribir el log $LOG_FILE."
  fi
}

# mode: nowait (la copia de Drive) o wait (el espejo).
acquire_lock() {
  local mode="$1"
  local lock_file
  lock_file="${LOCK_FILE:-$LOG_DIR/backup.lock}"
  mkdir -p -- "$(dirname "$lock_file")"
  exec 9>>"$lock_file"
  if [[ "$mode" == "nowait" ]]; then
    if ! flock -n 9; then
      die "Otro backup está en curso. No los superpongas."
    fi
  elif [[ "$mode" == "wait" ]]; then
    if ! flock -w "${LOCK_WAIT_SECONDS}" 9; then
      die "Otro backup sigue en curso después de ${LOCK_WAIT_SECONDS} segundos."
    fi
  else
    die "Modo de lock desconocido: $mode"
  fi
}
