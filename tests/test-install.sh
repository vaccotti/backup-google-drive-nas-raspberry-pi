#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
# shellcheck source=helpers.sh
source "$root/tests/helpers.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

bash "$root/install.sh" --destdir "$tmp/stage" --yes

conf="$tmp/stage/etc/backup-drive-nas/backup.conf"
unit_drive="$tmp/stage/etc/systemd/system/backup-drive.service"
unit_nas="$tmp/stage/etc/systemd/system/backup-nas.service"
timer_drive="$tmp/stage/etc/systemd/system/backup-drive.timer"
timer_nas="$tmp/stage/etc/systemd/system/backup-nas.timer"

[[ -f "$conf" ]] || fail "no copió la configuración"
[[ -L "$tmp/stage/usr/local/bin/backup-drive.sh" ]] || fail "no enlazó backup-drive.sh"
[[ -L "$tmp/stage/usr/local/bin/backup-nas.sh" ]] || fail "no enlazó backup-nas.sh"
[[ -L "$tmp/stage/usr/local/bin/unpack-takeout.sh" ]] || fail "no enlazó unpack-takeout.sh"
[[ -f "$tmp/stage/usr/local/lib/backup-drive-nas/lib/common.sh" ]] || fail "no copió common.sh"

grep -q '^User=pi$' "$unit_drive" || fail "el usuario no quedó en la unidad de Drive"
grep -q '^User=pi$' "$unit_nas" || fail "el usuario no quedó en la unidad del espejo"
grep -q '^RequiresMountsFor=/mnt/nas1$' "$unit_drive" || fail "falta el montaje de NAS1"
grep -q '^RequiresMountsFor=/mnt/nas1 /mnt/nas2$' "$unit_nas" || fail "faltan los montajes del espejo"
grep -q '^Type=oneshot$' "$unit_drive" || fail "Drive no es oneshot"
grep -q '^Nice=10$' "$unit_drive" || fail "falta Nice=10"
grep -q '^IOSchedulingClass=idle$' "$unit_drive" || fail "falta IOSchedulingClass=idle"
grep -q 'network-online.target' "$unit_drive" || fail "Drive no espera a la red"
grep -q '^TimeoutStartSec=55min$' "$unit_drive" || fail "el tope de Drive no quedó en 55min"
grep -q '^TimeoutStartSec=24h$' "$unit_nas" || fail "el tope del espejo no quedó en 24h"
grep -q '^OnCalendar=\*-\*-\* 02:00:00$' "$timer_drive" || fail "el horario de Drive no quedó a las 02:00"
grep -q '^OnCalendar=\*-\*-\* 03:00:00$' "$timer_nas" || fail "el horario del espejo no quedó a las 03:00"
grep -q '^Persistent=false$' "$timer_drive" || fail "el timer de Drive debería no ser persistente"
grep -q '^Persistent=true$' "$timer_nas" || fail "el timer del espejo debería ser persistente"
if grep -E -q '^[[:space:]]*SuccessExitStatus=' "$unit_drive" "$unit_nas"; then
  fail "SuccessExitStatus no tiene que estar activo"
fi
if grep -q '__[A-Z0-9_]*__' "$unit_drive" "$unit_nas" "$timer_drive" "$timer_nas"; then
  fail "quedó un marcador sin reemplazar"
fi

printf '\n%s\n' '# marca-de-prueba' >>"$conf"
sed -i \
  -e 's|^BACKUP_USER="pi"|BACKUP_USER="backup"|' \
  -e 's|^NAS1_MOUNT="/mnt/nas1"|NAS1_MOUNT="/mnt/disco1"|' \
  -e 's|^SERVICE_TIMEOUT_DRIVE="55min"|SERVICE_TIMEOUT_DRIVE="50min"|' \
  "$conf"

bash "$root/install.sh" --destdir "$tmp/stage" --yes

grep -q 'marca-de-prueba' "$conf" || fail "la segunda corrida pisó la configuración"
grep -q '^User=backup$' "$unit_drive" || fail "no regeneró el usuario"
grep -q '^RequiresMountsFor=/mnt/disco1$' "$unit_drive" || fail "no regeneró el montaje"
grep -q '^TimeoutStartSec=50min$' "$unit_drive" || fail "no regeneró el tope"

# Sin --yes y sin terminal tiene que negarse, y no tocar una config nueva.
if bash "$root/install.sh" --destdir "$tmp/otra" </dev/null 2>"$tmp/err"; then
  fail "sin terminal tendría que fallar"
fi
grep -q 'terminal' "$tmp/err" || fail "el error de terminal no se entiende"
[[ ! -e "$tmp/otra/etc/backup-drive-nas/backup.conf" ]] || fail "instaló igual sin confirmación"

printf '%s\n' "ok: instalación"
