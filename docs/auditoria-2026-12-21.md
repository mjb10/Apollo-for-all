# Auditoría del código del fork (2026-12-21)

- **Fecha:** 2026-12-21.
- **Commit revisado:** `f35d25d7` (rama `master`).
- **Alcance:** solo el código propio del fork, desde el commit `b28d0bee` (unas 12.500 líneas: display virtual de Linux, port a macOS y scripts de build). El código heredado de Sunshine/Apollo no se revisó.
- **Método:** auditoría de solo lectura (`/ponytail:ponytail-audit`). Diez subagentes revisaron una parte cada uno, y cada hallazgo de esta lista se confirmó leyendo el código. No se compiló ni se corrió nada.
- **Carga supuesta:** una computadora que transmite, uno o pocos clientes a la vez y un solo dueño.

## Qué hace este repo

Apollo-for-all es un fork de Apollo/Sunshine, un programa que transmite juegos y el escritorio desde una computadora a clientes Moonlight o Artemis. Este fork le agrega un monitor virtual en Linux y un port completo a macOS (monitor virtual, tapa y reposo, permisos, audio y HDR).

## Estado de los arreglos

- 1, 2 y 3: corregidos el 2026-12-21, con tests nuevos: `VdisplayKms.RunHelperKeepsItsChildFromTheReaper`, `VdisplayState.CleanupStaleKeepsOutputsThatFailToDetach` y `VdisplayState.RemoveKeepsOutputThatFailsToDetach`. Probado en Linux, en el contenedor `apollo-dev`: fallan los mismos 33 tests heredados que antes, y los tests nuevos fallan si se quitan los arreglos. El 3 se probó también con `dash` y con `bash` en modo POSIX (como el `/bin/sh` de NixOS). El arreglo 1 también cambia `src/platform/macos/permissions.mm`, que todavía no se compiló en una Mac.
- 13: resuelto junto con el 2 (los dos tests de `VdisplayState`).
- 4 a 12 y 14 a 19: pendientes.

## Arreglar sí o sí

1. **Un recolector de procesos le roba el resultado a los comandos del fork** (`src/process.cpp:644-646`, que choca con `kms_connector.cpp:324-343`, `compositor.cpp:582-602` y `permissions.mm:292-296`)
   - **Qué es:** el código heredado llama a `waitpid(-1)` para recoger procesos hijos que ya terminaron. Corre en `proc_t::running()`, que el hilo de control llama hasta cada 150 ms durante todo stream (`stream.cpp:1222-1227`) y también en cada consulta HTTP.
   - **Problema:** `waitpid(-1)` recoge *cualquier* hijo, también el helper root, `swaymsg`/`xrandr` y `sudo pmset`. Si se adelanta, el código del fork cree que el comando falló y además le manda `kill` a un PID que ya puede ser de otro proceso. Consecuencias:
     - **macOS:** con la tapa cerrada, `pmset disablesleep 1` sí se aplica, pero Apollo lo cree fallido, lo deshace y no reintenta en 5 minutos. La Mac se puede dormir en pleno stream.
     - **macOS:** el pedido de permiso de administrador queda guardado como `failed` para siempre (`lid_permission.mm:103-105`).
     - **Linux:** conectar o desconectar el monitor virtual "falla" sin haber fallado.
   - **Arreglo:** un mutex compartido. Los lanzadores lo toman desde que lanzan el hijo hasta que lo recogen. El recolector usa `try_lock` y, si está ocupado, deja esa vuelta. Son unas pocas líneas.
   - **Si no se hace:** fallas al azar e imposibles de reproducir: la Mac que se duerme con la tapa cerrada, o monitores fantasma en Linux.

2. **Linux: un monitor fantasma queda conectado y nadie lo vuelve a intentar** (`virtual_display.cpp:388-397` y `:433-463`)
   - **Qué es:** al terminar el stream, `remove()` desconecta el conector y borra su línea del archivo de estado. `cleanup_stale()` hace lo mismo al arrancar después de un crash.
   - **Problema:** la línea se borra aunque `kms::detach` falle (helper ausente, 10 s de timeout o el hallazgo 1). El conector sigue "conectado", con el EDID falso, y ya no queda registro para limpiarlo.
   - **Arreglo:** llamar a `remove_state` solo si `detach` devolvió `true`. En `cleanup_stale`, conservar las líneas que fallaron en vez de borrar el archivo entero.
   - **Si no se hace:** el escritorio cree que hay un monitor que no existe, las ventanas se van a él y ese conector queda inutilizable hasta reiniciar.

3. **Helper root: `#!/usr/bin/env bash` corre bajo sudo sin contraseña** (`apollo-vdisplay-helper:1`, regla de sudoers en `AppRun:79`)
   - **Qué es:** el helper corre como root con `sudo -n`, sin contraseña, y fija un PATH seguro en la línea 18.
   - **Problema:** `env` busca `bash` *antes* de llegar a la línea 18, con el PATH que le pasa sudo. Si sudo no tiene `secure_path`, ese PATH es el del usuario. Depende de la distro: conviene revisarlo también en NixOS. En ese caso, cualquier programa que corra como el usuario pone su propio `bash` primero en el PATH y consigue root sin contraseña.
   - **Arreglo:** usar `#!/bin/sh`, que existe también en NixOS (donde `/bin/bash` no existe), fijar el PATH en la primera línea de código y volver a ejecutar el script con `bash`.
   - **Si no se hace:** en esas máquinas, la regla de sudo es una puerta a root.

## Conviene arreglar

4. **macOS: si macOS rechaza el HDR, el stream sigue marcado como HDR** (`display.mm:326-332`, `sc_capture.mm:418-428`)
   - **Qué es:** `open()` decide si hay HDR. Si macOS lo rechaza, la captura vuelve sola a SDR.
   - **Problema:** `hdr_capture` solo se asigna en la línea 326 y nunca se actualiza. El encoder sigue en HDR, el cliente recibe metadatos HDR y los cuadros SDR pasan por el conversor a PQ (el formato de brillo del HDR).
   - **Arreglo:** cuando la captura vuelve a SDR, devolver `capture_e::reinit` y recordar el rechazo, para que el próximo `open()` elija SDR. El reinicio también rearma el encoder.
   - **Si no se hace:** colores y brillo mal, sin un aviso claro.

5. **macOS: la pantalla virtual se vuelve a crear sin esperar** (`virtual_display.mm:709-712`)
   - **Qué es:** un hilo revisa cada 250 ms si hace falta la pantalla virtual. Si macOS la quitó, la olvida para crearla de nuevo.
   - **Problema:** la espera de 10 s (`next_attempt`) solo se pone cuando la creación falla. Si se crea bien y macOS la quita enseguida, se crea y se quita 4 veces por segundo, y cada vez se reordenan las pantallas.
   - **Arreglo:** poner `f.next_attempt = now + create_retry;` después del `destroy_locked()` de la línea 711. Una línea.
   - **Si no se hace:** el escritorio parpadea y se reordena en bucle.

6. **macOS: el límite de 20 s de fallas de captura se reinicia con un solo cuadro** (`display.mm:428-431`)
   - **Problema:** cada captura nueva llama a `capture_retry.reset()` con su primer cuadro. Si macOS entrega un cuadro y vuelve a fallar, la cuenta vuelve a cero en cada vuelta y el límite nunca se cumple.
   - **Arreglo:** reiniciar la cuenta solo después de unos 5 s de cuadros sin fallas.
   - **Si no se hace:** el cliente se queda con la imagen congelada en vez de cortarse y reconectar.

7. **macOS: si falla el conversor, sale audio crudo en el formato equivocado** (`av_audio.mm:193-197`)
   - **Problema:** si `AudioConverterFillComplexBuffer` falla, los bytes del dispositivo (por ejemplo 2 canales a 44,1 kHz) se escriben como si fueran del formato del cliente (por ejemplo 8 canales a 48 kHz). Sale ruido acelerado, sin nada en el registro.
   - **Arreglo:** borrar las dos líneas de esa rama. `didWriteData` queda en false y el código de abajo ya escribe silencio.
   - **Si no se hace:** se escucha ruido fuerte en vez de silencio.

8. **Linux: 4K a 120 Hz recibe un EDID de unos 74 Hz, sin aviso** (`edid.cpp:115-133`)
   - **Qué es:** AGENTS.md y `edid.h:6-7` dicen que el EDID lleva el refresh exacto del cliente.
   - **Problema:** el bloque básico del EDID admite hasta 655,35 MHz de reloj de píxel. 3840x2160@120 necesita unos 1,09 GHz, así que el código baja el refresh de a 1 Hz hasta que entra: unos 74 Hz (cálculo a mano). Afecta modos comunes como 4K120 y 1440p240.
   - **Arreglo:** como mínimo, un warning en el registro y corregir la documentación. Para dar el modo exacto hace falta un bloque de extensión DisplayID, y aun así la GPU puede rechazarlo en un conector forzado.
   - **Si no se hace:** el usuario pide 120 Hz, recibe 74 y no sabe por qué.

9. **Helper root: acepta la pantalla interna y monitores en uso** (`apollo-vdisplay-helper:59-62`, `:77-81`)
   - **Problema:** valida el formato del nombre, pero no que el conector esté libre ni que no sea eDP, LVDS o DSI (pantallas internas). Esas reglas solo están en C++ (`kms_connector.cpp:199-207`). Con la regla de sudo, cualquier programa del usuario puede cambiar como root el EDID de un monitor real.
   - **Arreglo:** en `attach`, salir con código 64 si `status` no es `disconnected` o si el nombre empieza con eDP, LVDS o DSI. Unas 3 líneas.
   - **Si no se hace:** no da root, pero cualquier programa del usuario puede desconfigurar las pantallas.

10. **macOS: `package` sin `BUILD_VERSION` arma un `.dmg` 0.0.0 sin avisar** (`scripts/macos_build.sh:168-176`)
    - **Problema:** sin `BUILD_VERSION`, el script lee la versión del caché de CMake. Ahí siempre está la de `project(Apollo VERSION 0.0.0)` (`CMakeLists.txt:7`), así que esa rama nunca da otra cosa. Sale 0.0.0 en `Info.plist` y en el requisito de firma.
    - **Arreglo:** borrar la lectura del caché y fallar si `BUILD_VERSION` está vacío.
    - **Si no se hace:** un `.dmg` 0.0.0 publicado mezcla los permisos entre versiones, que es justo lo que la firma por versión evita.

11. **Los scripts de build bajan archivos sin verificar su hash** (`macos_build.sh:403-407` y `:421-430`, `apollo-dev-build.sh:30` y `:61-62`)
    - **Problema:**
      - micromamba se baja de `releases/latest` y se ejecuta en la Mac, fuera de todo contenedor.
      - miniupnpc, libva, linuxdeploy (tag `continuous`) y su plugin (rama `master`) tampoco se verifican.
      - Si una descarga se corta, `[ -f x ] || wget` reusa el archivo a medias en la corrida siguiente.
    - **Arreglo:** fijar la versión y el `sha256` de cada archivo, bajar a `x.tmp` y renombrar recién al final.
    - **Si no se hace:** un cambio en esas fuentes corre código no revisado en la Mac de build y termina dentro de los paquetes publicados.

12. **El test de emparejamiento ya no revisa el certificado** (`tests/unit/test_http_pairing.cpp:119-126`)
    - **Problema:** antes comparaba el certificado guardado con el del cliente. Al adaptarlo a Apollo quedó solo "hay un cliente más". Si el emparejamiento guarda un certificado equivocado, el test pasa igual.
    - **Arreglo:** comparar el subject del certificado del cliente nuevo con el de entrada, como hacía el test original.
    - **Si no se hace:** un error en la parte de seguridad del emparejamiento pasa todos los tests.

13. **Falta un test: la limpieza del monitor virtual cuando el helper falla** (`tests/unit/platform/linux/test_vdisplay_state.cpp`)
    - **Problema:** ningún test llama a `remove()` ni a `cleanup_stale()` con líneas `kms` válidas. El hallazgo 2 pasa todos los tests.
    - **Arreglo:** un test con `APOLLO_VDISPLAY_HELPER` (que `kms_connector.cpp:216` ya admite) apuntando a un script que sale con 1, y que compruebe que la línea sigue en el archivo de estado.
    - **Si no se hace:** el arreglo del 2 se puede romper sin que nadie se entere.

14. **macOS: el reinicio automático también actúa al correr desde una terminal** (`permissions.mm:133-141`)
    - **Problema:** `forget_stale` y `remember` revisan `getppid() == 1`, es decir, que se abrió como app. `restart_when_granted` no lo revisa, y AGENTS.md dice que no debería actuar desde una terminal.
    - **Arreglo:** agregar `if (getppid() != 1) return;` al principio. Una línea.
    - **Si no se hace:** al dar el permiso, un `sunshine` corrido desde una terminal se reinicia solo.

## Estaría bien

15. **`macosVdisplayStatus` se puede guardar en el archivo de configuración** (`confighttp.cpp:1012-1017`)
    - **Problema:** `getConfig` pone el estado real y después lo pisa con lo que haya en el archivo, y `saveConfig` guarda cualquier clave. Una llamada directa a la API (con usuario y contraseña) puede dejar un estado falso fijo.
    - **Arreglo:** mover la línea 1012 después del bucle.
    - **Si no se hace:** la web puede mostrar un aviso de falla que no es real.

16. **Lean: `is_output_name` está copiada 4 veces** (`video.cpp:1087`, `wlgrab.cpp:30`, `x11grab.cpp:36`, `kmsgrab.cpp:296`)
    - **Arreglo:** dejar una sola en `src/platform/linux/misc.h`, con un test para `""`, `"1"`, `"1a"` y `"-1"`. Son 15 líneas menos.
    - **Si no se hace:** un cambio en la regla hay que repetirlo en cuatro lugares.

17. **Lean: `create`/`remove` de macOS solo los usan los tests** (`virtual_display.mm:788-809`)
    - **Qué pasa:** en producción se usan `follow`/`unfollow`. `process.cpp` llama a `create`/`remove` solo dentro de `#ifdef __linux__`, así que esos tests prueban código que nunca corre.
    - **Arreglo:** borrar las dos funciones junto con sus tests. Unas 30 líneas menos.
    - **Si no se hace:** se mantiene y se prueba código muerto.

18. **Lean: campos de audio que nadie lee** (`av_audio.h:109`, `:119`, `:121`)
    - **Qué pasa:** `AudioConverterInputData::avAudio`, `clientRequestedSampleRate` y `aggregateDeviceSampleRate` se escriben, pero `src/` nunca los lee.
    - **Arreglo:** borrarlos junto con sus asignaciones. Unas 6 líneas menos.
    - **Si no se hace:** confunden al leer el callback de audio.

19. **Heredado de Sunshine: errores de memoria en el micrófono de macOS** (`av_audio.mm:320`, `:334`, `:360`, `:374`)
    - **Qué pasa:** solo ocurre con `audio_sink` configurado. El código se compila sin ARC (sin manejo automático de memoria). `[audioInput release]` libera un objeto que no le pertenece, `dealloc` se llama a mano y la sesión de captura (propiedad `assign`) nunca se libera.
    - **Arreglo:** quitar los tres `release`/`dealloc` de `audioInput` y liberar la sesión en `dealloc`.
    - **Si no se hace:** posible crash y una fuga de memoria por cada stream.

Quedaron afuera unos 15 hallazgos menores o de baja confianza: GNOME en X11, una salida de sway que queda colgada si falla el listado, dos instancias de Apollo a la vez, fallas de `kqueue` en el guardián, lectura fallida de la batería, valores de modo del cliente sin validar y otros.

## Veredicto

Arreglar primero el 1 (el recolector de procesos) y el 3 (el shebang del helper root). El 2 son dos líneas y conviene hacerlo junto con el 1.

**Lean:** unas 55 líneas menos posibles; ninguna dependencia de más.

## No revisado

- El código heredado de Sunshine/Apollo: la criptografía del emparejamiento, el login de la web, RTSP, los encoders y Windows. Solo se vieron las partes que el fork cambió.
- No se compiló ni se corrió nada.
- Los números de reloj del EDID son cálculos a mano.
- Los submódulos de `third-party/` no estaban inicializados en el checkout revisado, así que no se leyeron.
- De la interfaz web solo se leyó el diff.
