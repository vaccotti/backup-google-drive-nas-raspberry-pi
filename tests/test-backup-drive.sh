#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

root="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
# shellcheck source=helpers.sh
source "$root/tests/helpers.sh"
drive_script="$root/scripts/backup-drive.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

mockbin="$tmp/bin"
mkdir -p "$mockbin"
cat >"$mockbin/rclone" <<'EOF'
#!/usr/bin/env bash
code="${MOCK_RCLONE_EXIT:-0}"
line="${MOCK_RCLONE_LINE:-}"
args=("$@")
i=0
while [[ "$i" -lt "${#args[@]}" ]]; do
  if [[ "${args[$i]}" == "--log-file" ]]; then
    if [[ -n "$line" ]]; then
      printf '%s\n' "$line" >>"${args[$((i + 1))]}"
    fi
  fi
  i=$((i + 1))
done
if [[ -n "${MOCK_RCLONE_ARGV:-}" ]]; then
  printf '%s\n' "$*" >"$MOCK_RCLONE_ARGV"
fi
exit "$code"
EOF
chmod 755 "$mockbin/rclone"

run_drive() {
  local nas1="$1"
  local log="$2"
  local cfg="$3"
  shift 3
  mkdir -p "$nas1" "$log"
  write_config "$cfg" "$nas1" "$tmp/nas2-no-usado" "$log"
  # nas2 no se usa en la copia, pero la config lo exige y tiene que ser una ruta válida.
  mkdir -p "$tmp/nas2-no-usado"
  env \
    PATH="$mockbin:/usr/bin:/bin" \
    BACKUP_CONFIG="$cfg" \
    BACKUP_SKIP_MOUNT_CHECK=1 \
    MOCK_RCLONE_ARGV="$log/argv.txt" \
    "$@" \
    bash "$drive_script"
}

assert_copy_flags() {
  local argv="$1"
  [[ -f "$argv" ]] || fail "rclone no llegó a correr"
  grep -q '^copy ' "$argv" || fail "no usó rclone copy: $(cat "$argv")"
  if grep -q ' sync ' "$argv"; then
    fail "usó sync: $(cat "$argv")"
  fi
  grep -q -- '--max-duration 48m' "$argv" || fail "falta --max-duration"
  grep -q -- '--cutoff-mode hard' "$argv" || fail "falta --cutoff-mode hard"
  grep -q -- '--drive-export-formats docx,xlsx,pptx,svg' "$argv" || fail "faltan los formatos de exportación"
  grep -q -- '--transfers 4' "$argv" || fail "falta --transfers 4"
  grep -q -- '--checkers 8' "$argv" || fail "falta --checkers 8"
  grep -q -- '--tpslimit 8' "$argv" || fail "falta --tpslimit 8"
  grep -q -- '--local-encoding Slash,LtGt,DoubleQuote,Colon,Question,Asterisk,Pipe,BackSlash,Ctl,RightSpace,RightPeriod,InvalidUtf8,Dot' "$argv" || fail "falta el encoding local"
  grep -q -- 'drive:' "$argv" || fail "el origen no es el remoto drive"
  grep -q -- '/google-drive' "$argv" || fail "el destino no usa la subcarpeta google-drive"
}

# Código 0: copia completa.
set +e
run_drive "$tmp/d0/nas1" "$tmp/d0/log" "$tmp/d0.conf" MOCK_RCLONE_EXIT=0 >"$tmp/d0.out" 2>&1
rc=$?
set -e
[[ "$rc" -eq 0 ]] || fail "una copia completa salió $rc: $(cat "$tmp/d0.out")"
grep -q 'copia completa' "$tmp/d0.out" || fail "no dijo copia completa"
assert_copy_flags "$tmp/d0/log/argv.txt"

# Código 10: corte por tiempo en rclone actual. Tiene que fallar y decirlo.
set +e
run_drive "$tmp/d10/nas1" "$tmp/d10/log" "$tmp/d10.conf" MOCK_RCLONE_EXIT=10 >"$tmp/d10.out" 2>&1
rc=$?
set -e
[[ "$rc" -eq 10 ]] || fail "el corte por tiempo salió $rc, esperaba 10"
grep -q 'copia incompleta' "$tmp/d10.out" || fail "no registró copia incompleta para el código 10"

# Código 7 con la frase de esta corrida: rclone viejo, corte por tiempo.
set +e
run_drive "$tmp/d7/nas1" "$tmp/d7/log" "$tmp/d7.conf" \
  MOCK_RCLONE_EXIT=7 \
  MOCK_RCLONE_LINE="max transfer duration reached as set by --max-duration" \
  >"$tmp/d7.out" 2>&1
rc=$?
set -e
[[ "$rc" -eq 7 ]] || fail "el corte viejo salió $rc, esperaba 7"
grep -q 'copia incompleta' "$tmp/d7.out" || fail "no registró copia incompleta para el código 7 de duración"

# Código 7 de verdad. Una frase vieja en el log no tiene que disfrazarlo.
mkdir -p "$tmp/fatal/log" "$tmp/fatal/nas1" "$tmp/nas2-no-usado"
printf '%s\n' "max transfer duration reached as set by --max-duration" >"$tmp/fatal/log/drive.log"
set +e
run_drive "$tmp/fatal/nas1" "$tmp/fatal/log" "$tmp/fatal.conf" \
  MOCK_RCLONE_EXIT=7 \
  MOCK_RCLONE_LINE="Fatal error: account suspended" \
  >"$tmp/fatal.out" 2>&1
rc=$?
set -e
[[ "$rc" -eq 7 ]] || fail "el error fatal salió $rc"
if grep -q 'copia incompleta' "$tmp/fatal.out"; then
  fail "un error fatal quedó marcado como copia incompleta"
fi
grep -q 'terminó con error' "$tmp/fatal.out" || fail "no dijo que rclone terminó con error"

# Otro código cualquiera tampoco es una copia incompleta.
set +e
run_drive "$tmp/d2/nas1" "$tmp/d2/log" "$tmp/d2.conf" MOCK_RCLONE_EXIT=2 >"$tmp/d2.out" 2>&1
rc=$?
set -e
[[ "$rc" -eq 2 ]] || fail "esperaba código 2, llegó $rc"
if grep -q 'copia incompleta' "$tmp/d2.out"; then
  fail "un error común quedó marcado como copia incompleta"
fi

# Sin rclone en el PATH.
mkdir -p "$tmp/norc/nas1" "$tmp/norc/log"
write_config "$tmp/norc.conf" "$tmp/norc/nas1" "$tmp/nas2-no-usado" "$tmp/norc/log"
set +e
env PATH="/usr/bin:/bin" BACKUP_CONFIG="$tmp/norc.conf" BACKUP_SKIP_MOUNT_CHECK=1 \
  bash "$drive_script" >"$tmp/norc.out" 2>&1
rc=$?
set -e
[[ "$rc" -ne 0 ]] || fail "corrió sin rclone"
grep -q 'rclone' "$tmp/norc.out" || fail "no avisó que falta rclone"

# Disco no montado: no llama a rclone.
set +e
env PATH="$mockbin:/usr/bin:/bin" BACKUP_CONFIG="$tmp/norc.conf" MOCK_RCLONE_ARGV="$tmp/norc/log/argv.txt" \
  bash "$drive_script" >"$tmp/nomount.out" 2>&1
rc=$?
set -e
[[ "$rc" -ne 0 ]] || fail "corrió sin el disco montado"
grep -q 'no está montado' "$tmp/nomount.out" || fail "no avisó que el disco no está montado"
[[ ! -e "$tmp/norc/log/argv.txt" ]] || fail "llamó a rclone con el disco desmontado"

# Lock ocupado: no espera.
lockdir="$tmp/lock"
mkdir -p "$lockdir/nas1" "$lockdir/log"
write_config "$tmp/lock.conf" "$lockdir/nas1" "$tmp/nas2-no-usado" "$lockdir/log"
flock -n "$lockdir/log/backup.lock" -c "sleep 20" &
holder=$!
sleep 0.3
set +e
env PATH="$mockbin:/usr/bin:/bin" BACKUP_CONFIG="$tmp/lock.conf" BACKUP_SKIP_MOUNT_CHECK=1 \
  MOCK_RCLONE_EXIT=0 MOCK_RCLONE_ARGV="$lockdir/log/argv.txt" \
  bash "$drive_script" >"$tmp/lock.out" 2>&1
rc=$?
set -e
kill "$holder" 2>/dev/null || true
wait "$holder" 2>/dev/null || true
[[ "$rc" -ne 0 ]] || fail "arrancó la copia con el lock tomado"
grep -q 'en curso' "$tmp/lock.out" || fail "no avisó que otro backup está en curso"
[[ ! -e "$lockdir/log/argv.txt" ]] || fail "llamó a rclone con el lock tomado"

printf '%s\n' "ok: copia de Drive"
