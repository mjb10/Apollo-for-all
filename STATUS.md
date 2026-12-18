# STATUS.md

Fecha de corte: **2026-12-18**

## Estado actual

Apollo-for-all está agregando un **display virtual para Linux**. Así, cuando un cliente se conecta, el host crea (o habilita) una salida con la resolución y el refresh del cliente, sin depender de un monitor físico.

Ya están integrados en master el generador de EDID, los adaptadores de compositor y la captura por nombre de salida. Las demás piezas están en curso y se integran por tareas, cada una en su rama.

## Tablero de tareas

| Tarea | Rama | Estado | Notas |
|---|---|---|---|
| A. Generador de EDID | `tarea/a-edid` | Mergeada | EDID 1.4 con timings CVT-RB v2. Validado con edid-decode (conformidad PASS). |
| B. Conector KMS + helper root + instalación en AppRun | `tarea/b-kms` | En curso | Conector KMS, helper root `apollo-vdisplay-helper` y su instalación desde AppRun. |
| C. Adaptadores de compositor | `tarea/c-compositor` | Mergeada | Detección de escritorio y habilitación de salidas en sway, Hyprland, niri, KDE, GNOME y X11. |
| D. Captura por nombre de salida | `tarea/d-captura` | Mergeada | Nombre de salida (por ejemplo `HDMI-A-1`) además del índice numérico. |
| E. Fachada | `tarea/e-fachada` | En curso | Selección automática del backend en `virtual_display.{h,cpp}`. |
| F. Opción de configuración y UI web | `tarea/f-config` | En curso | Opción `linux_virtual_display` y su pantalla en la interfaz web. |
| G. Integración en process/main/cmake | `tarea/g-integracion` | En curso | Cableado en process, main y CMake. |
| H. Documentación | `tarea/h-docs` | En curso | `AGENTS.md`, `STATUS.md` y `CHANGELOG.md`. |

## Trabajo pendiente

1. Build completo dentro del contenedor `apollo-dev`.
2. Pruebas unitarias (GoogleTest, en `tests/unit`).
3. AppImage con la funcionalidad incluida (`bins/Apollo-x86_64.AppImage`).
4. Prueba real en la máquina del usuario:
   - Escritorio niri sobre Wayland.
   - GPU Intel UHD 630 y GPU NVIDIA Quadro RTX 3000.
   - Conectores libres de Intel: `card1-HDMI-A-1` y `card1-DP-1`.
   - Capturas de pantalla de cada paso, guardadas según la regla de capturas del proyecto.

## Limitaciones conocidas

- El driver propietario de NVIDIA ignora el override de EDID. Ahí solo funciona el método headless (sway y Hyprland).
- KDE, GNOME y niri usan el método de conector.
- Aislar el display virtual (apagar los otros monitores) no está implementado en Linux todavía.
- Los modos por encima de 655.35 MHz de pixel clock reciben un refresh menor en el EDID.
