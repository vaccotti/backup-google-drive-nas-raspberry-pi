#!/usr/bin/env bash
# Funciones chicas para las pruebas. No es parte de la instalación.

fail() {
  printf 'FALLO: %s\n' "$*" >&2
  exit 1
}

write_config() {
  local file="$1"
  local nas1="$2"
  local nas2="$3"
  local log_dir="$4"
  cat >"$file" <<EOF
BACKUP_USER="pi"
RCLONE_REMOTE="drive"
RCLONE_SOURCE_PATH=""
NAS1_MOUNT="${nas1}"
NAS2_MOUNT="${nas2}"
DRIVE_SUBDIR="google-drive"
BACKUP_DIR_NAME="_BORRADOS"
RETENTION_DAYS="30"
LOG_DIR="${log_dir}"
RCLONE_TRANSFERS="4"
RCLONE_CHECKERS="8"
RCLONE_TPSLIMIT="8"
RCLONE_MAX_DURATION="48m"
RCLONE_LOG_LEVEL="INFO"
RCLONE_EXPORT_FORMATS="docx,xlsx,pptx,svg"
RCLONE_LOCAL_ENCODING="Slash,LtGt,DoubleQuote,Colon,Question,Asterisk,Pipe,BackSlash,Ctl,RightSpace,RightPeriod,InvalidUtf8,Dot"
RSYNC_MODIFY_WINDOW="2"
SERVICE_TIMEOUT_DRIVE="55min"
SERVICE_TIMEOUT_NAS="24h"
LOCK_WAIT_SECONDS="2"
DRIVE_CALENDAR="*-*-* 02:00:00"
NAS_CALENDAR="*-*-* 03:00:00"
RSYNC_EXCLUDES=(
  "/System Volume Information"
  '/\$RECYCLE.BIN'
  "/.recycle"
  "/.Trashes"
)
EOF
  chmod 600 "$file"
}
