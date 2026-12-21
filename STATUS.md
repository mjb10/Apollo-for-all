# STATUS.md

Fecha de corte: **2026-12-20**

## macOS (.dmg), 2026-12-20

Desarrollado en la rama `dev/macos-dmg` e integrado en `master`. Build de macOS arm64 aislado: `scripts/macos_build.sh`, con las dependencias en `.cache/` (ver `AGENTS.md`, "Build de macOS (.dmg)").

- **Build**: OK, con `-DBUILD_WERROR=ON`, en macOS 15.8 (Apple Silicon) con las Command Line Tools.
- **Paquete**: `Apollo-macos-arm64-<versión>.dmg`, publicado en los releases de GitHub (unos 29 MB; la app ocupa 64 MB). Firmado con el certificado local (`codesign --verify --deep --strict` OK), `Info.plist` válido, sin LC_RPATH, y todas las dylibs dentro de `Contents/Frameworks`. Necesita macOS 15.8 o posterior (la versión de la máquina de build). Comprobado con dos versiones distintas de la app, antes de agregar la versión al requisito de firma: ambas cumplían el mismo requisito. Con la firma por versión, cada una tiene su propio requisito (ver "Firma por versión"). Falta confirmar que macOS pide los permisos de nuevo al instalar la versión siguiente.
- **Audio del sistema**: funciona sin driver. Probado el 2026-12-20 en esta Mac (macOS 15.8.3, salida a 44.1 kHz) con una app de prueba que usa el mismo `av_audio.mm`: capturó un tono de 440 Hz en 2, 6 y 8 canales a 48 kHz, sin pérdidas, y silencio al cortar el tono. Falta probarlo en un stream real.
- **Display virtual**: probado el 2026-12-20 en la misma Mac (macOS 15.8.3, M4 Pro) con una app de prueba que usa el mismo `virtual_display.mm` y la captura anterior (AVFoundation, `av_video.m`). Se crearon pantallas de 1920x1080@60, 2560x1440@120, 2340x1080@90, 3840x2160@60 (Retina) y 2732x2048@120 (Retina), todas con los píxeles y la frecuencia exactos. Crear tardó entre 0,2 y 0,6 s y quitar, entre 0,1 y 0,3 s; al quitarla, la disposición de las pantallas queda igual a la inicial. La captura dio 60 cuadros por segundo a 1920x1080 y a 3840x2160 (5 s cada una), con separación máxima entre cuadros de 40 ms y 24 ms. Falta probar la captura a más de 60 Hz, y el mouse y el teclado sobre la pantalla virtual.
- **Tapa y escritorio real**: la pantalla virtual solo existe con la tapa cerrada y sin otro monitor. Probado el 2026-12-20 con un programa que usa el mismo `virtual_display.mm` y simula la tapa: con la tapa abierta nunca se crea; al cerrarla, la virtual queda lista para capturar en 0,3 a 0,5 s; al abrirla, el escritorio real vuelve en 0,5 a 0,8 s, también con el stream trabado, con el cliente cortado, con Apollo sin responder y tras tres ciclos seguidos. Si el proceso muere, macOS quita la pantalla virtual. Comprobado cada vez desde otro proceso. Con la tapa real, la Mac siguió despierta al cerrarla y la pantalla virtual se vio en el stream. Sin probar: desenchufar el cargador con la tapa cerrada y un monitor externo.
- **Revisión al arrancar**: probado el 2026-12-20 con una app de prueba que usa el mismo `virtual_display.mm`. La primera vez tarda 0,16 s, crea una sola pantalla de 1280x720 y no cambia la principal; las siguientes no crean nada. Con una actualización simulada vuelve a probar; con una falla simulada informa `failed`, borra el archivo y se recupera cuando la falla desaparece; si falta la función, informa `unavailable`. En la web, los avisos de `failed` y `unavailable` aparecen en la página de inicio y en Audio/Video, `ready` solo en Audio/Video, y no aparece nada con `unknown`, ni en Linux ni en Windows. Sin probar: Apollo completo arrancando con la revisión (la app no se instaló) y una actualización real de macOS.
- **Aviso de versión nueva**: en macOS la página de inicio no consulta GitHub ni ofrece versiones del Apollo original, y no se muestra la opción de avisar versiones preliminares. Comprobado con los archivos web compilados y un servidor de prueba; en Linux y Windows sigue igual.
- **Permisos**: el borrado automático se probó el 2026-12-20 con una app aparte que usa el mismo `permissions.mm` (cuatro casos: primera vez, sin cambios, firma nueva y abierta desde una terminal). Solo tocó sus propios permisos. La ventana de administrador funcionó en la app real. Sin probar: el reinicio automático al dar el permiso.
- **Tests en macOS**: los 17 de `VirtualDisplayTest`, los 16 de `PowerTest`, los 5 de `CaptureRetryTest`, los 5 de `SCCaptureTest`, los 18 de `PermissionsTest`, los 16 de `LidPermissionTest` y los 5 de `ControlErrorsTest` pasan. Del resto, 195 pasan y 33 fallan, los mismos heredados de Sunshine que en Linux. Los 27 de `AVAudioTest` no se volvieron a correr, porque ese código no cambió desde que pasaron. No se corrieron `AudioTest`, `EncoderTest` ni `MouseHIDTest`, porque piden permisos en pantalla.
- **Smoke test**: `--help` funciona.
- **Prueba real**: el 2026-12-20 el usuario instaló la app y la usó con Moonlight en Linux. Con la tapa abierta funcionó: imagen del escritorio real, audio del sistema, mouse y teclado. Al cerrar la tapa, la pantalla virtual se creó y la Mac siguió despierta, pero la captura falló durante 8 s (`CGLChoosePixelFormat() returned NULL`) y la conexión se cortó; al abrirla, el escritorio real volvió bien. Después de reconectar, el cursor no se veía en el stream. Este `.dmg` cambia la captura para corregir las dos cosas; falta confirmar el cursor. Con la captura nueva, la pantalla virtual con la tapa cerrada funcionó. Hubo dos cortes: uno al desenchufar el cargador (la Mac se durmió) y otro a los 3 minutos, por un mensaje de control dañado. Los dos están corregidos. Con la corrección, un stream siguió más de 10 minutos con la tapa cerrada y el bloqueo de sueño activo. Falta confirmar que sigue al desenchufar el cargador.

| Tarea | Rama | Estado | Notas |
|---|---|---|---|
| D1. Script de build y `.dmg` | `tarea/d1` | Integrada en `dev/macos-dmg` | `scripts/macos_build.sh`, `MACOS_LINK_DIRECTORIES` configurable y `.cache/` en `.gitignore`. |
| D2. cmake<4, PATH limpio, sin ICU | `tarea/d2` | Integrada en `dev/macos-dmg` | Boost 1.89 no configura con CMake 4.x. |
| D3. zlib y OpenSSL fijado | `tarea/d3` | Integrada en `dev/macos-dmg` | Simple-Web-Server forzaba el OpenSSL de Homebrew. |
| F1. `boost::process::v1` y sin VLA | `tarea/f1` | Integrada en `dev/macos-dmg` | `misc.mm` e `input.cpp`. |
| F2. Advertencias de clang | `tarea/f2` | Integrada en `dev/macos-dmg` | Se dejan visibles sin cortar el build, en `cmake/compile_definitions/macos.cmake`. El código compartido queda como en master. |
| D4. Binario real dentro de la app | `tarea/d4` | Integrada en `dev/macos-dmg` | El install deja un symlink a `sunshine-<versión>`. |
| D5. Versión mínima de macOS | `tarea/d5` | Integrada en `dev/macos-dmg` | `LSMinimumSystemVersion` sale de `CMAKE_OSX_DEPLOYMENT_TARGET`. |
| Documentación | `tarea/doc-a`, `tarea/doc-b`, `tarea/doc-c` | Integrada en `dev/macos-dmg` | README, `AGENTS.md`, `CHANGELOG.md` y `STATUS.md`. |
| A1-A3. Audio del sistema | `tarea/a1`, `tarea/a2`, `tarea/a3` | Integrada en `dev/macos-dmg` | Core Audio process taps, portado de LizardByte/Sunshine#4209 y #6213. |
| I1. Cambios independientes por sistema | `tarea/i1` | Integrada en `dev/macos-dmg` | Lo de macOS en código compartido va dentro de `#ifdef __APPLE__`. |
| V1-V4. Display virtual | `tarea/v1`, `tarea/v2`, `tarea/v3`, `tarea/v4` | Integrada en `dev/macos-dmg` | `CGVirtualDisplay` (API privada), captura y mouse, conexión con el stream, opción `macos_virtual_display` y documentación. |
| W1-W2. Revisión del display virtual | `tarea/w1`, `tarea/w2` | Integrada en `dev/macos-dmg` | `check` al arrancar, estado en `/api/config` y aviso en la interfaz web. |
| X1. Aviso de versión nueva | `tarea/x1` | Integrada en `dev/macos-dmg` | La página de inicio no ofrece en macOS las versiones del Apollo original. |
| L1. Tapa y sueño | `tarea/l1` | Integrada en `dev/macos-dmg` | `power.{h,mm}`: estado de la tapa, no dormir con un cliente conectado y proceso guardián. |
| F1b. Pantalla según la tapa | `tarea/f1` | Integrada en `dev/macos-dmg` | Un hilo propio crea y quita la pantalla virtual. |
| C1. Captura con límite de tiempo | `tarea/c1` | Integrada en `dev/macos-dmg` | Reintenta, cambia de pantalla durante el stream y nunca espera para siempre. |
| I1b. Mouse | `tarea/i1` | Integrada en `dev/macos-dmg` | Sigue a la pantalla que se transmite. |
| M1. Eventos de macOS | `tarea/m1` | Integrada en `dev/macos-dmg` | El hilo principal los atiende siempre; sin eso, el proceso deja de ver las pantallas nuevas. |
| P1. Rutas del paquete | `tarea/p1` | Integrada en `dev/macos-dmg` | Las bibliotecas ya no buscan archivos en la carpeta de compilación. |
| K1. Certificado de firma | `tarea/k1` | Integrada en `dev/macos-dmg` | Modo `cert` y firma estable, para que los permisos se conserven entre versiones. |
| SC1. Módulo de ScreenCaptureKit | `tarea/sc1` | Integrada en `dev/macos-dmg` | Adaptado de Sunshine, con límites de tiempo. |
| SC2. Captura nueva | `tarea/sc2` | Integrada en `dev/macos-dmg` | `display.mm` usa ScreenCaptureKit y se borra `av_video`. |
| PM1. Permisos al abrir | `tarea/pm1` | Integrada en `dev/macos-dmg` | Renueva permisos al cambiar la firma y se reinicia al dar el de pantalla. |
| ST1. Mensaje dañado | `tarea/st1` | Integrada en `dev/macos-dmg` | Se descarta el mensaje; el stream se corta solo tras 20 seguidos. |
| LP1. Permiso de administrador | `tarea/lp1` | Integrada en `dev/macos-dmg` | Pide una vez la contraseña para `pmset disablesleep`. |
| LP2. No dormir sin cargador | `tarea/lp2` | Integrada en `dev/macos-dmg` | Con la tapa cerrada, la Mac sigue despierta al desenchufar el cargador. |
| FX1. Cierre de tapa tras enchufar el cargador | `tarea/fx1` | Integrada en master. Falta la prueba manual (pendiente 5) | La marca del kernel se renueva en cada pasada, y la pantalla se vuelve a crear si la Mac queda despierta a medias. |
| H1. Funciones de HDR | `tarea/h1` | Integrada en master | `src/platform/macos/hdr.{h,mm}`: pantalla con HDR, metadatos y conversión a BT.2100 PQ. |
| H2. Captura en HDR | `tarea/h2` | Integrada en master | ScreenCaptureKit pide HDR y vuelve a SDR si macOS lo rechaza. |
| H3. HDR en display.mm | `tarea/h3` | Integrada en master | `display.mm` decide si el stream va en HDR y da los metadatos al cliente. |
| H4. Prueba de pantalla virtual HDR | sin rama, programa en `.cache/pruebas/vd-hdr` | Corrido el 2026-12-20: `transferFunction` = 1 da HDR (EDR 5,0) | Programa de prueba en `.cache/pruebas/vd-hdr`. |
| H5. Documentación del HDR | `tarea/h5` | Integrada en master | `AGENTS.md`, `CHANGELOG.md`, `STATUS.md` y `README.md`. |
| H7. Pantalla virtual HDR | `tarea/h7` | Integrada en master | Con HDR pedido, la pantalla virtual se crea con `transferFunction` = 1. |
| H8. Documentación de la pantalla virtual HDR | `tarea/h8` | Integrada en master | `AGENTS.md`, `CHANGELOG.md`, `STATUS.md` y `README.md`. |
| H9. Documentación de la versión 0.2.0 | `tarea/h9` | Integrada en master | Prueba real, notas y nombre del `.dmg` con la versión. |
| N1. Pantalla sin nombre y encendido al conectar | `tarea/n1` | Integrada en master | La pantalla de reemplazo sin nombre no cuenta como monitor; las pantallas se encienden al conectarse un cliente con la tapa cerrada. |
| N2. Documentación de la pantalla negra | `tarea/n2` | Integrada en master | `AGENTS.md`, `STATUS.md` y `CHANGELOG.md`. |
| F1. Firma con la versión | `tarea/f1` | Integrada en master | `scripts/macos_build.sh` agrega la versión al requisito designado. |
| F2. Permisos borrados en cada firma nueva | `tarea/f2` | Integrada en master | `forget_stale` se llama en cada arranque. |
| F3. Documentación de la firma por versión | `tarea/f3` | Integrada en master | `AGENTS.md`, `README.md`, `STATUS.md` y `CHANGELOG.md`. |
| P1. Pedido del cargador en power | `tarea/p1` | Integrada en master | `power.mm` combina el pedido del stream con el del cargador. |
| P2. Hilo del cargador | `tarea/p2` | Integrada en master | `standby.mm` revisa el cargador cada 250 ms. |
| P3. Opción macos_stay_awake_on_charger | `tarea/p3` | Integrada en master | Configuración, web, locales y `docs/configuration.md`. |
| P4. Documentación | `tarea/p4` | Integrada en master | `AGENTS.md`, `README.md`, `STATUS.md` y `CHANGELOG.md`. |

## Despierta con el cargador, 2026-12-21

**Estado: publicado en la versión 0.2.2. Probado el 2026-12-21 en la Mac real:** con el cargador y sin stream, se cerró la tapa y la Mac siguió despierta. El cliente se conectó sin abrirla, Apollo creó la pantalla virtual y se vio el escritorio. Falta probar que, con batería, cerrar la tapa duerma la Mac.

- Problema: con la tapa cerrada y sin stream, macOS duerme la MacBook a los 5 segundos ("Clamshell Sleep"). Dormida, no puede aceptar una conexión: Moonlight da timeout. Apollo solo la mantenía despierta durante un stream y hasta 5 minutos después (prueba del 2026-12-21).
- Descartado: despertarla por red (Wake-on-LAN). En una MacBook con chip de Apple por Wi-Fi no es confiable.
- Solución: opción `macos_stay_awake_on_charger` (activada por defecto; Configuración > Audio/Video). Con el cargador y Apollo abierto, la Mac no se duerme aunque la tapa esté cerrada y no haya stream; las pantallas se apagan igual. Con batería, cerrar la tapa la duerme como siempre. Solo en Macs con tapa.
- Cómo: un hilo de Apollo (`src/platform/macos/standby.{h,mm}`) revisa cada 250 ms el cargador (`power::on_charger`) y llama a `power::stay_awake_on_charger`. En `power.mm`, ese pedido se combina con el del stream. Usa la marca del kernel, `pmset -a disablesleep` con la tapa cerrada y una aserción `PreventUserIdleSystemSleep` para la inactividad con la tapa abierta.
- Al desenchufar el cargador sin stream, Apollo suelta el pedido y la Mac puede dormirse.

## Firma por versión, 2026-12-21

**Estado: publicado en la versión 0.2.2. Probado el 2026-12-21:** al instalar la 0.2.2 sobre la 0.2.1, Apollo borró los permisos de la versión anterior, guardó la firma nueva y se reinició.

- F1: `scripts/macos_build.sh` firma con el requisito designado `identifier "io.github.apollo-for-all.apollo" and certificate leaf = H"..." and info[CFBundleShortVersionString] = "<versión>"`. Falla si el requisito no nombra el certificado y la versión. Recompilar la misma versión conserva los permisos; una versión nueva los pide de nuevo. Sin certificado, la firma es ad-hoc.
- F2: `permissions::forget_stale` se llama en cada arranque, antes de revisar el permiso de pantalla. Si la firma cambió respecto de la guardada en `~/.config/sunshine/macos_permissions`, corre `tccutil reset All io.github.apollo-for-all.apollo`, guarda la firma nueva y vuelve a ejecutar Apollo. Así también se borran los permisos de una versión anterior cuya firma no incluía la versión (hasta la 0.2.0).
- Los permisos que se piden de nuevo: grabación de pantalla, accesibilidad y grabación de audio del sistema. El permiso de administrador (regla de sudoers para `pmset`) no depende de la firma y no se vuelve a pedir.

## Pantalla negra con la tapa cerrada, 2026-12-21

**Estado: publicado en la versión 0.2.2.** Probado el 2026-12-21: con la tapa cerrada, el cliente se conectó, Apollo encendió las pantallas y creó la pantalla virtual. Falta reproducir el caso de la pantalla de reemplazo sin nombre (más de 5 minutos sin clientes).

- Causa: la Mac quedó despierta con la tapa cerrada y sin ninguna pantalla encendida, después de que Apollo quitó su pantalla virtual (5 minutos sin clientes). macOS mostró una pantalla de reemplazo (ID 24) que no es de Apollo, sin nombre (`NSScreen.localizedName` vacío), que no da imagen y no figuraba como dormida.
- Al conectarse un cliente, Apollo la contó como monitor, no creó su pantalla virtual y el cliente vio negro. Abrir y cerrar la tapa lo arreglaba.
- Corrección: una pantalla que macOS conoce pero con nombre vacío no cuenta como monitor (`display_info_t::unnamed`, `has_empty_name`). El registro lo dice una vez por pantalla: `Display <id> has no name (...)`.
- Corrección: cuando un cliente se conecta con la tapa cerrada, Apollo enciende las pantallas (`power::wake_display()`), con el registro `A client connected with the lid closed: turning the displays on`. Una pantalla que `NSScreen` todavía no conoce sí cuenta, porque puede ser un monitor recién enchufado.

## HDR en macOS, 2026-12-20

**Estado: publicado en la versión 0.2.0. Probado el 2026-12-20 en un stream real, con la tapa abierta y cerrada.** Si el cliente pide HDR y la pantalla transmitida lo admite, Apollo captura en HDR, convierte los cuadros a 10 bits BT.2100 PQ y envía HEVC Main10. Si no, el stream sigue en SDR como antes.

- Resultado del build (2026-12-20): compila sin advertencias. `HdrTest` (9) pasa. Los tests de macOS de siempre (82) pasan. Del resto, 195 pasan y los mismos 33 fallan.
- Prueba real (2026-12-20, con Moonlight), tapa abierta: HDR en la pantalla integrada (registro: `HDR capture of display 1: on`, `Color coding: HDR (Rec. 2020 + SMPTE 2084 PQ)`). Moonlight mostró "HEVC 10-bit HDR".
- Prueba real (2026-12-20, con Moonlight), tapa cerrada: la pantalla virtual se creó con `HDR yes` y la captura en HDR. Moonlight mostró "HEVC 10-bit HDR". macOS entrega la imagen ya en BT.2100 PQ (`converted to BT.2100 PQ: no`).
- En HDR, el escritorio y las apps SDR se ven más oscuros que en SDR: el contenido SDR va a un nivel fijo de blanco, por debajo del máximo de la pantalla del cliente. Es lo normal (en Windows pasa lo mismo). El brillo se ajusta en la pantalla del cliente (perfil HDR de la tele o del monitor).
- Pantalla virtual: con HDR pedido por el cliente, se crea con `transferFunction` = 1, que le da margen HDR (EDR 5,0, prueba del 2026-12-20). Si macOS no tiene ese inicializador, queda en SDR. Probado el 2026-12-20 en un stream real, con la tapa cerrada.

## Estado actual

Apollo-for-all agrega un **display virtual para Linux**. Así, cuando un cliente se conecta, el host crea (o habilita) una salida con la resolución y el refresh del cliente, sin depender de un monitor físico.

**Trabajo terminado.** El 2026-12-18 el usuario confirmó que el AppImage funciona correctamente en su escritorio niri (Wayland) del sistema principal.

Todas las tareas (A a O) están integradas en `master`. Sus ramas y clones fueron borrados.

### Resultados

- **Build**: OK (master en el commit `3874a06`, antes de las tareas de documentación).
- **Tests**: 275 ejecutados, 242 pasan y 33 fallan. Los 33 fallos son tests upstream heredados de Sunshine que Apollo nunca actualizó; no los causa este trabajo:
  - `DisplayDeviceConfigTest` (28): Apollo guarda los refresh rates en milihertz, y los tests esperan hertz.
  - `ConfigConsistencyTest` (2): opciones de Apollo que faltan en `docs/configuration.md` y en `en.json`, y diferencias de orden causadas por `isolated_virtual_display_option`.
  - `MdnsInstanceNameTest` (3): los tests esperan "Sunshine" y Apollo devuelve "Apollo".
  - Los 32 tests del display virtual (EDID, KMS, archivo de estado) pasan. Los 9 tests de pairing también.
- **AppImage**: `bins/Apollo-x86_64.AppImage`, de 43.764.216 bytes, ejecutable. Ya no se guarda en git: se publica en los releases de GitHub. Smoke test: `--help` funciona, no faltan bibliotecas y incluye el helper `usr/libexec/apollo/apollo-vdisplay-helper`.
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
4. macOS: soporte de gamepads. Hoy no funcionan: las funciones de gamepad de `src/platform/macos/input.cpp` están sin implementar. Sunshine los agregó en 2026 ([#5807](https://github.com/LizardByte/Sunshine/pull/5807)) con [libvirtualhid](https://github.com/LizardByte/libvirtualhid), pero esa vía usa un servicio aparte con licencia paga y un entitlement de Apple (`com.apple.developer.hid.virtual.device`), que una app sin cuenta de desarrollador de Apple no puede tener. Falta evaluar si hay otra vía.
5. **Prueba manual pendiente** (macOS, versión 0.1.1): confirmar en la Mac real que el stream sigue si la tapa se cierra justo después de enchufar o desenchufar el cargador. La corrección compila y pasa sus tests, pero la falla no se puede simular sin cerrar la tapa. Pasos, para repetir varias veces porque la falla no aparecía siempre:
   - Con la tapa abierta, conectarse desde Moonlight, enchufar el cargador y cerrar la tapa 1 o 2 segundos después. La imagen puede tardar unos segundos, pero el stream tiene que seguir.
   - Abrir la tapa, desenchufar el cargador y cerrarla enseguida.
   - Con la tapa cerrada, enchufar y desenchufar el cargador.
6. Opcional (macOS, HDR): al retomar una sesión con otro pedido de HDR, volver a crear la pantalla virtual. Hoy hay que cerrar la app en Moonlight.
7. Opcional (macOS, HDR): un ajuste para subir el nivel de blanco del contenido SDR en HDR, parecido al de Windows.
8. **Prueba manual pendiente** (macOS, pantalla negra): con la tapa cerrada, desconectarse y esperar más de 5 minutos (Apollo quita la pantalla virtual). Después conectarse sin abrir la tapa: el stream tiene que mostrar el escritorio. El registro tiene que decir `A client connected with the lid closed: turning the displays on`, y `Display ... has no name` si aparece la pantalla de reemplazo. Hacerla con el cargador enchufado.
9. **Prueba manual pendiente** (macOS, con batería): con la tapa cerrada y sin stream, desenchufar el cargador. La Mac tiene que dormirse.

## Limitaciones conocidas

- El driver propietario de NVIDIA ignora el override de EDID. Ahí solo funciona el método headless (sway y Hyprland).
- KDE, GNOME y niri usan el método de conector.
- Aislar el display virtual (apagar los otros monitores) no está implementado en Linux todavía.
- Los modos por encima de 655.35 MHz de pixel clock reciben un refresh menor en el EDID.
- macOS: el audio del sistema necesita macOS 14.2 o posterior y el permiso de grabación de audio. Sin el permiso, el stream va en silencio.
- macOS: la pantalla virtual usa una API privada de Apple (`CGVirtualDisplay`), que puede cambiar con una actualización del sistema. El HDR funciona solo si la pantalla transmitida lo admite; el HDR de la pantalla virtual usa una propiedad sin documentar (`transferFunction`) que puede cambiar con una actualización de macOS. Si una actualización la rompe, Apollo avisa en la interfaz web.
- macOS, HDR: para cambiar el HDR hay que cerrar la app en Moonlight y volver a abrirla (con la tapa abierta; si se cierra con la tapa cerrada, la Mac se duerme).
