# AGENTS.md

Guía para cualquier agente de IA que trabaje en este repositorio.

Las preferencias de cada computadora (por ejemplo, el idioma de las respuestas) van en `CLAUDE.local.md`, en la raíz del repo. Ese archivo está en `.gitignore`: no se sube y no lleva datos personales.

## Qué es el proyecto

**Apollo-for-all** es un fork de [ClassicOldSong/Apollo](https://github.com/ClassicOldSong/Apollo), que a su vez está basado en LizardByte Sunshine. Es un host de streaming de juegos autoalojado para los clientes Artemis y Moonlight.

- Lenguaje: C++20. Build con CMake + Ninja.
- Interfaz web: Vue 3 + Vite (`src_assets/common/assets/web`).
- Binario: `sunshine`.
- Captura en Linux: `wlgrab` (Wayland, requiere `wlr-export-dmabuf`), `kmsgrab` (KMS, requiere `cap_sys_admin`), `x11grab` y NvFBC.
- Encoders: NVENC (CUDA), VAAPI y software.
- En Windows ya existe un display virtual (driver SudoVDA). Este fork agrega uno para Linux y otro para macOS (ver más abajo).

## Regla obligatoria: solo Docker

- **Todo** el desarrollo, los builds y las pruebas se hacen **solo dentro del contenedor Docker `apollo-dev`**.
- **Nada se instala ni se compila en el host.**
- La imagen `apollo-dev:base` (una sola capa, unos 6.6 GB, base `ubuntu:22.04`) se borró al terminar el trabajo de la pantalla virtual (2026-12-18). Para volver a trabajar, recrear el contenedor desde cero (ver "Recrear el contenedor desde cero").

**Excepción: macOS.** Un binario de macOS no se puede compilar en Docker, porque los contenedores son Linux. El build de macOS corre en el host con `scripts/macos_build.sh`, que no instala nada fuera del repo: todas las dependencias van en `.cache/` (ver "Build de macOS (.dmg)"). La única excepción es el certificado de firma: se crea una sola vez y vive fuera del repo.

### Layout del contenedor

| Ruta en el contenedor | Qué es |
|---|---|
| `/work/apollo` | Repo de trabajo (git, rama `master`). Siempre se queda en `master`. Su build dir es `build/`. |
| `/opt/cuda` | CUDA 12.9, recortado a lo que necesita nvcc (bin, nvvm, include, cudart/cudadevrt). Ocupa unos 381 MB. `build/cuda` es un symlink a esta carpeta. |
| `/opt/src/libva` | Fuentes de libva 2.24.1. |
| `/opt/apollo-tools/build.sh` | Symlink a `/work/apollo/scripts/apollo-dev-build.sh`. |
| `/src` | Repo del host montado en solo lectura. |
| `/out` | Carpeta `bins/` del host, ignorada por git. Solo recibe el `.AppImage` final. |

El árbol `/build/apollo` ya no existe. Las listas de apt se borran para ahorrar disco: el script de build instala los paquetes que falten con `apt-get update` previo.

### Recrear el contenedor desde cero

Son los pasos que se usaron el 2026-12-18. No se volvieron a correr de punta a punta en una sola pasada: revisar cada paso al repetirlo.

```bash
# 1. Contenedor base, con --init y los mismos montajes
docker run -d --init --name apollo-dev -e HOST_UID=$(id -u) -e HOST_GID=$(id -g) \
  -v <repo>:/src:ro -v <repo>/bins:/out ubuntu:22.04 sleep infinity
docker exec -it apollo-dev bash   # el resto se corre adentro

# 2. Herramientas mínimas y repo con submódulos
apt-get update && apt-get install -y git ca-certificates wget python3
git config --global --add safe.directory '*'
git clone --recurse-submodules /src /work/apollo

# 3. Dependencias, Node y CUDA (linux_build.sh instala CUDA en build/cuda)
cd /work/apollo
export BRANCH=master BUILD_VERSION="" COMMIT=$(git rev-parse --short HEAD)
bash scripts/linux_build.sh --step=deps --appimage-build --skip-cleanup --skip-package \
  --ubuntu-test-repo --sudo-off --publisher-name= --publisher-website= --publisher-issue-url=

# 4. CUDA a /opt/cuda, recortado a lo que necesita nvcc
mv build/cuda /opt/cuda && ln -s /opt/cuda build/cuda
cd /opt/cuda && rm -rf compute-sanitizer extras gds gds-* libnvvp nsight-compute-* \
  nsight-systems-* nsightee_plugins share src tools DOCS
cd targets/x86_64-linux/lib && rm -f libcublas* libcufft* libcurand* libcusolver* \
  libcusparse* libnpp* libnvjpeg* libnvblas* libnvrtc* libnvJitLink* libnvfatbin* \
  libcufile* libcuinj64* libaccinj64* libnvptxcompiler* libmetis*

# 5. Script de build
mkdir -p /opt/apollo-tools
ln -sfn /work/apollo/scripts/apollo-dev-build.sh /opt/apollo-tools/build.sh

# 6. Build y AppImage
/opt/apollo-tools/build.sh libva
/opt/apollo-tools/build.sh cmake     # la validación falla (URL muerta en metainfo.xml); el configure funciona
/opt/apollo-tools/build.sh build
/opt/apollo-tools/build.sh package

# 7. Limpieza, para ahorrar disco
apt-get clean && rm -rf /var/lib/apt/lists/* /root/.npm
```

Después, si se quiere una imagen chica, aplanar como se explica en "Disco".

### Arrancar el contenedor desde `apollo-dev:base`

Solo si la imagen existe (por ejemplo, después de aplanar).

```bash
docker run -d --init --name apollo-dev -e HOST_UID=$(id -u) -e HOST_GID=$(id -g) -v <repo>:/src:ro -v <repo>/bins:/out apollo-dev:base sleep infinity
```

`--init` hace que PID 1 sea `docker-init`, que recoge los procesos zombis.

### Disco

El disco del host es limitado. Dentro del contenedor se guarda solo lo que necesita el build.

- Para achicar la imagen: limpiar dentro del contenedor, después `docker export apollo-dev | docker import --change 'CMD ["sleep","infinity"]' - apollo-dev:base`, recrear el contenedor con el comando de arriba y verificar. Recién entonces se hace `docker rmi` de la imagen anterior.
- Si el host tiene menos de 20 GB libres, aplanar enseguida.
- Nunca tocar imágenes Docker que no sean de `apollo-dev`.

## Build y AppImage

Todo el build se hace dentro del contenedor con `scripts/apollo-dev-build.sh`. Dentro del contenedor, ese script está como `/opt/apollo-tools/build.sh`:

```bash
/opt/apollo-tools/build.sh libva
/opt/apollo-tools/build.sh cmake
/opt/apollo-tools/build.sh build
/opt/apollo-tools/build.sh build-tests
/opt/apollo-tools/build.sh test [gtest-filter]
/opt/apollo-tools/build.sh package
```

Modos:

- `libva`: compila libva 2.24.1 con los backends DRM y X11. El FFmpeg precompilado enlaza libva-x11, y la libva 2.14 de Ubuntu 22.04 es demasiado vieja para los drivers actuales.
- `cmake`: ejecuta `linux_build.sh --step=cmake` y `--step=validation`. La validación hoy falla porque una URL de captura de pantalla de `metainfo.xml` (upstream) ya no existe. El configure en sí funciona.
- `build`: ejecuta `linux_build.sh --step=build`.
- `build-tests` y `test [gtest-filter]`: los tests corren bajo Xvfb.
- `package`: hace `cmake --install` en AppDir, agrega `AppRun`, un icono PNG de 256x256 como `.DirIcon`, y ejecuta linuxdeploy con el plugin gtk. Salida: `/out/Apollo-x86_64.AppImage`, con modo 755.

linuxdeploy nunca se ejecuta como AppImage: el host (NixOS) registra los AppImage en binfmt_misc, y ese intérprete no existe en el contenedor. El script extrae el squashfs de linuxdeploy y ejecuta su `AppRun`.

## Build de macOS (.dmg)

Solo Apple Silicon (arm64). Alcanza con las Command Line Tools, sin Xcode. Todo lo hace `scripts/macos_build.sh`:

```bash
scripts/macos_build.sh cert        # una sola vez: crea el certificado de firma local
scripts/macos_build.sh env         # micromamba + entorno conda-forge + miniupnpc, en .cache/
scripts/macos_build.sh submodules
scripts/macos_build.sh cmake
scripts/macos_build.sh build
scripts/macos_build.sh package     # Apollo.app firmado y bins/Apollo-macos-arm64.dmg
scripts/macos_build.sh all         # los cinco pasos en orden (no incluye `cert`)
scripts/macos_build.sh test        # compila y corre los tests; acepta un filtro de GoogleTest
```

`cert` no forma parte de `all`. Se corre una vez antes de `package`.

Variables: `APOLLO_CACHE_DIR` (por defecto `<repo>/.cache`), `APOLLO_OUT_DIR` (por defecto `<repo>/bins`) y `APOLLO_SIGN_DIR` (por defecto `~/Library/Application Support/Apollo-for-all/signing`). Para compilar desde un clone (por ejemplo `.ramas/build-macos`), pasar `APOLLO_CACHE_DIR=<repo principal>/.cache`, así se reutiliza el entorno.

| Ruta | Qué es |
|---|---|
| `.cache/micromamba/` | Binario de micromamba, su caché de paquetes y `condarc` (solo conda-forge). |
| `.cache/macos-env/` | Entorno conda-forge: cmake 3.x, ninja, pkg-config, openssl, opus, nodejs y zlib. miniupnpc se compila desde fuente (no está en conda-forge) y se instala ahí, estático. |
| `.cache/src/` | Fuentes de miniupnpc. |
| `build/stage/Applications/Apollo.app` | App armada por `package`, antes de entrar al `.dmg`. |

Decisiones y por qué:

- **PATH limpio**: el script usa solo `.cache/macos-env/bin` y las rutas del sistema, así no se cuelan herramientas de Homebrew, MacPorts ni nvm.
- **`cmake<4`**: Boost 1.89, que se baja con FetchContent, no configura con CMake 4.x (error de `source_group` en `libs/locale`).
- **OpenSSL fijado**: `third-party/Simple-Web-Server` fuerza el OpenSSL de Homebrew si existe. El script fija `OPENSSL_INCLUDE_DIR`, `OPENSSL_SSL_LIBRARY` y `OPENSSL_CRYPTO_LIBRARY` al entorno.
- **`MACOS_LINK_DIRECTORIES`**: `cmake/compile_definitions/macos.cmake` agregaba `/opt/homebrew/lib`, `/opt/local/lib` y `/usr/local/lib`. Ahora se puede reemplazar, y el script pasa solo la `lib` del entorno. También se ignoran esos prefijos con `CMAKE_IGNORE_PREFIX_PATH`.
- **Boost estático y sin ICU** en Boost.Locale. ICU igual entra como dylib, porque la usa `libpsl` (dependencia de libcurl).
- **Assets en `/Applications`**: la ruta de los assets se fija al compilar (`/Applications/Apollo.app/Contents/Resources/assets`). La app solo funciona instalada en `/Applications`.
- **Dylibs**: `package` copia a `Contents/Frameworks` las dylibs que no son del sistema y reescribe las referencias a `@executable_path/../Frameworks`. La libc++ siempre es la del sistema.
- **Sin rutas personales**: el script compila con `-ffile-prefix-map`, para que la carpeta de compilación (que lleva el nombre de usuario) no quede dentro del binario. `package` falla si algún archivo de la app contiene la carpeta personal.
- **Versión mínima**: el binario apunta a la versión de macOS de la máquina de build, y `LSMinimumSystemVersion` sale de `CMAKE_OSX_DEPLOYMENT_TARGET`.
- Correr el binario (incluso `--version`) crea `~/.config/sunshine/`. En pruebas automáticas, usar solo `--help`.
- **Firma**: macOS ata los permisos a la firma. Una firma ad-hoc cambia en cada build y obliga a dar los permisos de nuevo. Con el certificado local, el requisito designado incluye la versión: `identifier "io.github.apollo-for-all.apollo" and certificate leaf = H"..." and info[CFBundleShortVersionString] = "<versión>"`. Así cada versión nueva pide los permisos de nuevo, y recompilar la misma versión los conserva. El certificado es autofirmado, vence en diciembre de 2036, no está marcado como confiable y no sirve para distribuir la app. Está en un llavero aparte, que solo se agrega a la lista de búsqueda mientras se firma. Si el certificado no existe, `package` firma ad-hoc. No leer, copiar ni commitear esa carpeta: tiene la clave privada. Si se borra, hay que crear otro y volver a dar los permisos.

Los binarios no se guardan en git (`bins/` está en `.gitignore`): el `.dmg` y el AppImage se publican en los releases de GitHub. Compilar el `.dmg` desde el commit que se etiqueta, con el árbol limpio y `BRANCH=master BUILD_VERSION=<versión> COMMIT=<hash>`, para que la versión no salga como `0.0.0` ni `.dirty`. Antes de publicarlo, comprobar que no tenga datos personales. Al publicarlo, se renombra con la versión: `Apollo-macos-arm64-<versión>.dmg`. Cada `.dmg` nuevo lleva un número de versión nuevo.

Audio en macOS:

- Con `audio_sink` vacío se usa un tap global (`setupSystemTap` en `src/platform/macos/av_audio.mm`); con un nombre se usa AVFoundation (`setupMicrophone`).
- El código sale de Sunshine (#4209, #6213). Conviene mantenerlo parecido para traer arreglos futuros.
- Si falta el permiso, Core Audio no da error: entrega silencio.
- `APOLLO_PUBLIC_AUDIO_TAP=1` hace visible el tap en Configuración de Audio MIDI, para depurar.

Captura de pantalla en macOS:

- Usa ScreenCaptureKit (`src/platform/macos/sc_capture.{h,mm}`), adaptado de Sunshine (#5511, #6160, #6214). Conviene mantenerlo parecido para traer arreglos futuros.
- `AVCaptureScreenInput` se quitó: necesita un contexto OpenGL, que macOS no dio para una pantalla virtual con la tapa cerrada, y no vuelve a mostrar el cursor después de que una app lo oculta (LizardByte/Sunshine#3433).
- Con la pantalla quieta no llegan cuadros. `capture()` repite el último cada 16 ms.
- Toda espera a macOS tiene un límite. Si la captura falla durante 20 s seguidos, termina el stream (`capture_retry.h`).
- En macOS la captura y la codificación corren en el mismo hilo (`encode_run_sync` en `src/video.cpp`).
- Sin el permiso de grabación de pantalla, Apollo arranca con "Unable to find display or encoder during startup" y el cliente recibe el error 503. Si la app figura activada y aun así falla, el permiso quedó atado a otra firma: `tccutil reset All io.github.apollo-for-all.apollo` y volver a darlo. Apollo ya hace ese reset solo cuando cambia la firma (ver "Permisos en macOS").

## Permisos en macOS

- Al abrir, Apollo compara la firma con la guardada en `~/.config/sunshine/macos_permissions`. Si cambió (pasa con cada versión nueva), corre `tccutil reset All io.github.apollo-for-all.apollo`, guarda la firma nueva y se vuelve a ejecutar. Lo hace en cada arranque, no solo cuando falta el permiso, porque macOS seguiría aceptando un permiso dado a una firma sin versión. Es una vez por firma.
- Después pide el permiso de pantalla. Cuando el usuario lo da, Apollo se reinicia solo. Lo detecta un proceso aparte (`--screen-permission-check`), porque macOS no actualiza la respuesta en un proceso que ya preguntó. Hay un solo reinicio automático por apertura.
- También pide accesibilidad, si falta y el mouse o el teclado están activados.
- Solo actúa si la app se abrió como app (`getppid() == 1`), no desde una terminal.
- Código: `src/platform/macos/permissions.{h,mm}`.

## Mensajes de control dañados en macOS

- Un mensaje de control que no se puede verificar ("Failed to verify tag") se descarta y se anota en el registro, en vez de cortar el stream. Un mensaje incompleto se trata igual. El stream solo se corta si fallan 20 seguidos (`control_errors.h`, y `src/stream.cpp` dentro de `#ifdef __APPLE__`).
- No se sabe por qué llegan dañados. En Linux y Windows no cambia.

## HDR en macOS

- Cuándo hay HDR: el cliente lo pide (`dynamicRange`), macOS es 15 o posterior y la pantalla que se transmite admite HDR (su `maximumPotentialExtendedDynamicRangeColorComponentValue` es mayor que 1). Si no se cumple, el stream sigue en SDR. La pantalla de una MacBook Pro con pantalla XDR lo admite.
- Captura: ScreenCaptureKit con `captureDynamicRange = SCCaptureDynamicRangeHDRCanonicalDisplay` y espacio de color `kCGColorSpaceITUR_2100_PQ` (propiedad `hdr` de `SCCapture`). Si macOS rechaza el HDR, la captura vuelve sola a SDR.
- Conversión: si el cuadro no es 10 bits 4:2:0 con primarios BT.2020, transferencia PQ y matriz BT.2020, `hdr::converter_t` lo convierte en la GPU con `VTPixelTransferSession`. Si la conversión falla, se manda el cuadro original. El registro muestra una vez qué formato entrega macOS ("HDR capture delivers ...").
- Metadatos (`get_hdr_metadata`): primarios BT.2020 y blanco D65, como en Windows; brillo máximo 1000 nits, mínimo 0,005 nits y 1000 nits de pantalla completa. Los valores del contenido (MaxCLL y MaxFALL) van en 0.
- FFmpeg (`hevc_videotoolbox`) no escribe en el video los metadatos de mastering display ni de content light level; el cliente los recibe igual por el canal de control.
- Pantalla virtual: si el cliente pide HDR, se crea con `transferFunction` = 1 en `CGVirtualDisplayMode` (inicializador sin documentar `initWithWidth:height:refreshRate:transferFunction:`, `detail::transfer_function`). Con ese valor la pantalla tiene margen HDR (EDR 5,0, probado el 2026-12-20 en macOS 15.8.3). Con 0, 2, 3 o 4 queda en SDR (EDR 1,0). El espacio de color sigue siendo sRGB. Si macOS no tiene ese inicializador, se crea en SDR. Cada stream nuevo crea la pantalla de nuevo, con el HDR que pidió ese cliente. El registro dice `HDR yes` o `HDR no` en la línea de la pantalla creada. Probado el 2026-12-20 en un stream real, con la tapa abierta y cerrada.
- Código: `src/platform/macos/hdr.{h,mm}`, la propiedad `hdr` de `SCCapture` y `is_hdr()`/`get_hdr_metadata()` en `display.mm`.
- Tests: `HdrTest` (9), solo funciones que no dependen de la pantalla. Probado el 2026-12-20 en un stream real, con la tapa abierta y cerrada.
- Escritorio más oscuro en HDR: es normal, no es un error de Apollo. El contenido SDR va a un nivel fijo de blanco, por debajo del máximo de la pantalla del cliente (en Windows pasa lo mismo). El brillo se ajusta en la pantalla del cliente.
- El pedido de HDR se lee al iniciar la app. Si se retoma una sesión, la pantalla virtual queda como estaba. Para cambiar el HDR, cerrar la app en Moonlight y volver a abrirla. Con la tapa cerrada, cerrar la app deja dormir a la Mac: abrir la tapa antes.

## Flujo de subagentes y clones

Un orquestador define tareas pequeñas y precisas. Los subagentes (Haiku) las implementan.

1. Cada tarea tiene su propia carpeta `.ramas/tarea-<x>`, que es un **clone separado** del repo. La carpeta `.ramas/` está en `.gitignore`.
2. Dentro del clone, el subagente cambia a su rama con `git switch -c tarea/<x>` y trabaja y commitea **solo** ahí.
3. Los subagentes **nunca** tocan `/work/apollo` directamente, **nunca** cambian la rama de la copia principal (que siempre queda en `master`) y **nunca** hacen merge.
4. El orquestador revisa el reporte y el diff de cada tarea. Después, en `/work/apollo`, trae la rama, hace merge a `master` con `--no-ff`, borra la rama y la carpeta del clone.
5. El orquestador vigila que no queden subagentes colgados o zombis, y los cierra si hace falta.
6. Los subagentes **nunca** desactivan ni eluden los hooks de git (`core.hooksPath`, `--no-verify`). Si un hook les bloquea algo, se detienen y lo reportan.

```bash
git clone /work/apollo .ramas/tarea-<x>
git -C .ramas/tarea-<x> switch -c tarea/<x>
# el subagente trabaja y commitea dentro de .ramas/tarea-<x>
cd /work/apollo
git fetch .ramas/tarea-<x> tarea/<x>:tarea/<x>
git merge --no-ff tarea/<x>
git branch -d tarea/<x>
rm -rf .ramas/tarea-<x>
```

## Reglas de código

- **Cada sistema operativo, independiente**: un cambio para un sistema no altera lo que compilan los demás. Va en `src/platform/<sistema>/` y en su archivo de CMake. Si hace falta tocar código compartido, va dentro de `#ifdef` de ese sistema. Para comprobarlo: `unifdef -U__APPLE__ <archivo>` (o la macro que corresponda) tiene que dar lo mismo antes y después del cambio. La web es común a los tres: lo de un sistema va detrás de una condición de plataforma (`platform === 'macos'`).
- C++20, indentación de 2 espacios. El estilo está en `.clang-format` (en la raíz del repo).
- Los builds usan `-DBUILD_WERROR=ON`: las advertencias son errores.
- **Nueva opción de configuración**: hay que agregarla de forma consistente en todos estos lugares:
  1. `src/config.h`
  2. `src/config.cpp` (campo del struct, inicializador posicional y parser)
  3. `src_assets/common/assets/web/config.html`
  4. El archivo `.vue` de la pestaña correspondiente
  5. `docs/configuration.md`
  6. Locale `en.json`

  `tests/integration/test_config_consistency.cpp` verifica esta consistencia.
- Tests unitarios: GoogleTest, en `tests/unit`. Se detectan automáticamente.
- Los tests exclusivos de Linux van envueltos en `#ifdef __linux__`.

## Display virtual en Linux

Código en `src/platform/linux/virtual_display/`:

| Archivo | Función |
|---|---|
| `edid.{h,cpp}` | Genera un EDID 1.4 (timings CVT-RB v2) con la resolución y el refresh exactos del cliente. El serial sale de la identidad del cliente, así cada cliente es "el mismo monitor" y el escritorio recuerda su disposición. Validado con `edid-decode` (conformidad PASS). |
| `kms_connector.{h,cpp}` | Elige un conector libre (prioridad HDMI > DVI > DP > VGA; omite eDP/LVDS y el driver propietario de NVIDIA). Escribe el EDID en `edid_override` de debugfs y fuerza el conector con `status` de sysfs. |
| `packaging/linux/virtual-display/apollo-vdisplay-helper` | Helper en bash que corre como root mediante `sudo -n`. |
| `compositor.{h,cpp}` | Detecta el escritorio (sway, Hyprland, niri, KDE, GNOME, X11). Crea salidas headless nativas en sway y Hyprland, y habilita la salida con el modo correcto en niri, sway, Hyprland, KDE y X11 (xrandr). |
| `virtual_display.{h,cpp}` | Fachada con selección automática: headless si está disponible con captura Wayland, si no conector KMS, si no ninguno. Archivo de estado para limpiar tras un crash: `$XDG_RUNTIME_DIR/apollo-vdisplay.state` si ese directorio es privado; si no, `~/.config/sunshine/apollo-vdisplay.state`. |

Otros puntos relacionados:

- La captura acepta un nombre de salida (por ejemplo `HDMI-A-1`) además del índice numérico (wlgrab, kmsgrab, x11grab y `video.cpp`). Un nombre desconocido falla en vez de caer a otra salida, así el sondeo de encoders elige uno que pueda capturar esa GPU.
- Opción de configuración `linux_virtual_display` (activada por defecto): se detecta sola y se usa en cada stream. Se puede desactivar en Configuración > Audio/Video.
- `--install` del AppImage instala el helper en `/usr/local/libexec/apollo/` y una regla de sudoers en `/etc/sudoers.d/apollo-vdisplay`. En NixOS imprime el fragmento de `security.sudo.extraRules`.

## Display virtual en macOS

Código en `src/platform/macos/virtual_display/` (`follow`, `unfollow`, `set_client_connected`, `refresh`, `create`, `remove`, `active_display`, `check`). Lo usa `src/process.cpp` dentro de `#ifdef __APPLE__` y `src/platform/macos/input.cpp`.

- Regla de decisión en `detail::wants_virtual`: con la tapa abierta nunca se crea la pantalla virtual. Con la tapa cerrada, solo si no hay otro monitor. En una Mac sin tapa, solo si no hay ningún monitor.
- Pantalla de reemplazo: con la Mac despierta, la tapa cerrada y ninguna pantalla encendida, macOS muestra una pantalla sin nombre (`NSScreen.localizedName` vacío) que no da imagen. No cuenta como monitor (`display_info_t::unnamed`). Una pantalla que `NSScreen` todavía no conoce sí cuenta, porque puede ser un monitor recién enchufado. Al conectarse un cliente con la tapa cerrada, Apollo enciende las pantallas (`power::wake_display()`).
- La decide un hilo propio, no el stream. Así el escritorio real vuelve aunque el stream se trabe.
- `active_display()` se publica cuando la pantalla está conectada y con su modo. La captura espera hasta 3 s a que ScreenCaptureKit la ofrezca.
- macOS actualiza la lista de pantallas de un proceso solo si su hilo principal atiende eventos de AppKit. Si no, la segunda pantalla virtual no aparece en `CGGetOnlineDisplayList`, aunque otros procesos la vean. Por eso `mainThreadLoop` llama siempre a `platf::ui::process_events()`, y un programa de prueba tiene que hacer lo mismo.
- El orden al quitarla importa: primero se quita la pantalla y después se suelta el pedido de no dormir.
- `src/platform/macos/power.{h,mm}` maneja la tapa y el sueño, y el proceso guardián (`--lid-guardian`) restaura el sueño normal si Apollo se cae.
- El pedido al kernel de no dormir no se refleja en `AppleClamshellCausesSleep`. Por eso solo se comprueba cerrando la tapa.
- `package` reescribe en las dylibs la ruta del entorno de build (`relocate_dylibs`).
- Usa la clase privada `CGVirtualDisplay`, cargada por `NSClassFromString`. Cualquier fallo se loguea y se sigue con la pantalla configurada.
- `vendorID` y `serialNum` no pueden ser 0. El serial sale de la identidad del cliente, igual que en Linux.
- Los cambios de disposición usan `kCGConfigureForAppOnly`, así macOS los deshace si Apollo termina.
- La pantalla pertenece al proceso, por eso no hace falta archivo de estado.
- Los tests unitarios cubren solo las funciones puras, porque crear una pantalla cambia el escritorio de quien los corre.
- Después de aplicar un modo hay que verificarlo: macOS puede elegir otro (con 3840x2160 sin Retina eligió 1920x1080). Por eso `create` comprueba los píxeles y, si no coinciden, elige el modo de forma explícita.
- `CGDisplayIsOnline` devuelve -1, y no 0, para un ID que no existe. Para saber si una pantalla sigue ahí hay que mirar `CGGetOnlineDisplayList`.
- Para pruebas reales con una app suelta que necesita el permiso de grabación de pantalla, ponerla en `.cache/` y no en `/tmp`: macOS no reconoce las apps en carpetas temporales y Ajustes no puede guardarles el permiso. Esas apps de prueba se firman ad-hoc: recompilarlas cambia la firma, y hay que volver a dar el permiso.
- Las pruebas con una app suelta abierta con `open` no pueden escribir en archivos creados antes desde la terminal: hay que borrarlos primero.
- Revisión al arrancar (`check`, llamada desde `src/main.cpp`): crea la pantalla de prueba solo si cambió la versión de compilación de macOS respecto de la guardada en `~/.config/sunshine/macos_vdisplay_check` (borrar ese archivo fuerza la prueba). El estado llega a la web en `macosVdisplayStatus` de `/api/config` y `config.html` lo borra antes de guardar. Una falla al crear la pantalla, en la prueba o en un stream, borra ese archivo, y el próximo arranque vuelve a probar.
- Permiso de administrador: con la tapa cerrada y sin cargador, `powerd` borra al desenchufar la marca del kernel que usa `prevent_lid_sleep`, y la Mac se duerme en el acto. Sin privilegios no hay forma de evitarlo. Por eso `power::block_sleep` usa `pmset -a disablesleep`, que requiere el permiso de administrador de `src/platform/macos/lid_permission.{h,mm}`.
- La contraseña la pide la ventana de macOS, una sola vez; Apollo no la ve. Instala `/etc/sudoers.d/apollo-lid-<uid>`, que deja correr sin contraseña solo `/usr/bin/pmset -a disablesleep 1` y `... 0`.
- `disablesleep` solo se activa con un stream en uso y la tapa cerrada, o con el cargador y la tapa cerrada (`macos_stay_awake_on_charger`), y nunca con batería en 5% o menos. Como queda guardado en el sistema aunque se reinicie la Mac, antes se crea `~/.config/sunshine/macos_sleep_blocked`. La borran el fin del stream, abrir la tapa, el proceso guardián y el arranque siguiente de Apollo.
- Nunca correr en pruebas automáticas el binario con `--lid-permission` (abre la ventana de contraseña) ni llamar a `block_sleep`.
- `powerd` borra la marca del kernel al enchufar y al desenchufar el cargador, por eso se renueva en cada pasada (250 ms). Si la Mac queda despierta a medias (`power::fully_awake()` da false), una pantalla virtual creada en ese estado nunca da imagen: hay que despertar la Mac y crearla de nuevo.
- HDR: `transferFunction` = 1 en el modo le da margen HDR (EDR 5,0, probado el 2026-12-20 en macOS 15.8.3). Es una propiedad sin documentar: puede cambiar con una actualización de macOS.
- **Con el cargador**: con el cargador enchufado y Apollo abierto, la Mac no se duerme, aunque la tapa esté cerrada y no haya stream; las pantallas se apagan igual. Con batería, cerrar la tapa la duerme como siempre. Un hilo propio (`src/platform/macos/standby.{h,mm}`) revisa cada 250 ms el cargador (`power::on_charger`) y llama a `power::stay_awake_on_charger`. En `power.mm` ese pedido se combina con el del stream: la Mac queda despierta si cualquiera lo pide. Usa la marca del kernel, `pmset -a disablesleep` con la tapa cerrada y una aserción `PreventUserIdleSystemSleep` para la inactividad con la tapa abierta. Opción `macos_stay_awake_on_charger`, activada por defecto.

## Secretos

- **Nunca** leer ni copiar secretos (`.env`, claves, tokens, credenciales) a la sesión, a archivos o a commits.
- Si un comando o una herramienta bloquea el acceso a un secreto, no lo esquivar por otro camino: informar al usuario.
- Antes de un push, revisar que los commits nuevos no tengan datos personales (nombre de usuario, rutas `/Users/...` o `/home/...`, correo, IP) en los archivos, los mensajes, el autor ni los binarios. Al mergear entra todo el historial de la rama, no solo el estado final.
- Autor de los commits: usar la dirección `noreply` de GitHub, no un correo personal.

## Referencias

- `STATUS.md`: estado actual y tablero de tareas.
- `CHANGELOG.md`: cambios por publicar.
- `DOCKER_README.md`: notas del entorno Docker del repo.
