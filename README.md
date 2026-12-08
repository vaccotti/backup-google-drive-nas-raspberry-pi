# Backup de Google Drive en un NAS con Raspberry Pi

Copia nocturna, de solo lectura, de Google Drive a un disco USB (NAS1), y espejo de ese disco a un segundo disco (NAS2). Pensado para una Raspberry Pi en casa, con rutas, horarios y retención en un solo archivo de configuración.

No es un servicio de nube. Los archivos quedan en tus discos, en un formato que podés leer sin rclone si hace falta.

```mermaid
flowchart LR
  drive["Google Drive"] -->|"rclone copy, 02:00"| nas1["NAS1 /mnt/nas1"]
  nas1 -->|"rsync, 03:00"| nas2["NAS2 /mnt/nas2"]
  nas2 --> ret["/_BORRADOS, 30 días"]
  photos["Google Photos"] -->|"Takeout, cada 2 meses"| nas1
```

A las 02:00, `rclone copy` trae lo que haya de nuevo en Drive y lo deja en `/mnt/nas1/google-drive`. No usa `sync`: si algo desaparece de Drive, el archivo sigue en el disco. A las 03:00, `rsync` deja NAS2 igual que NAS1. Lo que se borra o se reemplaza en NAS1 no se tira: se mueve a `/mnt/nas2/_BORRADOS/AAAA-MM-DD` y se conserva 30 días.

Google Photos no entra por rclone. Más abajo está por qué, y cómo bajarlo con Google Takeout a `/mnt/nas1/google-photos`. Esa carpeta también viaja a NAS2 en el espejo de las 03:00, porque el espejo cubre el disco entero.

## Qué necesitás

- Una Raspberry Pi 4, o algo parecido que corra Raspberry Pi OS o Debian. Un Pi 5 también sirve. Conviene un hub USB con alimentación propia si los dos discos consumen más de lo que da el puerto.
- Dos discos USB. Uno es el archivo vivo (NAS1). El otro es la copia (NAS2).
- Red a la noche, para hablar con Google.
- `rclone` 1.64 o más nuevo, `rsync` y `unzip`.

## Dos decisiones que cambian el resultado

### `copy`, no `sync`

`rclone sync` hace que el destino quede igual al origen, y borra en el destino lo que ya no está en el origen. Acá el origen es Drive. Un borrado en la nube, un archivo movido de carpeta, o un error de la API, se llevaría puesto el backup.

`rclone copy` solo agrega y actualiza. El disco acumula. Para sacar algo de los dos discos, lo borrás en NAS1. El espejo de las 03:00 lo saca de NAS2 y lo guarda 30 días en `_BORRADOS`.

### El corte de 48 minutos no es un éxito

La copia de Drive usa `--max-duration 48m` y `--cutoff-mode hard`. A los 48 minutos rclone corta, aunque falten archivos. Así termina antes del espejo de las 03:00 y no se queda toda la noche usando la red y el disco.

Ese corte devuelve un código distinto de cero. Hay que ver cuál:

| rclone | qué pasa al llegar a `--max-duration` | qué es el código 7 |
| --- | --- | --- |
| anterior a 1.64 | código 7 | el mismo corte, informado como error fatal |
| 1.64 o más nuevo | código 10 | un error fatal de verdad, por ejemplo una cuenta suspendida |

En algunos armados se pone `SuccessExitStatus=7` en la unidad de systemd para que el timer se vea verde. Eso esconde una copia incompleta. Y en un rclone actual es peor: el 7 ya no es el corte por tiempo, es un fallo grave. Marcarlo como éxito tapa las dos cosas.

Esta guía no usa `SuccessExitStatus`. El script distingue los casos y el servicio queda en fallo cuando la copia no terminó:

- **0**, copia completa. Entró en la ventana de 48 minutos.
- **10**, copia incompleta. rclone cortó por tiempo. El log dice `copia incompleta`. La noche siguiente sigue desde lo que ya está en el disco.
- **7** con la frase `max transfer duration reached` en el log de esa corrida: lo mismo, pero con un rclone viejo. También queda como fallo, y el log dice `copia incompleta`. Una frase de una noche anterior no cuenta.
- **7** sin esa frase, u otro código: error de verdad. Hay que leer el log. No se disfraza de corte por tiempo.

La primera copia de un Drive grande no entra en 48 minutos. Van a hacer falta varias noches. Cada corrida compara y baja lo que falta, no empieza de cero. Mientras tanto, `systemctl status backup-drive.service` va a decir fallo, y el log va a decir `copia incompleta`. Eso es esperable. No es lo mismo que un disco desmontado o un token vencido: la frase del log es la diferencia.

Un fallo no desactiva el timer. A la noche siguiente corre de nuevo.

El timer de Drive no es persistente. Si la Raspberry estuvo apagada a las 02:00, esa corrida se salta y sigue la próxima noche. Si fuera persistente, al encender arrancaría junto con el espejo. El timer del espejo sí es persistente: si la máquina estuvo apagada a las 03:00, al encender copia el disco como esté.

Hay un lock para que no se pisen. La copia de Drive no espera: si el espejo sigue en curso, sale enseguida y lo reintenta a la noche siguiente. El espejo sí espera (por defecto 70 minutos) a que Drive suelte el lock.

## Instalación

Los comandos de abajo usan el usuario `pi` y los puntos de montaje `/mnt/nas1` y `/mnt/nas2`. Si en tu máquina es otro usuario, cambialo en la configuración. `pi` es solo el valor genérico.

### 1. Paquetes

```bash
sudo apt update
sudo apt install rclone rsync unzip
rclone version
```

Si la versión es anterior a 1.64, o si más adelante Google rechaza el login, instalá un rclone actual. El paquete de la distribución suele ir atrás. Los pasos están en [la documentación de instalación de rclone](https://rclone.org/install/).

La hora de los timers es la hora local de la Raspberry:

```bash
timedatectl
```

### 2. Discos

Miralos y anotá el UUID. No uses el nombre `/dev/sda`: cambia si enchufás otro disco.

```bash
lsblk -o NAME,UUID,FSTYPE,SIZE,MOUNTPOINT
```

```bash
sudo mkdir -p /mnt/nas1 /mnt/nas2
```

Editá `/etc/fstab`. Para exFAT o NTFS, el disco no guarda el dueño de Unix, así que el montaje tiene que decir qué usuario escribe. `id -u` e `id -g` te dan los números. `nofail` es importante: si el disco no está, la Raspberry igual arranca. Sin `nofail`, un disco desenchufado puede dejarte en modo de emergencia.

```fstab
UUID=<uuid-del-disco-1>  /mnt/nas1  exfat  defaults,nofail,uid=1000,gid=1000,umask=022,noatime  0  0
UUID=<uuid-del-disco-2>  /mnt/nas2  exfat  defaults,nofail,uid=1000,gid=1000,umask=022,noatime  0  0
```

Si el disco es ext4, no hace falta `uid` ni `gid`. Montá y después `sudo chown pi:pi /mnt/nas1 /mnt/nas2`.

```bash
sudo mount -a
mountpoint /mnt/nas1
mountpoint /mnt/nas2
```

`mountpoint` tiene que decir que es un punto de montaje. Si el disco no está, `/mnt/nas1` existe igual, pero es una carpeta vacía del sistema. Los scripts se niegan a correr en ese caso, para no espejar una carpeta vacía encima del otro disco.

Si `mount` dice que no conoce el sistema de archivos, en Raspberry Pi OS alcanza con `sudo apt install exfatprogs` para exFAT, o `ntfs-3g` para NTFS.

### 3. Remoto de Google Drive

Corré la configuración como el usuario que va a ejecutar el backup, no como root. Si no, el token queda en el home de root y el servicio no lo ve.

```bash
sudo -u pi -H rclone config
```

Cuando pregunta:

- Tipo: Drive.
- Nombre del remoto: `drive`, salvo que cambies `RCLONE_REMOTE` en la config.
- `client_id` y `client_secret`: creá los tuyos. El client_id compartido de rclone está muy limitado y Google lo frena. En [Making your own client_id](https://rclone.org/drive/#making-your-own-client-id) está el detalle. En corto: un proyecto en Google Cloud, la API de Google Drive activada, la pantalla de consentimiento, y una credencial OAuth de tipo aplicación de escritorio. Si el consentimiento queda en modo de prueba, agregá tu usuario de Google como usuario de prueba.
- Scope: solo lectura (`drive.readonly`). Este backup no tiene que poder borrar ni modificar Drive.
- El login se completa en el navegador. El token queda en `~pi/.config/rclone/rclone.conf`.

```bash
sudo -u pi -H chmod 600 /home/pi/.config/rclone/rclone.conf
sudo -u pi -H rclone lsd drive:
```

`config/rclone.conf.example` muestra la forma del archivo con marcadores. No lo copies encima del archivo real y no lo commitees con tokens. El `.gitignore` excluye `rclone.conf`.

### 4. Configuración e instalación

Cloná este repositorio en la Raspberry y revisá el ejemplo.

```bash
sudo install -d -m 0755 /etc/backup-drive-nas
sudo install -m 0640 config/backup.conf.example /etc/backup-drive-nas/backup.conf
sudoedit /etc/backup-drive-nas/backup.conf
```

También podés dejar que `install.sh` copie el ejemplo la primera vez, y editarlo después. El archivo es bash: solo variables, nada de comandos. Lo leen los scripts en cada corrida, con una excepción. El usuario, los puntos de montaje, los horarios y los topes de systemd se copian a la unidad cuando corrés `install.sh`. Si cambiás alguno de esos, volvé a correr el instalador.

| Se lee en cada corrida | Queda en la unidad al instalar |
| --- | --- |
| transfers, checkers, tpslimit | `User=` |
| `RCLONE_MAX_DURATION`, formatos, encoding | `RequiresMountsFor=` |
| retención, exclusiones, `DRIVE_SUBDIR` | horarios de los timers |
| carpeta del remoto | `TimeoutStartSec` |

`RCLONE_MAX_DURATION` se lee cada noche, pero el tope de systemd no. Si alargás los 48 minutos, subí también `SERVICE_TIMEOUT_DRIVE` (tiene que ser un poco mayor) y reinstalá. Dejá margen antes de las 03:00, o el espejo va a esperar.

```bash
sudo ./install.sh
```

Pregunta antes de seguir. Si la configuración ya existe, no la pisa salvo que le digas que sí. Con `sudo ./install.sh --yes` no pregunta y tampoco pisa la config. `--enable` activa los timers. `--destdir /tmp/revision` instala en esa carpeta, sin ser root y sin tocar systemd, para mirar el resultado.

El instalador copia:

- scripts a `/usr/local/lib/backup-drive-nas/` y enlaces en `/usr/local/bin/`
- unidades a `/etc/systemd/system/`
- el log a `/var/log/backup-drive-nas/`, con dueño el usuario del backup

No actives los timers hasta que `rclone lsd drive:` funcione y los dos discos estén montados. El instalador lo pregunta.

### 5. Probar antes de dejarlo solo

```bash
sudo systemctl start backup-drive.service
systemctl status backup-drive.service
journalctl -u backup-drive.service -n 80 --no-pager
sudo tail -n 80 /var/log/backup-drive-nas/drive.log
```

En un Drive chico vas a ver `copia completa` y código 0. En uno grande, `copia incompleta` y código 10. Mirá que en el disco aparezcan archivos bajo `/mnt/nas1/google-drive`.

Después el espejo:

```bash
sudo systemctl start backup-nas.service
sudo tail -n 40 /var/log/backup-drive-nas/nas.log
```

Tiene que haber copiado a `/mnt/nas2` y no haber borrado nada que no estuviera de más. Si NAS2 todavía no tiene una copia anterior, casi no va a haber nada en `_BORRADOS`.

Cuando eso se vea bien:

```bash
sudo systemctl enable --now backup-drive.timer backup-nas.timer
systemctl list-timers 'backup-*'
```

## Cómo saber si anoche corrió

```bash
systemctl list-timers 'backup-*'
systemctl status backup-drive.service backup-nas.service
journalctl -u backup-drive.service -u backup-nas.service --since yesterday --no-pager
tail -n 50 /var/log/backup-drive-nas/drive.log
tail -n 50 /var/log/backup-drive-nas/nas.log
```

El log de rclone está en inglés. Las líneas de estos scripts están en español. `copia incompleta` significa que el reloj de 48 minutos se acabó. `rclone terminó con error` significa otra cosa: token, red, cuota, disco lleno.

Si el disco no estaba montado, el servicio falla enseguida y el log dice que canceló. No corre `rsync --delete` contra una carpeta vacía.

## Restaurar

Un archivo que desaparece de Drive sigue en NAS1 y en NAS2. La copia de la noche no lo borra.

Un archivo que borrás en NAS1 desaparece de NAS2 en el próximo espejo, y queda en el disco 2:

```text
/mnt/nas2/_BORRADOS/2026-12-01/google-drive/ruta/archivo
```

Para devolverlo a NAS1:

```bash
sudo cp -a \
  "/mnt/nas2/_BORRADOS/2026-12-01/google-drive/ruta/archivo" \
  "/mnt/nas1/google-drive/ruta/archivo"
```

La fecha del ejemplo es el día en que el espejo lo movió, no necesariamente el día en que lo borraste de Drive.

Para copiar el espejo a un disco nuevo, sin borrar nada en el destino:

```bash
rsync -rt --modify-window=2 --exclude '/_BORRADOS' /mnt/nas2/ /ruta/nueva/
```

Para volver a subir algo a Google Drive, hacelo desde el sitio o el cliente de Drive. No corras `rclone sync` contra Drive: puede borrar en la nube lo que no esté en el disco.

Los documentos de Google que están en el NAS son exportaciones (docx, xlsx, pptx, svg). Subirlos de nuevo crea un archivo de Office, no el documento original con comentarios e historial.

Las carpetas de `_BORRADOS` anteriores a hoy menos `RETENTION_DAYS` se borran solas. No guardan un enlace: si el nombre es una fecha, se borra la carpeta. Un enlace con nombre de fecha no se sigue, para no borrar otra cosa.

## Google Photos

Respaldar Drive no respalda Google Photos. Son productos distintos.

rclone no sirve para un backup real de Photos:

1. La API no entrega los archivos en calidad original. Baja una versión recomprimida.
2. Al bajar, la API saca la ubicación. El GPS del EXIF no viene.
3. Desde el 31 de marzo de 2025, Google sacó los permisos para listar toda la biblioteca. Una aplicación solo puede ver las fotos que ella misma subió. rclone no puede leer la biblioteca que ya tenés. Otro `client_id` no cambia eso.

El camino que trae los originales es Google Takeout. Esta parte es manual, cada dos meses. No hay timer.

1. Entrá a [Google Takeout](https://takeout.google.com/).
2. Desmarcá todo y dejá solo Google Photos.
3. Elegí `.zip`. 2 GB o 50 GB por archivo está bien. No es un zip partido: cada archivo se abre solo.
4. Si te ofrece programar la exportación, pedila cada 2 meses. Esa programación dura un año. Después hay que renovarla.
5. Cuando llegue el aviso, descargá los zip antes de que venza el enlace. Suele ser una semana.
6. Copialos a la Raspberry.
7. Descomprimilos en el disco 1:

```bash
sudo -u pi /usr/local/bin/unpack-takeout.sh /ruta/de/los-zip /mnt/nas1/google-photos
```

El script no borra nada del destino y no pisa un archivo que ya existe. Si un zip trae una ruta absoluta, una barra invertida, o un `..` que se sale de la carpeta, no lo abre. `unzip -n` es el que evita la sobreescritura. La primera vez puede tardar: antes de descomprimir revisa el zip entero.

A la noche, el espejo copia `/mnt/nas1/google-photos` a NAS2 junto con el resto del disco.

Takeout trae los archivos en la calidad con la que se subieron, y al lado un JSON con fecha, descripción y ubicación. No borres esos JSON: son parte de la copia. Esta guía no reescribe el EXIF. Si más adelante querés meter la fecha y el GPS dentro de la foto, se puede hacer con otra herramienta. No hace falta para conservar los datos.

## Preguntas frecuentes

**¿Por qué falló el servicio si el log dice `copia incompleta`?**
Porque la copia no terminó. Es el diseño. Cuando una noche entre en los 48 minutos, el código pasa a 0.

**¿Puedo alargar los 48 minutos?**
Sí. Editá `RCLONE_MAX_DURATION` y `SERVICE_TIMEOUT_DRIVE`, y corré `sudo ./install.sh` de nuevo para que el tope de systemd acompañe. Si la copia pasa de las 03:00, el espejo espera. Si el espejo sigue a las 02:00 del día siguiente, esa copia de Drive se salta.

**¿Qué se exporta de los documentos de Google?**
`--drive-export-formats docx,xlsx,pptx,svg` convierte Docs, Sheets, Slides y Drawings en el momento de la copia. Se pierden comentarios, sugerencias, historial y scripts. Google además limita el tamaño de la exportación: una planilla muy grande puede fallar, y el resto de la copia sigue. Forms, Sites y My Maps no entran en esos formatos.

**¿Copia las unidades compartidas y lo que me compartieron?**
No. Un remoto normal copia "Mi unidad". "Compartidos conmigo" y las unidades compartidas quedan afuera. Para una unidad compartida, creá otro remoto en `rclone config` (te deja elegirla) y, si la querés en el mismo disco, habría que duplicar el servicio. Esta guía instala un solo remoto.

**¿Por qué algunos nombres se ven raros en el disco?**
exFAT y NTFS no aceptan `\ / : * ? " < > |` ni algunos finales de nombre. `--local-encoding` los reescribe para que la copia no se caiga. rclone sabe leer esa codificación. No renombres esos archivos a mano.

**¿Qué basura no se espeja?**
`System Volume Information`, `$RECYCLE.BIN`, `.Trashes`, `.Spotlight-V100` y otras carpetas típicas de discos que también se enchufan en Windows o macOS. La lista está en `RSYNC_EXCLUDES`. El script siempre excluye además `_BORRADOS`, para que el `--delete` no se coma la retención.

Antes de borrar, el espejo exige las dos cosas: que los dos discos estén montados, y que NAS1 tenga al menos un archivo que no sea de esa basura. Un disco nuevo, con solo `System Volume Information`, no alcanza. Si no, el `--delete` vaciaría NAS2. Lo que sí se borra en un espejo normal queda 30 días en `_BORRADOS`. Conviene mirar el log de la primera corrida.

**¿Qué pasa si se corta la luz?**
El timer de Drive no recupera la corrida perdida. El del espejo sí, al encender. `rclone copy` retoma por archivos ya completos. Un archivo que quedó a medias se vuelve a bajar.

**¿Los atajos de Drive y las carpetas vacías?**
Un atajo puede fallar o no traer el archivo de destino. Una carpeta vacía de Drive puede no aparecer: no usamos flags extra para crearlas. Si te importa una carpeta vacía, dejá un archivo adentro.

**¿Dónde miro si el disco se llenó?**
`df -h /mnt/nas1 /mnt/nas2`. El servicio va a fallar con un error de rclone o de rsync, no con `copia incompleta`.

## Estructura

```text
config/backup.conf.example     valores que leen los scripts
config/rclone.conf.example     forma del remoto, sin tokens
scripts/backup-drive.sh        rclone copy, 02:00
scripts/backup-nas.sh          rsync con retención, 03:00
scripts/unpack-takeout.sh      descomprime los zip de Takeout
scripts/lib/common.sh          config, montajes, lock
systemd/*.in                   unidades, las rellena install.sh
install.sh                     copia todo y no pisa la config sola
tests/                         pruebas de los resguardos
```

Las pruebas usan carpetas temporales. Definen `BACKUP_SKIP_MOUNT_CHECK=1` para no exigir un disco montado. No pongas esa variable en la Raspberry: saltea el control que evita borrar el disco equivocado.

```bash
shellcheck -x -P SCRIPTDIR install.sh scripts/*.sh scripts/lib/*.sh tests/*.sh
bash tests/test-privacy.sh
bash tests/test-install.sh
bash tests/test-backup-nas.sh
bash tests/test-backup-drive.sh
bash tests/test-unpack-takeout.sh
```

## Licencia

MIT. El texto está en [LICENSE](LICENSE). Podés usar, copiar y modificar esto con libertad. No hay garantía: probá una restauración antes de necesitarla.
