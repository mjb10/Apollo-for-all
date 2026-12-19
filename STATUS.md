# STATUS.md

Fecha de corte: **2026-12-18**

## Estado actual

Apollo-for-all agrega un **display virtual para Linux**. Así, cuando un cliente se conecta, el host crea (o habilita) una salida con la resolución y el refresh del cliente, sin depender de un monitor físico.

Todas las tareas (A a N) están integradas en master. Sus ramas y clones fueron borrados.

### Resultados

- **Build**: OK (master en el commit d0169c3, antes de esta tarea de documentación).
- **Tests**: 275 ejecutados, 242 pasan y 33 fallan. Los 33 fallos son tests upstream heredados de Sunshine que Apollo nunca actualizó; no los causa este trabajo:
  - `DisplayDeviceConfigTest` (28): Apollo guarda los refresh rates en milihertz, y los tests esperan hertz.
  - `ConfigConsistencyTest` (2): opciones de Apollo que faltan en `docs/configuration.md` y en `en.json`, y diferencias de orden causadas por `isolated_virtual_display_option`.
  - `MdnsInstanceNameTest` (3): los tests esperan "Sunshine" y Apollo devuelve "Apollo".
  - Los 32 tests del display virtual (EDID, KMS, archivo de estado) pasan. Los 9 tests de pairing también.
- **AppImage**: `bins/Apollo-x86_64.AppImage`, de 43.764.216 bytes, ejecutable. Smoke test: `--help` funciona, no faltan bibliotecas y incluye el helper `usr/libexec/apollo/apollo-vdisplay-helper`.
- **Disco**: la imagen de desarrollo pasó de 20.1 GB a 6.6 GB.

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

## Contenedor de desarrollo

- Imagen `apollo-dev:base`, de una sola capa, unos 6.6 GB. Se arranca con `--init`.
- Layout y comandos de build: ver `AGENTS.md`.

## Trabajo pendiente

1. Prueba real en la máquina del usuario:
   - Escritorio niri sobre Wayland (prioridad).
   - X11, también por probar.
   - GPU Intel UHD 630 y GPU NVIDIA Quadro RTX 3000.
   - Conectores libres de Intel: `card1-HDMI-A-1` y `card1-DP-1`.
   - Capturas de pantalla de cada paso, guardadas según la regla de capturas del proyecto.
2. Llevar los cambios del repo del contenedor al repo del host (a decidir con el usuario).
3. Opcional: actualizar los 33 tests upstream que fallan.
4. Opcional: corregir la URL de captura muerta en `metainfo.xml`, para que pase el paso de validación.

## Limitaciones conocidas

- El driver propietario de NVIDIA ignora el override de EDID. Ahí solo funciona el método headless (sway y Hyprland).
- KDE, GNOME y niri usan el método de conector.
- Aislar el display virtual (apagar los otros monitores) no está implementado en Linux todavía.
- Los modos por encima de 655.35 MHz de pixel clock reciben un refresh menor en el EDID.
