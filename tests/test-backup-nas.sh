#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

root="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
# shellcheck source=helpers.sh
source "$root/tests/helpers.sh"
nas_script="$root/scripts/backup-nas.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

nas1="$tmp/nas1"
nas2="$tmp/nas2"
log="$tmp/log"
cfg="$tmp/backup.conf"
mkdir -p "$nas1/google-drive/sub" "$nas1/System Volume Information" "$nas2/System Volume Information" "$log"
printf '%s\n' "hola" >"$nas1/google-drive/sub/a.txt"
printf '%s\n' "basura-origen" >"$nas1/System Volume Information/junk.txt"
printf '%s\n' "solo-en-nas2" >"$nas2/solo-nas2.txt"
printf '%s\n' "basura-destino" >"$nas2/System Volume Information/keep.txt"
write_config "$cfg" "$nas1" "$nas2" "$log"

run_nas() {
  # shellcheck disable=SC2091
  BACKUP_CONFIG="$cfg" BACKUP_SKIP_MOUNT_CHECK=1 bash "$nas_script"
}

run_nas

[[ -f "$nas2/google-drive/sub/a.txt" ]] || fail "no copió a.txt"
[[ ! -e "$nas2/solo-nas2.txt" ]] || fail "no borró el archivo que ya no está en NAS1"
hoy="$(date +%F)"
[[ -f "$nas2/_BORRADOS/$hoy/solo-nas2.txt" ]] || fail "no guardó el borrado en la carpeta del día"
cmp -s "$nas1/google-drive/sub/a.txt" "$nas2/google-drive/sub/a.txt" || fail "el contenido copiado no coincide"
[[ -f "$nas2/System Volume Information/keep.txt" ]] || fail "el --delete tocó una carpeta excluida del destino"
[[ ! -e "$nas2/System Volume Information/junk.txt" ]] || fail "copió basura del origen"

mkdir -p "$nas2/_BORRADOS/2000-01-01" "$nas2/_BORRADOS/2099-01-01" "$nas2/_BORRADOS/no-es-fecha"
printf '%s\n' "viejo" >"$nas2/_BORRADOS/2000-01-01/v.txt"
printf '%s\n' "futuro" >"$nas2/_BORRADOS/2099-01-01/f.txt"
printf '%s\n' "raro" >"$nas2/_BORRADOS/no-es-fecha/r.txt"
fuera="$tmp/fuera"
mkdir -p "$fuera"
printf '%s\n' "secreto" >"$fuera/secreto.txt"
ln -s "$fuera" "$nas2/_BORRADOS/2000-01-02"

run_nas

[[ ! -e "$nas2/_BORRADOS/2000-01-01" ]] || fail "no purgó la carpeta vieja"
[[ -f "$nas2/_BORRADOS/2099-01-01/f.txt" ]] || fail "borró una carpeta dentro de la retención"
[[ -f "$nas2/_BORRADOS/no-es-fecha/r.txt" ]] || fail "borró una carpeta cuyo nombre no es una fecha"
[[ -f "$fuera/secreto.txt" ]] || fail "siguió un enlace y borró afuera del disco"
[[ -L "$nas2/_BORRADOS/2000-01-02" ]] || fail "borró el enlace en lugar de dejarlo"

# Disco con archivos, pero no es un punto de montaje: no hay que borrar el destino.
env -u BACKUP_SKIP_MOUNT_CHECK BACKUP_CONFIG="$cfg" bash "$nas_script" >"$tmp/mount.out" 2>&1 && fail "tendría que cancelar si no está montado"
grep -q 'no está montado' "$tmp/mount.out" || fail "el mensaje de disco no montado no apareció"
[[ -f "$nas2/google-drive/sub/a.txt" ]] || fail "canceló mal y borró el destino"

# Origen vacío: cancelar antes de --delete.
vacio1="$tmp/vacio1"
vacio2="$tmp/vacio2"
mkdir -p "$vacio1" "$vacio2"
printf '%s\n' "importante" >"$vacio2/importante.txt"
write_config "$cfg" "$vacio1" "$vacio2" "$log"
BACKUP_CONFIG="$cfg" BACKUP_SKIP_MOUNT_CHECK=1 bash "$nas_script" >"$tmp/vacio.out" 2>&1 && fail "un origen vacío tendría que cancelar"
grep -q 'Cancelo' "$tmp/vacio.out" || fail "no explicó por qué canceló el origen vacío"
[[ -f "$vacio2/importante.txt" ]] || fail "un origen vacío igual borró el destino"

# Solo basura de disco: tampoco alcanza para habilitar --delete.
mkdir -p "$vacio1/System Volume Information"
printf '%s\n' "x" >"$vacio1/System Volume Information/x.txt"
mkdir -p "$vacio1/\$RECYCLE.BIN"
printf '%s\n' "y" >"$vacio1/\$RECYCLE.BIN/y.txt"
BACKUP_CONFIG="$cfg" BACKUP_SKIP_MOUNT_CHECK=1 bash "$nas_script" >"$tmp/basura.out" 2>&1 && fail "un origen con solo basura tendría que cancelar"
[[ -f "$vacio2/importante.txt" ]] || fail "la basura del origen alcanzó para borrar el destino"

# Una carpeta vacía tampoco.
mkdir -p "$vacio1/google-drive"
BACKUP_CONFIG="$cfg" BACKUP_SKIP_MOUNT_CHECK=1 bash "$nas_script" >"$tmp/carpeta.out" 2>&1 && fail "una carpeta vacía tendría que cancelar"
[[ -f "$vacio2/importante.txt" ]] || fail "una carpeta vacía alcanzó para borrar el destino"

# Con un archivo real, el espejo sí corre.
printf '%s\n' "real" >"$vacio1/google-drive/real.txt"
BACKUP_CONFIG="$cfg" BACKUP_SKIP_MOUNT_CHECK=1 bash "$nas_script"
[[ -f "$vacio2/google-drive/real.txt" ]] || fail "no copió el archivo real"
[[ ! -e "$vacio2/importante.txt" ]] || fail "no reflejó el borrado cuando el origen sí tenía datos"
[[ -f "$vacio2/_BORRADOS/$hoy/importante.txt" ]] || fail "no guardó importante.txt en la retención"

# El código de salida de rsync tiene que llegar al final, no convertirse en 0.
fake="$tmp/fakebin"
mkdir -p "$fake"
cat >"$fake/rsync" <<'EOF'
#!/bin/sh
echo "rsync falso" >&2
exit 23
EOF
chmod 755 "$fake/rsync"
set +e
BACKUP_CONFIG="$cfg" BACKUP_SKIP_MOUNT_CHECK=1 PATH="$fake:$PATH" bash "$nas_script" >"$tmp/rc.out" 2>&1
rc=$?
set -e
[[ "$rc" -eq 23 ]] || fail "esperaba el código 23 de rsync, llegó $rc"

# Configuración escribible por otros: no se lee.
chmod 666 "$cfg"
set +e
BACKUP_CONFIG="$cfg" BACKUP_SKIP_MOUNT_CHECK=1 bash "$nas_script" >"$tmp/modo.out" 2>&1
rc=$?
set -e
[[ "$rc" -ne 0 ]] || fail "aceptó una configuración escribible por otros"
grep -q 'escribible' "$tmp/modo.out" || fail "no explicó el permiso de la configuración"

# Mismo disco de los dos lados.
chmod 600 "$cfg"
sed -i "s|^NAS2_MOUNT=.*|NAS2_MOUNT=\"${vacio1}\"|" "$cfg"
set +e
BACKUP_CONFIG="$cfg" BACKUP_SKIP_MOUNT_CHECK=1 bash "$nas_script" >"$tmp/mismo.out" 2>&1
rc=$?
set -e
[[ "$rc" -ne 0 ]] || fail "aceptó el mismo punto de montaje en los dos lados"
grep -q 'mismo punto' "$tmp/mismo.out" || fail "no explicó que los discos coinciden"

printf '%s\n' "ok: espejo"
