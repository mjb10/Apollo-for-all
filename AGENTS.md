# AGENTS.md

Guide for any AI agent working in this repository.

Each computer's preferences (for example, the language of the replies) go in `CLAUDE.local.md`, at the root of the repo. That file is in `.gitignore`: it is not uploaded and contains no personal data.

## Language

All project files are written in English: code, comments, messages, documentation (Markdown included), commit messages and branch names. Two exceptions stay in their own language: the web UI locale files (`src_assets/common/assets/web/public/assets/locale/*.json`) and the localized texts in the code (for example the Spanish prompt in `src/platform/macos/lid_permission.mm`). The language used to talk with the user is a per-computer preference in `CLAUDE.local.md`.

## What the project is

**Apollo-for-all** is a fork of [ClassicOldSong/Apollo](https://github.com/ClassicOldSong/Apollo), which is based on LizardByte Sunshine. It is a self-hosted game streaming host for the Artemis and Moonlight clients.

- Language: C++20. Build with CMake + Ninja.
- Web UI: Vue 3 + Vite (`src_assets/common/assets/web`).
- Binary: `sunshine`.
- Linux capture: `wlgrab` (Wayland, requires `wlr-export-dmabuf`), `kmsgrab` (KMS, requires `cap_sys_admin`), `x11grab` and NvFBC.
- Encoders: NVENC (CUDA), VAAPI and software.
- On Windows a virtual display already exists (SudoVDA driver). This fork adds one for Linux and another one for macOS (see below).

## Mandatory rule: Docker only

- **All** development, builds and tests are done **only inside the Docker container `apollo-dev`**.
- **Nothing is installed or compiled on the host.**
- The image `apollo-dev:base` (a single layer, about 6.6 GB, based on `ubuntu:22.04`) was deleted when the virtual display work ended (2026-12-18). To work again, recreate the container from scratch (see "Recreate the container from scratch").

**Exception: macOS.** A macOS binary cannot be built in Docker, because containers are Linux. The macOS build runs on the host with `scripts/macos_build.sh`, which does not install anything outside the repo: all dependencies go in `.cache/` (see "macOS build (.dmg)"). The only exception is the signing certificate: it is created once and lives outside the repo.

### Container layout

| Path in the container | What it is |
|---|---|
| `/work/apollo` | Working repo (git, branch `master`). It always stays on `master`. Its build dir is `build/`. |
| `/opt/cuda` | CUDA 12.9, trimmed to what nvcc needs (bin, nvvm, include, cudart/cudadevrt). It takes about 381 MB. `build/cuda` is a symlink to this folder. |
| `/opt/src/libva` | libva 2.24.1 sources. |
| `/opt/apollo-tools/build.sh` | Symlink to `/work/apollo/scripts/apollo-dev-build.sh`. |
| `/src` | Host repo, mounted read-only. |
| `/out` | Host `bins/` folder, ignored by git. It only receives the final `.AppImage`. |

The `/build/apollo` tree no longer exists. The apt lists are deleted to save disk space: the build script installs missing packages after running `apt-get update`.

### Recreate the container from scratch

These are the steps used on 2026-12-18. They were not run end to end in one pass again: check each step when you repeat it.

```bash
# 1. Base container, with --init and the same mounts
docker run -d --init --name apollo-dev -e HOST_UID=$(id -u) -e HOST_GID=$(id -g) \
  -v <repo>:/src:ro -v <repo>/bins:/out ubuntu:22.04 sleep infinity
docker exec -it apollo-dev bash   # the rest runs inside

# 2. Minimal tools and repo with submodules
apt-get update && apt-get install -y git ca-certificates wget python3
git config --global --add safe.directory '*'
git clone --recurse-submodules /src /work/apollo

# 3. Dependencies, Node and CUDA (linux_build.sh installs CUDA in build/cuda)
cd /work/apollo
export BRANCH=master BUILD_VERSION="" COMMIT=$(git rev-parse --short HEAD)
bash scripts/linux_build.sh --step=deps --appimage-build --skip-cleanup --skip-package \
  --ubuntu-test-repo --sudo-off --publisher-name= --publisher-website= --publisher-issue-url=

# 4. CUDA to /opt/cuda, trimmed to what nvcc needs
mv build/cuda /opt/cuda && ln -s /opt/cuda build/cuda
cd /opt/cuda && rm -rf compute-sanitizer extras gds gds-* libnvvp nsight-compute-* \
  nsight-systems-* nsightee_plugins share src tools DOCS
cd targets/x86_64-linux/lib && rm -f libcublas* libcufft* libcurand* libcusolver* \
  libcusparse* libnpp* libnvjpeg* libnvblas* libnvrtc* libnvJitLink* libnvfatbin* \
  libcufile* libcuinj64* libaccinj64* libnvptxcompiler* libmetis*

# 5. Build script
mkdir -p /opt/apollo-tools
ln -sfn /work/apollo/scripts/apollo-dev-build.sh /opt/apollo-tools/build.sh

# 6. Build and AppImage
/opt/apollo-tools/build.sh libva
/opt/apollo-tools/build.sh cmake     # the validation fails (dead URL in metainfo.xml); the configure works
/opt/apollo-tools/build.sh build
/opt/apollo-tools/build.sh package

# 7. Cleanup, to save disk space
apt-get clean && rm -rf /var/lib/apt/lists/* /root/.npm
```

After that, if you want a small image, flatten it as explained in "Disk".

### Start the container from `apollo-dev:base`

Only if the image exists (for example, after flattening).

```bash
docker run -d --init --name apollo-dev -e HOST_UID=$(id -u) -e HOST_GID=$(id -g) -v <repo>:/src:ro -v <repo>/bins:/out apollo-dev:base sleep infinity
```

`--init` makes PID 1 `docker-init`, which reaps zombie processes.

### Disk

The host disk is limited. Inside the container only what the build needs is kept.

- To shrink the image: clean up inside the container, then `docker export apollo-dev | docker import --change 'CMD ["sleep","infinity"]' - apollo-dev:base`, recreate the container with the command above and verify. Only then run `docker rmi` on the previous image.
- If the host has less than 20 GB free, flatten right away.
- Never touch Docker images that are not from `apollo-dev`.

## Build and AppImage

The whole build is done inside the container with `scripts/apollo-dev-build.sh`. Inside the container, that script is at `/opt/apollo-tools/build.sh`:

```bash
/opt/apollo-tools/build.sh libva
/opt/apollo-tools/build.sh cmake
/opt/apollo-tools/build.sh build
/opt/apollo-tools/build.sh build-tests
/opt/apollo-tools/build.sh test [gtest-filter]
/opt/apollo-tools/build.sh package
```

Modes:

- `libva`: builds libva 2.24.1 with the DRM and X11 backends. The prebuilt FFmpeg links libva-x11, and the libva 2.14 from Ubuntu 22.04 is too old for current drivers.
- `cmake`: runs `linux_build.sh --step=cmake` and `--step=validation`. Validation fails today because a screenshot URL in `metainfo.xml` (upstream) no longer exists. The configure step itself works.
- `build`: runs `linux_build.sh --step=build`.
- `build-tests` and `test [gtest-filter]`: the tests run under Xvfb.
- `package`: runs `cmake --install` into AppDir, adds `AppRun`, a 256x256 PNG icon as `.DirIcon`, and runs linuxdeploy with the gtk plugin. Output: `/out/Apollo-x86_64.AppImage`, mode 755.

linuxdeploy is never run as an AppImage: the host (NixOS) registers AppImages in binfmt_misc, and that interpreter does not exist in the container. The script extracts the squashfs of linuxdeploy and runs its `AppRun`.

## macOS build (.dmg)

Apple Silicon (arm64) only. The Command Line Tools are enough, no Xcode needed. Everything is done by `scripts/macos_build.sh`:

```bash
scripts/macos_build.sh cert        # once: creates the local signing certificate
scripts/macos_build.sh env         # micromamba + conda-forge environment + miniupnpc, in .cache/
scripts/macos_build.sh submodules
scripts/macos_build.sh cmake
scripts/macos_build.sh build
scripts/macos_build.sh package     # signed Apollo.app and bins/Apollo-macos-arm64.dmg
scripts/macos_build.sh all         # the five steps in order (does not include `cert`)
scripts/macos_build.sh test        # builds and runs the tests; accepts a GoogleTest filter
```

`cert` is not part of `all`. It is run once before `package`.

Variables: `APOLLO_CACHE_DIR` (default `<repo>/.cache`), `APOLLO_OUT_DIR` (default `<repo>/bins`) and `APOLLO_SIGN_DIR` (default `~/Library/Application Support/Apollo-for-all/signing`). To build from a clone (for example `.tasks/build-macos`), pass `APOLLO_CACHE_DIR=<main repo>/.cache`, so the environment is reused.

| Path | What it is |
|---|---|
| `.cache/micromamba/` | micromamba binary, its package cache and `condarc` (conda-forge only). |
| `.cache/macos-env/` | conda-forge environment: cmake 3.x, ninja, pkg-config, openssl, opus, nodejs and zlib. miniupnpc is built from source (it is not in conda-forge) and installed there, static. |
| `.cache/src/` | miniupnpc sources. |
| `build/stage/Applications/Apollo.app` | App assembled by `package`, before it goes into the `.dmg`. |

Decisions and why:

- **Clean PATH**: the script uses only `.cache/macos-env/bin` and the system paths, so tools from Homebrew, MacPorts or nvm do not leak in.
- **`cmake<4`**: Boost 1.89, which is downloaded with FetchContent, does not configure with CMake 4.x (`source_group` error in `libs/locale`).
- **OpenSSL pinned**: `third-party/Simple-Web-Server` forces the Homebrew OpenSSL if it exists. The script pins `OPENSSL_INCLUDE_DIR`, `OPENSSL_SSL_LIBRARY` and `OPENSSL_CRYPTO_LIBRARY` to the environment.
- **`MACOS_LINK_DIRECTORIES`**: `cmake/compile_definitions/macos.cmake` added `/opt/homebrew/lib`, `/opt/local/lib` and `/usr/local/lib`. It can now be replaced, and the script passes only the `lib` of the environment. Those prefixes are also ignored with `CMAKE_IGNORE_PREFIX_PATH`.
- **Static Boost and no ICU** in Boost.Locale. ICU still comes in as a dylib, because `libpsl` (a libcurl dependency) uses it.
- **Assets in `/Applications`**: the asset path is fixed at build time (`/Applications/Apollo.app/Contents/Resources/assets`). The app only works when installed in `/Applications`.
- **Dylibs**: `package` copies the dylibs that are not from the system into `Contents/Frameworks` and rewrites the references to `@executable_path/../Frameworks`. libc++ is always the system one.
- **No personal paths**: the script builds with `-ffile-prefix-map`, so the build folder (which carries the user name) does not end up inside the binary. `package` fails if any file in the app contains the personal folder.
- **Minimum version**: the binary targets the macOS version of the build machine, and `LSMinimumSystemVersion` comes from `CMAKE_OSX_DEPLOYMENT_TARGET`.
- Running the binary (even `--version`) creates `~/.config/sunshine/`. In automated tests, use only `--help`.
- **Signature**: macOS ties permissions to the signature. An ad-hoc signature changes on every build and forces the permissions to be granted again. With the local certificate, the designated requirement includes the version: `identifier "io.github.apollo-for-all.apollo" and certificate leaf = H"..." and info[CFBundleShortVersionString] = "<version>"`. So each new version asks for the permissions again, and rebuilding the same version keeps them. The certificate is self-signed, expires in December 2036, is not marked as trusted and cannot be used to distribute the app. It is in a separate keychain, which is only added to the search list while signing. If the certificate does not exist, `package` signs ad-hoc. Do not read, copy or commit that folder: it holds the private key. If it is deleted, create another one and grant the permissions again.

Binaries are not stored in git (`bins/` is in `.gitignore`): the `.dmg` and the AppImage are published in the GitHub releases. Build the `.dmg` from the commit being tagged, with a clean tree and `BRANCH=master BUILD_VERSION=<version> COMMIT=<hash>`, so the version does not come out as `0.0.0` or `.dirty`. Before publishing it, check that it has no personal data. When publishing, rename it with the version: `Apollo-macos-arm64-<version>.dmg`. Each new `.dmg` gets a new version number.

Audio on macOS:

- With an empty `audio_sink`, a global tap is used (`setupSystemTap` in `src/platform/macos/av_audio.mm`); with a name, AVFoundation is used (`setupMicrophone`).
- The code comes from Sunshine (#4209, #6213). Keep it similar, so future fixes can be brought in.
- If the permission is missing, Core Audio gives no error: it delivers silence.
- `APOLLO_PUBLIC_AUDIO_TAP=1` makes the tap visible in Audio MIDI Setup, for debugging.

Screen capture on macOS:

- Uses ScreenCaptureKit (`src/platform/macos/sc_capture.{h,mm}`), adapted from Sunshine (#5511, #6160, #6214). Keep it similar, so future fixes can be brought in.
- `AVCaptureScreenInput` was removed: it needs an OpenGL context, which macOS did not provide for a virtual display with the lid closed, and it does not show the cursor again after an app hides it (LizardByte/Sunshine#3433).
- With a still screen no frames arrive. `capture()` repeats the last one every 16 ms.
- Every wait on macOS has a limit. If the capture fails for 20 s in a row, the stream ends (`capture_retry.h`).
- On macOS, capture and encoding run on the same thread (`encode_run_sync` in `src/video.cpp`).
- Without the Screen Recording permission, Apollo starts with "Unable to find display or encoder during startup" and the client gets error 503. If the app shows as enabled and it still fails, the permission was tied to another signature: `tccutil reset All io.github.apollo-for-all.apollo` and grant it again. Apollo already does this reset by itself when the signature changes (see "Permissions on macOS").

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
