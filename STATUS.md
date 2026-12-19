# STATUS.md

Fecha de corte: **2026-12-18**

## Estado actual

Apollo-for-all agrega un **display virtual para Linux**. Así, cuando un cliente se conecta, el host crea (o habilita) una salida con la resolución y el refresh del cliente, sin depender de un monitor físico.

**Trabajo terminado.** El 2026-12-18 el usuario confirmó que el AppImage funciona correctamente en su escritorio niri (Wayland) del sistema principal.

Todas las tareas (A a O) están integradas en `master`, que ya está publicado en `origin`. Sus ramas y clones fueron borrados.

### Resultados

- **Build**: OK (master en el commit d0169c3, antes de esta tarea de documentación).
- **Tests**: 275 ejecutados, 242 pasan y 33 fallan. Los 33 fallos son tests upstream heredados de Sunshine que Apollo nunca actualizó; no los causa este trabajo:
  - `DisplayDeviceConfigTest` (28): Apollo guarda los refresh rates en milihertz, y los tests esperan hertz.
  - `ConfigConsistencyTest` (2): opciones de Apollo que faltan en `docs/configuration.md` y en `en.json`, y diferencias de orden causadas por `isolated_virtual_display_option`.
  - `MdnsInstanceNameTest` (3): los tests esperan "Sunshine" y Apollo devuelve "Apollo".
  - Los 32 tests del display virtual (EDID, KMS, archivo de estado) pasan. Los 9 tests de pairing también.
- **AppImage**: `bins/Apollo-x86_64.AppImage`, de 43.764.216 bytes, ejecutable y versionado en el repo. Smoke test: `--help` funciona, no faltan bibliotecas y incluye el helper `usr/libexec/apollo/apollo-vdisplay-helper`.
- **Prueba real**: funciona en niri (Wayland), en el sistema principal del usuario. X11 todavía no se probó.
- **Disco**: la imagen de desarrollo pasó de 20.1 GB a 6.6 GB. Al terminar el trabajo se borraron el contenedor `apollo-dev` y las imágenes `apollo-dev:base` y `ubuntu:22.04`.

## Tablero de tareas

| Tarea | Rama | Estado | Notas |
|---|---|---|---|
| A. Generador de EDID | `tarea/a-edid` | Integrada en master | EDID 1.4 con timings CVT-RB v2. Validado con edid-decode (conformidad PASS). |
| B. Conector KMS + helper root + instalación en AppRun | `tarea/b-kms` | Integrada en master | Conector KMS, helper root `apollo-vdisplay-helper` y su instalación desde AppRun. |
| C. Adaptadores de compositor | `tarea/c-compositor` | Integrada en master | Detección de escritorio y habilitación de salidas en sway, Hyprland, niri, KDE, GNOME y X11. |
| D. Captura por nombre de salida | `tarea/d-captura` | Integrada en master | Nombre de salida (por ejemplo `HDMI-A-1`) además del índice numérico. |
| E. Fachada | `tarea/e-fachada` | Integrada en master | Selección automática del backend en `virtual_display.{h,cpp}`. |
| F. Opción de configuración y UI web | `tarea/f-config` | Integrada en master | Opción `linux_virtual_display` y su pantalla en la interfaz web. |
| G. Integración en process/main/cmake | `tarea/g-integracion` | Integrada en master | Cableado en process, main y CMake. |
| H. Documentación | `tarea/h-docs` | Integrada en master | `AGENTS.md`, `STATUS.md` y `CHANGELOG.md`. |
| I. Archivo de estado endurecido | `tarea/i-estado` | Integrada en master | `$XDG_RUNTIME_DIR` solo si es privado; si no, `~/.config/sunshine/apollo-vdisplay.state`. O_NOFOLLOW, modo 0600, lectura por un fd de confianza. Nombres de card y conector validados en la limpieza. |
| J. Test de pairing adaptado | `tarea/j-tests` | Integrada en master | Test de pairing adaptado a `clientpairingsecret` de Apollo. |
| K. Expectativas de tests de EDID | `tarea/k-edid-tests` | Integrada en master | Dos expectativas erróneas corregidas. Verificado con edid-decode: 1080p60 DTD 133.320 MHz, blanking vertical 31, conformidad PASS. |
| L. Use-after-free en pairing | `tarea/l-nvhttp-uaf` | Integrada en master | Corregido en `nvhttp::clientpairingsecret`: la sesión se borraba de `map_id_sess` mientras seguía en uso. Bug upstream de Apollo, preexistente. |
| M. Test de pairing con estado nuevo | `tarea/m-pairing-state` | Integrada en master | El test de pairing corre con `FRESH_STATE`, así que no escribe archivo de estado. |
| N1. Script de build en el repo | `tarea/n1-script` | Integrada en master | `scripts/apollo-dev-build.sh`; en el contenedor, `/opt/apollo-tools/build.sh` es un symlink a ese archivo. Instala paquetes solo si faltan (`need_pkg`). |
| N2. Documentación final | `tarea/n2-docs` | Integrada en master | `AGENTS.md`, `STATUS.md` y `CHANGELOG.md` actualizados. |
| O1. Estado final | `tarea/o1-status` | Integrada en master | `STATUS.md` con el trabajo terminado y la prueba en niri. |
| O2. Receta del contenedor | `tarea/o2-agents` | Integrada en master | `AGENTS.md` explica cómo recrear el contenedor desde cero. |

## Contenedor de desarrollo

El contenedor `apollo-dev` y su imagen `apollo-dev:base` se borraron al terminar el trabajo (2026-12-18). Para volver a compilar, hay que recrearlo desde cero: ver `AGENTS.md`, sección "Recrear el contenedor desde cero".

## Trabajo pendiente

1. Probar en X11 (en niri sobre Wayland ya funciona).
2. Opcional: actualizar los 33 tests upstream que fallan.
3. Opcional: corregir la URL de captura muerta en `metainfo.xml`, para que pase el paso de validación.

## Limitaciones conocidas

- El driver propietario de NVIDIA ignora el override de EDID. Ahí solo funciona el método headless (sway y Hyprland).
- KDE, GNOME y niri usan el método de conector.
- Aislar el display virtual (apagar los otros monitores) no está implementado en Linux todavía.
- Los modos por encima de 655.35 MHz de pixel clock reciben un refresh menor en el EDID.
