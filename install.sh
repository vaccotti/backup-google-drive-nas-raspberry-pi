#!/usr/bin/env bash
# Instala scripts, configuración de ejemplo y unidades de systemd.
# No pisa una configuración que ya exista, salvo que lo pidas en la pregunta.
set -euo pipefail
export LC_ALL=C

ROOT="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

DESTDIR=""
ASSUME_YES=0
ENABLE=0

usage() {
  cat <<'EOF'
Uso: sudo ./install.sh [--yes] [--enable] [--destdir RUTA]

Copia los scripts a /usr/local/bin, la configuración de ejemplo a
/etc/backup-drive-nas/backup.conf y las unidades a /etc/systemd/system.

  --yes       no hace preguntas. Si la configuración ya existe, la deja.
              No activa los timers, salvo que también pases --enable.
  --enable    activa los timers. Con --yes lo hace directo. Sin --yes, pregunta.
  --destdir   instala debajo de esa carpeta, sin systemctl y sin ser root.
              Sirve para revisar el resultado antes de tocar la máquina.

La configuración existente no se reemplaza sola. Hay que confirmarlo.
EOF
}

is_yes() {
  case "$1" in
    s | S | si | SI | sí | Sí | Si) return 0 ;;
    *) return 1 ;;
  esac
}

confirm() {
  local ans
  printf '%s (s/N) ' "$1"
  read -r ans || true
  is_yes "${ans:-}"
}

assert_unit_value() {
  local label="$1"
  local value="$2"
  [[ -n "$value" ]] || die "${label} está vacío."
  case "$value" in
    *'|' | *'&' | *$'\n'* | *'__'* | *\\*)
      die "${label} tiene caracteres que no puedo copiar a la unidad de systemd: ${value}"
      ;;
  esac
}

render_unit() {
  local src="$1"
  local dst="$2"
  sed \
    -e "s|__BACKUP_USER__|${BACKUP_USER}|g" \
    -e "s|__NAS1_MOUNT__|${NAS1_MOUNT}|g" \
    -e "s|__NAS2_MOUNT__|${NAS2_MOUNT}|g" \
    -e "s|__TIMEOUT_DRIVE__|${SERVICE_TIMEOUT_DRIVE}|g" \
    -e "s|__TIMEOUT_NAS__|${SERVICE_TIMEOUT_NAS}|g" \
    -e "s|__DRIVE_CALENDAR__|${DRIVE_CALENDAR}|g" \
    -e "s|__NAS_CALENDAR__|${NAS_CALENDAR}|g" \
    "$src" >"$dst"
  if grep -q '__[A-Z0-9_]*__' "$dst"; then
    die "Quedó un marcador sin reemplazar en $dst"
  fi
  chmod 644 "$dst"
}

while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --yes) ASSUME_YES=1 ;;
    --enable) ENABLE=1 ;;
    --destdir)
      shift
      [[ -n "${1:-}" ]] || die "--destdir necesita una ruta."
      DESTDIR="$1"
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      die "Opción desconocida: $1. --help muestra el uso."
      ;;
  esac
  shift
done

if [[ "$ASSUME_YES" -eq 0 && ! -t 0 ]]; then
  die "No hay una terminal interactiva. Para instalar sin preguntas: sudo ./install.sh --yes"
fi

if [[ -n "$DESTDIR" ]]; then
  mkdir -p -- "$DESTDIR"
  DESTDIR="$(readlink -f "$DESTDIR")"
  [[ "$DESTDIR" != "/" ]] || die "--destdir no puede ser /."
else
  if [[ "$(id -u)" -ne 0 ]]; then
    die "Hace falta root. Corré: sudo ./install.sh"
  fi
fi

prefix=""
if [[ -n "$DESTDIR" ]]; then
  prefix="$DESTDIR"
fi

cat <<EOF
Voy a instalar los scripts en ${prefix}/usr/local/bin
y las unidades en ${prefix}/etc/systemd/system.
La configuración va a ${prefix}/etc/backup-drive-nas/backup.conf.
Si ese archivo ya existe, no lo piso salvo que me lo pidas.
EOF

if [[ "$ASSUME_YES" -eq 0 ]]; then
  confirm "¿Sigo con la instalación?" || die "Instalación cancelada."
fi

lib_dir="${prefix}/usr/local/lib/backup-drive-nas"
bin_dir="${prefix}/usr/local/bin"
conf_dir="${prefix}/etc/backup-drive-nas"
unit_dir="${prefix}/etc/systemd/system"
conf_file="${conf_dir}/backup.conf"

install -d -m 0755 "$lib_dir/lib" "$bin_dir" "$conf_dir" "$unit_dir"
install -m 0755 "$ROOT/scripts/backup-drive.sh" "$lib_dir/backup-drive.sh"
install -m 0755 "$ROOT/scripts/backup-nas.sh" "$lib_dir/backup-nas.sh"
install -m 0755 "$ROOT/scripts/unpack-takeout.sh" "$lib_dir/unpack-takeout.sh"
install -m 0755 "$ROOT/scripts/lib/common.sh" "$lib_dir/lib/common.sh"
ln -sfn ../lib/backup-drive-nas/backup-drive.sh "$bin_dir/backup-drive.sh"
ln -sfn ../lib/backup-drive-nas/backup-nas.sh "$bin_dir/backup-nas.sh"
ln -sfn ../lib/backup-drive-nas/unpack-takeout.sh "$bin_dir/unpack-takeout.sh"

if [[ -f "$conf_file" ]]; then
  replace=0
  if [[ "$ASSUME_YES" -eq 1 ]]; then
    printf '%s\n' "Ya existe $conf_file. No lo modifico."
  elif confirm "Ya existe $conf_file. ¿Lo reemplazo con el ejemplo? Se pierde lo que tiene ahora."; then
    replace=1
  else
    printf '%s\n' "Mantengo la configuración actual."
  fi
  if [[ "$replace" -eq 1 ]]; then
    install -m 0640 "$ROOT/config/backup.conf.example" "$conf_file"
    printf '%s\n' "Reemplacé $conf_file con el ejemplo."
  fi
else
  install -m 0640 "$ROOT/config/backup.conf.example" "$conf_file"
  printf '%s\n' "Copié el ejemplo en $conf_file. Revisalo antes de activar los timers."
fi

BACKUP_CONFIG="$conf_file"
load_config
validate_abs_path "$NAS1_MOUNT" "NAS1"
validate_abs_path "$NAS2_MOUNT" "NAS2"
assert_unit_value "SERVICE_TIMEOUT_DRIVE" "$SERVICE_TIMEOUT_DRIVE"
assert_unit_value "SERVICE_TIMEOUT_NAS" "$SERVICE_TIMEOUT_NAS"
assert_unit_value "DRIVE_CALENDAR" "$DRIVE_CALENDAR"
assert_unit_value "NAS_CALENDAR" "$NAS_CALENDAR"

if [[ -z "$DESTDIR" ]]; then
  if ! id "$BACKUP_USER" >/dev/null 2>&1; then
    die "El usuario ${BACKUP_USER} no existe. Editá ${conf_file} y volvé a correr la instalación."
  fi
fi

log_target="${prefix}${LOG_DIR}"
install -d -m 0755 "$log_target"

if [[ -z "$DESTDIR" ]]; then
  chown "$BACKUP_USER:$BACKUP_USER" "$conf_file" "$log_target"
  chmod 640 "$conf_file"
fi

render_unit "$ROOT/systemd/backup-drive.service.in" "$unit_dir/backup-drive.service"
render_unit "$ROOT/systemd/backup-drive.timer.in" "$unit_dir/backup-drive.timer"
render_unit "$ROOT/systemd/backup-nas.service.in" "$unit_dir/backup-nas.service"
render_unit "$ROOT/systemd/backup-nas.timer.in" "$unit_dir/backup-nas.timer"

printf '\n%s\n' "Quedó así:"
printf '  usuario: %s\n' "$BACKUP_USER"
printf '  NAS1: %s\n' "$NAS1_MOUNT"
printf '  NAS2: %s\n' "$NAS2_MOUNT"
printf '  copia de Drive: %s\n' "$DRIVE_CALENDAR"
printf '  espejo: %s\n' "$NAS_CALENDAR"
printf '  corte de rclone: %s, tope de systemd: %s\n' "$RCLONE_MAX_DURATION" "$SERVICE_TIMEOUT_DRIVE"

if [[ -n "$DESTDIR" ]]; then
  printf '%s\n' "Instalación de prueba en $DESTDIR. No toqué systemd."
  exit 0
fi

systemctl daemon-reload

do_enable=0
if [[ "$ENABLE" -eq 1 && "$ASSUME_YES" -eq 1 ]]; then
  do_enable=1
elif [[ "$ASSUME_YES" -eq 0 ]]; then
  if confirm "¿Activo los timers ahora? Hacelo solo si rclone ya está configurado y los discos montan."; then
    do_enable=1
  fi
fi

if [[ "$do_enable" -eq 1 ]]; then
  systemctl enable --now backup-drive.timer backup-nas.timer
  printf '%s\n' "Timers activos. Mirá: systemctl list-timers 'backup-*'"
else
  cat <<'EOF'
Los timers no quedaron activos. Cuando rclone y los discos estén listos:

  sudo systemctl enable --now backup-drive.timer backup-nas.timer

Antes podés probar una corrida a mano:

  sudo systemctl start backup-drive.service
  journalctl -u backup-drive.service -n 50 --no-pager
EOF
fi

cat <<'EOF'

Si más adelante cambiás el usuario, los puntos de montaje, los horarios
o los topes de systemd, volvé a correr sudo ./install.sh para regenerar
las unidades. Esos valores se copian al archivo de systemd.
El resto (transfers, retención, exclusiones, max-duration) se lee en cada corrida.
EOF
