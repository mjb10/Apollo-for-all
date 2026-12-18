# AGENTS.md

Guía para cualquier agente de IA que trabaje en este repositorio.

## Qué es el proyecto

**Apollo-for-all** es un fork de [ClassicOldSong/Apollo](https://github.com/ClassicOldSong/Apollo), que a su vez está basado en LizardByte Sunshine. Es un host de streaming de juegos autoalojado para los clientes Artemis y Moonlight.

- Lenguaje: C++20. Build con CMake + Ninja.
- Interfaz web: Vue 3 + Vite (`src_assets/common/assets/web`).
- Binario: `sunshine`.
- Captura en Linux: `wlgrab` (Wayland, requiere `wlr-export-dmabuf`), `kmsgrab` (KMS, requiere `cap_sys_admin`), `x11grab` y NvFBC.
- Encoders: NVENC (CUDA), VAAPI y software.
- En Windows ya existe un display virtual (driver SudoVDA). Este fork agrega uno para Linux (ver más abajo).

## Regla obligatoria: solo Docker

- **Todo** el desarrollo, los builds y las pruebas se hacen **solo dentro del contenedor Docker `apollo-dev`**.
- **Nada se instala ni se compila en el host.**
- Imagen base: `ubuntu:22.04` (la misma base que usaba el CI de AppImage upstream).

### Layout del contenedor

| Ruta en el contenedor | Qué es |
|---|---|
| `/work/apollo` | Repo de trabajo (git, rama `master`). Siempre se queda en `master`. |
| `/build/apollo` | Árbol de build para el AppImage (dependencias y CUDA 12.9.1, instalados por `scripts/linux_build.sh --step=deps`). |
| `/src` | Repo del host montado en solo lectura. |
| `/out` | Carpeta `bins/` del host. Solo recibe el `.AppImage` final. |

### Crear el contenedor

```bash
docker run -d --name apollo-dev -v <repo>:/src:ro -v <repo>/bins:/out ubuntu:22.04 sleep infinity
```

## Build y AppImage

Dentro del contenedor, desde `/work/apollo`:

```bash
bash ./scripts/linux_build.sh --step=deps|cmake|validation|build --appimage-build --skip-cleanup --skip-package --ubuntu-test-repo --sudo-off --publisher-name= --publisher-website= --publisher-issue-url=
```

Empaquetado del AppImage:

```bash
DESTDIR=AppDir ninja install
```

Después:

- Copiar `packaging/linux/AppImage/AppRun` al AppDir.
- Ejecutar linuxdeploy con `--plugin gtk`, con `DEPLOY_GTK_VERSION=3` y `APPIMAGE_EXTRACT_AND_RUN=1`.
- Copiar el icono `apollo.svg` como `sunshine.svg`.
- Usar el archivo de escritorio `dev.lizardbyte.app.Sunshine.desktop`.
- Copiar el resultado a `bins/Apollo-x86_64.AppImage` (en el contenedor, `/out`).

## Flujo de subagentes y clones

Un orquestador define tareas pequeñas y precisas. Los subagentes (Haiku) las implementan.

1. Cada tarea tiene su propia carpeta `.ramas/tarea-<x>`, que es un **clone separado** del repo. La carpeta `.ramas/` está en `.gitignore`.
2. Dentro del clone, el subagente cambia a su rama con `git switch -c tarea/<x>` y trabaja y commitea **solo** ahí.
3. Los subagentes **nunca** tocan `/work/apollo` directamente, **nunca** cambian la rama de la copia principal (que siempre queda en `master`) y **nunca** hacen merge.
4. El orquestador revisa el reporte y el diff de cada tarea. Después, en `/work/apollo`, trae la rama, hace merge a `master` con `--no-ff`, borra la rama y la carpeta del clone.
5. El orquestador vigila que no queden subagentes colgados o zombis, y los cierra si hace falta.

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
| `virtual_display.{h,cpp}` | Fachada con selección automática: headless si está disponible con captura Wayland, si no conector KMS, si no ninguno. Archivo de estado `$XDG_RUNTIME_DIR/apollo-vdisplay.state` para limpiar tras un crash. |

Otros puntos relacionados:

- La captura acepta un nombre de salida (por ejemplo `HDMI-A-1`) además del índice numérico (wlgrab, kmsgrab, x11grab y `video.cpp`). Un nombre desconocido falla en vez de caer a otra salida, así el sondeo de encoders elige uno que pueda capturar esa GPU.
- Opción de configuración `linux_virtual_display` (activada por defecto): se detecta sola y se usa en cada stream. Se puede desactivar en Configuración > Audio/Video.
- `--install` del AppImage instala el helper en `/usr/local/libexec/apollo/` y una regla de sudoers en `/etc/sudoers.d/apollo-vdisplay`. En NixOS imprime el fragmento de `security.sudo.extraRules`.

## Secretos

- **Nunca** leer ni copiar secretos (`.env`, claves, tokens, credenciales) a la sesión, a archivos o a commits.
- Si un comando o una herramienta bloquea el acceso a un secreto, no lo esquivar por otro camino: informar al usuario.

## Referencias

- `STATUS.md`: estado actual y tablero de tareas.
- `CHANGELOG.md`: cambios por publicar.
- `DOCKER_README.md`: notas del entorno Docker del repo.
