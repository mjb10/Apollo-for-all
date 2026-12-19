# Changelog

Formato basado en [Keep a Changelog](https://keepachangelog.com/es-ES/1.1.0/).

## [Sin publicar]

### Agregado

- Display virtual para Linux: se crea una salida con la resolución y el refresh del cliente, con EDID generado a medida.
- Opción de configuración `linux_virtual_display` (activada por defecto), editable en Configuración > Audio/Video.
- Helper `apollo-vdisplay-helper` y la opción `--install` del AppImage, que instala el helper en `/usr/local/libexec/apollo/` y la regla de sudoers `/etc/sudoers.d/apollo-vdisplay` (en NixOS imprime el fragmento de `security.sudo.extraRules`).
- Captura por nombre de salida (por ejemplo `HDMI-A-1`) en wlgrab, kmsgrab, x11grab y `video.cpp`.
- Script `scripts/apollo-dev-build.sh` (build, tests y empaquetado del AppImage dentro del contenedor).
- Build del AppImage dentro de un contenedor Docker (`apollo-dev`, imagen `apollo-dev:base`, que se arranca con `--init`; la base original era `ubuntu:22.04`).

### Cambiado

- La captura falla si el nombre de salida no existe, en vez de caer a otra salida. Así el sondeo de encoders elige uno que pueda capturar esa GPU.
- `.ramas/` queda ignorada por `.gitignore`.

### Corregido

- Use-after-free en el pairing (`nvhttp::clientpairingsecret`): la sesión se borraba de `map_id_sess` mientras seguía en uso.
- Archivo de estado del display virtual endurecido: ubicación privada, sin symlinks y entradas validadas.
- libva se compila con el backend X11, así el AppImage enlaza.
- El `.DirIcon` del AppImage ahora es un PNG de 256x256.
- Tests de pairing y de EDID corregidos.
