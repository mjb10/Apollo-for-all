# Changelog

Formato basado en [Keep a Changelog](https://keepachangelog.com/es-ES/1.1.0/).

## [Sin publicar]

### Agregado

- `docs/auditoria-2026-12-21.md`: auditoría del código propio del fork, con 19 hallazgos ordenados por importancia.

### Cambiado

- `bins/` ya no se guarda en git. El AppImage de Linux y el `.dmg` de macOS se bajan de los releases de GitHub.

### Corregido

- Linux y macOS: un comando que lanza Apollo (el helper del monitor virtual, `swaymsg`, `xrandr` o `sudo pmset`) a veces se daba por fallido aunque hubiera funcionado, porque otra parte de Apollo recogía su resultado primero. En macOS, eso podía dejar dormir a la Mac con la tapa cerrada en pleno stream.
- Linux: si el monitor virtual no se puede desconectar al terminar el stream, Apollo lo vuelve a intentar en el próximo arranque. Antes quedaba conectado y nadie lo volvía a intentar.
- Linux: el helper del monitor virtual, que corre como root con `sudo`, ya no busca `bash` en el PATH de quien lo llama. Con un `sudo` sin `secure_path`, un programa del usuario podía conseguir root sin contraseña.

## [0.2.2] - 2026-12-21

### Cambiado

- macOS: cada versión tiene su propia firma (el requisito designado incluye la versión). Después de actualizar, Apollo borra los permisos de la versión anterior y macOS los pide de nuevo.
- macOS: con el cargador, la Mac no se duerme aunque la tapa esté cerrada, así un cliente se puede conectar en cualquier momento (opción `macos_stay_awake_on_charger`, activada por defecto). Con batería, cerrar la tapa la duerme como siempre.

### Corregido

- macOS: al conectarse con la tapa cerrada después de un rato sin clientes, el stream podía verse negro hasta abrir y cerrar la tapa. Apollo contaba como monitor una pantalla de reemplazo sin nombre que macOS muestra cuando no hay ninguna encendida.

### Notas

- La versión 0.2.1 no se publicó: fue una versión de prueba.

## [0.2.0] - 2026-12-20

### Agregado

- macOS: streaming en HDR (HEVC Main10, BT.2100 PQ) cuando el cliente lo pide y la pantalla transmitida admite HDR. Necesita macOS 15 o posterior. Con la tapa cerrada, la pantalla virtual también se crea con HDR si el cliente lo pide.

### Notas

- HDR: el escritorio y las apps SDR se ven más oscuros que en SDR. Es normal: el contenido SDR va a un nivel fijo de blanco, por debajo del máximo de la pantalla del cliente. El brillo se ajusta en la pantalla del cliente.
- HDR: para cambiar el HDR hay que cerrar la app en Moonlight y volver a abrirla (con la tapa abierta).

## [0.1.1] - 2026-12-20

### Corregido

- macOS: si la tapa se cerraba justo después de enchufar o desenchufar el cargador, la Mac empezaba a dormirse, la pantalla virtual no daba imagen y el stream se cortaba.

## [0.1.0] - 2026-12-20

### Agregado

- Display virtual para Linux: se crea una salida con la resolución y el refresh del cliente, con EDID generado a medida.
- Opción de configuración `linux_virtual_display` (activada por defecto), editable en Configuración > Audio/Video.
- Helper `apollo-vdisplay-helper` y la opción `--install` del AppImage, que instala el helper en `/usr/local/libexec/apollo/` y la regla de sudoers `/etc/sudoers.d/apollo-vdisplay` (en NixOS imprime el fragmento de `security.sudo.extraRules`).
- Captura por nombre de salida (por ejemplo `HDMI-A-1`) en wlgrab, kmsgrab, x11grab y `video.cpp`.
- Script `scripts/apollo-dev-build.sh` (build, tests y empaquetado del AppImage dentro del contenedor).
- Build del AppImage dentro de un contenedor Docker (`apollo-dev`, imagen `apollo-dev:base`, que se arranca con `--init`; la base original era `ubuntu:22.04`).
- Build de macOS (Apple Silicon) y `.dmg`: `scripts/macos_build.sh` (modos `cert`, `env`, `submodules`, `cmake`, `build`, `package` y `all`). Las dependencias van en un entorno conda-forge dentro de `.cache/` (miniupnpc se compila desde fuente), y no se instala nada fuera del repo.
- `Apollo-macos-arm64.dmg`, en los releases de GitHub: `Apollo.app` firmado con un certificado local y sus dylibs dentro del bundle. Se instala en `/Applications`.
- macOS: `scripts/macos_build.sh cert` crea un certificado de firma local, para que los permisos de macOS se conserven entre versiones.
- macOS: captura del audio del sistema sin driver, con Core Audio process taps (macOS 14.2 o posterior). Se usa cuando `audio_sink` está vacío. Portada de LizardByte/Sunshine#4209 y #6213.
- `scripts/macos_build.sh test [filtro]`: compila y corre los tests en macOS.
- macOS: pantalla virtual con la resolución y la frecuencia del cliente, sin driver (opción `macos_virtual_display`, activada por defecto). Solo se crea cuando no hay una pantalla real para transmitir (tapa cerrada y ningún otro monitor). Con la tapa abierta se transmite el escritorio real, y Apollo cambia solo si la tapa se abre o cierra durante el stream.
- macOS: al arrancar, Apollo comprueba que la pantalla virtual siga funcionando y avisa en la interfaz web si una actualización de macOS la rompió.
- macOS: al abrir, Apollo pide cada permiso y se reinicia solo al dar el de grabación de pantalla. Si cambió la firma, borra una vez los permisos de la firma anterior.
- macOS: permiso de administrador, pedido una sola vez, para que la Mac no se duerma con la tapa cerrada al desenchufar el cargador durante un stream.

### Cambiado

- La captura falla si el nombre de salida no existe, en vez de caer a otra salida. Así el sondeo de encoders elige uno que pueda capturar esa GPU.
- `.ramas/` queda ignorada por `.gitignore`.
- `MACOS_LINK_DIRECTORIES` (en `cmake/compile_definitions/macos.cmake`) se puede reemplazar desde la línea de comandos, para no tomar bibliotecas de Homebrew ni de MacPorts.
- `.cache/` queda ignorada por `.gitignore`.
- macOS: la cola entre la captura de audio y el encoder pasa de 30 a 50 paquetes, para que un atraso de la captura no descarte audio. En Linux y Windows no cambia.
- macOS: la página de inicio ya no busca ni ofrece versiones nuevas del Apollo original, que no tienen build de macOS.
- macOS: la captura de pantalla usa ScreenCaptureKit en lugar de AVFoundation. Adaptada de LizardByte/Sunshine#5511, #6160 y #6214.

### Corregido

- Use-after-free en el pairing (`nvhttp::clientpairingsecret`): la sesión se borraba de `map_id_sess` mientras seguía en uso.
- Archivo de estado del display virtual endurecido: ubicación privada, sin symlinks y entradas validadas.
- libva se compila con el backend X11, así el AppImage enlaza.
- El `.DirIcon` del AppImage ahora es un PNG de 256x256.
- Tests de pairing y de EDID corregidos.
- macOS: `misc.mm` usa `boost::process::v1` (Boost 1.89), y `input.cpp` ya no usa un array de largo variable.
- macOS: las advertencias de variables y capturas sin usar que solo da clang en el código compartido ya no cortan el build (se ajusta en `cmake/compile_definitions/macos.cmake`).
- macOS: la lista de pantallas ya no tira abajo el proceso si aparece una pantalla que todavía no tiene nombre.
- macOS: al cerrar la tapa durante un stream, la pantalla virtual se creaba pero no se podía capturar, y la conexión se cortaba. La captura ya no depende de OpenGL. Confirmado con la tapa real el 2026-12-20.
- macOS: el cursor podía desaparecer del stream aunque se viera en la Mac.
- macOS: si macOS no entregaba imágenes, la captura esperaba para siempre y Apollo quedaba trabado. Ahora reintenta y, si no hay caso, da un error.
- macOS: Apollo ya no pide el permiso para leer el Escritorio, porque no busca archivos en la carpeta de compilación.
- macOS: la segunda pantalla virtual de una misma ejecución podía no aparecer si el ícono de la barra de menú estaba desactivado. Apollo ahora atiende siempre los eventos de macOS.
- macOS: el mouse seguía apuntando a la pantalla del arranque aunque ya no estuviera conectada. Ahora sigue a la que se transmite.
- macOS: la Mac se dormía al desenchufar el cargador con la tapa cerrada durante un stream.
- macOS: un mensaje de control que no se podía verificar cortaba el stream. Ahora se descarta y el stream solo se corta si fallan 20 seguidos.
