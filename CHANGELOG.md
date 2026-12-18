# Changelog

Formato basado en [Keep a Changelog](https://keepachangelog.com/es-ES/1.1.0/).

## [Sin publicar]

### Agregado

- Display virtual para Linux: se crea una salida con la resolución y el refresh del cliente, con EDID generado a medida.
- Opción de configuración `linux_virtual_display` (activada por defecto), editable en Configuración > Audio/Video.
- Helper `apollo-vdisplay-helper` y la opción `--install` del AppImage, que instala el helper en `/usr/local/libexec/apollo/` y la regla de sudoers `/etc/sudoers.d/apollo-vdisplay` (en NixOS imprime el fragmento de `security.sudo.extraRules`).
- Captura por nombre de salida (por ejemplo `HDMI-A-1`) en wlgrab, kmsgrab, x11grab y `video.cpp`.
- Build del AppImage dentro de un contenedor Docker (`apollo-dev`, base `ubuntu:22.04`).

### Cambiado

- La captura falla si el nombre de salida no existe, en vez de caer a otra salida. Así el sondeo de encoders elige uno que pueda capturar esa GPU.
- `.ramas/` queda ignorada por `.gitignore`.
