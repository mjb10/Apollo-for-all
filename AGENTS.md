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
- The container `apollo-dev` is kept between versions: do not delete it at the end of a task. It was created again on 2026-12-22, directly from `ubuntu:22.04` (the flattened image `apollo-dev:base` no longer exists). If it is missing, recreate it from scratch (see "Recreate the container from scratch").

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

# 6. Build and AppImage (package needs BUILD_VERSION, also set for cmake and build)
export BUILD_VERSION=<version>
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

The script pins the version and the SHA-256 of everything it downloads (libva 2.24.1, linuxdeploy `1-alpha-20251107-1` and linuxdeploy-plugin-gtk at commit `7a3fbc31`) and checks them before use. A download goes to `<file>.tmp` and is renamed only after the check. To update one of them, change its URL and its hash together.

`package` needs `BUILD_VERSION` (for example `BUILD_VERSION=0.2.5`). Set it also for the `cmake` and `build` steps, because the version goes into the binary at the `cmake` step. `package` stops if `BUILD_VERSION` is empty or if `build/sunshine` points to another version. When publishing, rename the output to `Apollo-Linux-x86_64-<version>.AppImage`.

## macOS build (.dmg)

Apple Silicon (arm64) only. The Command Line Tools are enough, no Xcode needed. Everything is done by `scripts/macos_build.sh`:

```bash
scripts/macos_build.sh cert        # once: creates the local signing certificate
scripts/macos_build.sh env         # micromamba + conda-forge environment + miniupnpc, in .cache/
scripts/macos_build.sh submodules
scripts/macos_build.sh cmake
scripts/macos_build.sh build
scripts/macos_build.sh package     # signed Apollo.app and bins/Apollo-macos-arm64.dmg (needs BUILD_VERSION)
scripts/macos_build.sh all         # the five steps in order (does not include `cert`; needs BUILD_VERSION)
scripts/macos_build.sh test        # builds and runs the tests; accepts a GoogleTest filter
```

`cert` is not part of `all`. It is run once before `package`.

Variables: `APOLLO_CACHE_DIR` (default `<repo>/.cache`), `APOLLO_OUT_DIR` (default `<repo>/bins`) and `APOLLO_SIGN_DIR` (default `~/Library/Application Support/Apollo-for-all/signing`). To build from a clone (for example `.tasks/build-macos`), pass `APOLLO_CACHE_DIR=<main repo>/.cache`, so the environment is reused.

The script pins the version and the SHA-256 of micromamba and miniupnpc and checks them before use, like the Linux one. To update one of them, change its version and its hash together. The conda-forge packages are not pinned.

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

Binaries are not stored in git (`bins/` is in `.gitignore`): the `.dmg` and the AppImage are published in the GitHub releases. Build the `.dmg` from the commit being tagged, with a clean tree and `BRANCH=master BUILD_VERSION=<version> COMMIT=<hash>`, so the version does not come out as `0.0.0` or `.dirty`. Before publishing it, check that it has no personal data. When publishing, rename it with the version: `Apollo-macos-arm64-<version>.dmg`. The `.dmg` has the same version number as the release it belongs to, inside the app too: rebuild it, do not just rename it. Two different `.dmg` files never share a version.

Audio on macOS:

- With an empty `audio_sink`, a global tap is used (`setupSystemTap` in `src/platform/macos/av_audio.mm`); with a name, AVFoundation is used (`setupMicrophone`).
- The code comes from Sunshine (#4209, #6213). Keep it similar, so future fixes can be brought in.
- If the permission is missing, Core Audio gives no error: it delivers silence.
- `APOLLO_PUBLIC_AUDIO_TAP=1` makes the tap visible in Audio MIDI Setup, for debugging.

Screen capture on macOS:

- Uses ScreenCaptureKit (`src/platform/macos/sc_capture.{h,mm}`), adapted from Sunshine (#5511, #6160, #6214). Keep it similar, so future fixes can be brought in.
- `AVCaptureScreenInput` was removed: it needs an OpenGL context, which macOS did not provide for a virtual display with the lid closed, and it does not show the cursor again after an app hides it (LizardByte/Sunshine#3433).
- With a still screen no frames arrive. `capture()` repeats the last one every 16 ms.
- Every wait on macOS has a limit. If the capture fails for 20 s in a row, the stream ends (`capture_retry.h`). A capture must work for 5 s before its earlier failures are forgotten.
- On macOS, capture and encoding run on the same thread (`encode_run_sync` in `src/video.cpp`).
- On macOS, `src/platform/macos/encode_wait.cpp` defines `VTCompressionSessionEncodeFrame`. The linker uses it for the static FFmpeg library, so every frame is encoded before the next one starts, or one waits when the encoder is at its limit. Do not remove it when updating FFmpeg without measuring the delay again.
- Without the Screen Recording permission, Apollo starts with "Unable to find display or encoder during startup" and the client gets error 503. If the app shows as enabled and it still fails, the permission was tied to another signature: `tccutil reset All io.github.apollo-for-all.apollo` and grant it again. Apollo already does this reset by itself when the signature changes (see "Permissions on macOS").

## Permissions on macOS

- When opened, Apollo compares the signature with the one saved in `~/.config/sunshine/macos_permissions`. If it changed (this happens with every new version), it runs `tccutil reset All io.github.apollo-for-all.apollo`, saves the new signature and restarts itself. It does this on every launch, not only when the permission is missing, because macOS would keep accepting a permission granted to a signature without a version. It happens once per signature.
- Then it asks for the Screen Recording permission. When the user grants it, Apollo restarts by itself. A separate process detects this (`--screen-permission-check`), because macOS does not update the answer in a process that already asked. There is only one automatic restart per launch.
- It also asks for Accessibility, if it is missing and the mouse or keyboard are enabled.
- It only acts if the app was opened as an app (`getppid() == 1`), not from a terminal.
- Code: `src/platform/macos/permissions.{h,mm}`.

## Damaged control messages on macOS

- A control message that cannot be verified ("Failed to verify tag") is dropped and noted in the log, instead of ending the stream. An incomplete message is handled the same way. The stream is only cut if 20 fail in a row (`control_errors.h`, and `src/stream.cpp` inside `#ifdef __APPLE__`).
- It is not known why they arrive damaged. On Linux and Windows nothing changes.

## Keyboard on macOS

- Each key creates its own event (`create_key_event` in `src/platform/macos/key_event.h`). Do not reuse an event: it keeps the key code of the previous key, and apps take the release of Shift after Enter as another Enter.
- Mouse events carry the modifiers that are held (`kb_flags`). Without them, Shift+click and Command+click act as plain clicks.
- The Windows keys (`0x5B`, `0x5C`) are Command. Moonlight sends them only with "Capture system keyboard shortcuts" on.
- Tests: `KeyEventTest` (4). They never call `CGEventPost`: it would type on the computer that runs them.

## HDR on macOS

- When HDR is used: the client asks for it (`dynamicRange`), macOS is 15 or later, and the display being streamed supports HDR (its `maximumPotentialExtendedDynamicRangeColorComponentValue` is greater than 1). If this is not met, the stream stays in SDR. The display of a MacBook Pro with an XDR display supports it.
- Capture: ScreenCaptureKit with `captureDynamicRange = SCCaptureDynamicRangeHDRCanonicalDisplay` and color space `kCGColorSpaceITUR_2100_PQ` (`hdr` property of `SCCapture`). If macOS rejects HDR, the capture goes back to SDR by itself. Apollo then opens the display again as SDR, so the encoder and the client leave HDR too, until the stream ends.
- Conversion: if the frame is not 10-bit 4:2:0 with BT.2020 primaries, PQ transfer and BT.2020 matrix, `hdr::converter_t` converts it on the GPU with `VTPixelTransferSession`. If the conversion fails, the original frame is sent. The log shows once which format macOS delivers ("HDR capture delivers ...").
- Metadata (`get_hdr_metadata`): BT.2020 primaries and D65 white, as on Windows; maximum brightness 1000 nits, minimum 0.005 nits and 1000 nits full-screen. The content values (MaxCLL and MaxFALL) are set to 0.
- FFmpeg (`hevc_videotoolbox`) does not write the mastering display or content light level metadata into the video; the client receives them anyway through the control channel.
- Virtual display: if the client asks for HDR, it is created with `transferFunction` = 1 in `CGVirtualDisplayMode` (undocumented initializer `initWithWidth:height:refreshRate:transferFunction:`, `detail::transfer_function`). With that value the display has HDR headroom (EDR 5.0, tested on 2026-12-20 on macOS 15.8.3). With 0, 2, 3 or 4 it stays in SDR (EDR 1.0). The color space is still sRGB. If macOS does not have that initializer, it is created in SDR. Each new stream creates the display again, with the HDR that client asked for. The log says `HDR yes` or `HDR no` on the line of the created display. Tested on 2026-12-20 in a real stream, with the lid open and closed.
- Code: `src/platform/macos/hdr.{h,mm}`, the `hdr` property of `SCCapture` and `is_hdr()`/`get_hdr_metadata()` in `display.mm`.
- Tests: `HdrTest` (9), only functions that do not depend on the display. Tested on 2026-12-20 in a real stream, with the lid open and closed.
- A darker desktop in HDR: this is normal, it is not an Apollo bug. SDR content goes to a fixed white level, below the maximum of the client's display (on Windows it is the same). Brightness is adjusted on the client's display.
- The HDR request is read when the app starts. If a session is resumed, the virtual display stays as it was. To change HDR, close the app in Moonlight and open it again. With the lid closed, quitting the app lets the Mac sleep: open the lid first.

## Subagent and clone workflow

An orchestrator defines small, precise tasks. The subagents (Haiku) implement them.

1. Each task has its own folder `.tasks/<x>`, which is a **separate clone** of the repo. The `.tasks/` folder is in `.gitignore`.
2. Inside the clone, the subagent switches to its branch with `git switch -c task/<x>` and works and commits **only** there.
3. Subagents **never** touch `/work/apollo` directly, **never** change the branch of the main copy (which always stays on `master`) and **never** merge.
4. The orchestrator reviews each task's report and diff. Then, in `/work/apollo`, it fetches the branch, merges into `master` with `--no-ff`, deletes the branch and the clone folder.
5. The orchestrator watches that no subagents are left hung or zombie, and closes them if needed.
6. Subagents **never** disable or bypass git hooks (`core.hooksPath`, `--no-verify`). If a hook blocks something, they stop and report it.

```bash
git clone /work/apollo .tasks/<x>
git -C .tasks/<x> switch -c task/<x>
# the subagent works and commits inside .tasks/<x>
cd /work/apollo
git fetch .tasks/<x> task/<x>:task/<x>
git merge --no-ff task/<x>
git branch -d task/<x>
rm -rf .tasks/<x>
```

## Code rules

- **Each operating system, independent**: a change for one system does not alter what the others compile. It goes in `src/platform/<system>/` and in its CMake file. If shared code must be touched, it goes inside an `#ifdef` for that system. To check it: `unifdef -U__APPLE__ <file>` (or the corresponding macro) must give the same result before and after the change. The web UI is shared by all three systems: anything for one system goes behind a platform condition (`platform === 'macos'`).
- C++20, 2-space indentation. The style is in `.clang-format` (at the root of the repo).
- Builds use `-DBUILD_WERROR=ON`: warnings are errors.
- **New configuration option**: it must be added consistently in all of these places:
  1. `src/config.h`
  2. `src/config.cpp` (struct field, positional initializer and parser)
  3. `src_assets/common/assets/web/config.html`
  4. The `.vue` file of the corresponding tab
  5. `docs/configuration.md`
  6. Locale `en.json`

  `tests/integration/test_config_consistency.cpp` checks this consistency. The options must be in the same order in `config.html` and in `docs/configuration.md`.
- Unit tests: GoogleTest, in `tests/unit`. They are detected automatically.
- Linux-only tests are wrapped in `#ifdef __linux__`.

## Virtual display on Linux

Code in `src/platform/linux/virtual_display/`:

| File | Function |
|---|---|
| `edid.{h,cpp}` | Generates an EDID 1.4 (CVT-RB v2 timings) with the client's exact resolution and refresh rate, as long as the pixel clock fits in 655.35 MHz. Above that (for example 3840x2160 at 120 Hz) the refresh rate is lowered until it fits, and Apollo logs a warning. The serial comes from the client's identity, so each client is "the same monitor" and the desktop remembers its layout. Validated with `edid-decode` (conformance PASS). |
| `kms_connector.{h,cpp}` | Picks a free connector (priority HDMI > DVI > DP > VGA; skips eDP/LVDS and the NVIDIA proprietary driver). Writes the EDID to debugfs `edid_override` and forces the connector with sysfs `status`. |
| `packaging/linux/virtual-display/apollo-vdisplay-helper` | Bash helper that runs as root through `sudo -n`. `attach` refuses the connectors that `kms_connector.cpp` skips: internal or special types, and a connector with a monitor in use. A change to it reaches a computer only when the AppImage is installed again with `--install`. |
| `compositor.{h,cpp}` | Detects the desktop (sway, Hyprland, niri, KDE, GNOME, X11). Creates native headless outputs on sway and Hyprland, and enables the output with the correct mode on niri, sway, Hyprland, KDE and X11 (xrandr). |
| `virtual_display.{h,cpp}` | Facade with automatic selection: headless if available with Wayland capture, otherwise KMS connector, otherwise none. State file for cleanup after a crash: `$XDG_RUNTIME_DIR/apollo-vdisplay.state` if that directory is private; otherwise, `~/.config/sunshine/apollo-vdisplay.state`. |

Other related points:

- Capture accepts an output name (for example `HDMI-A-1`) besides the numeric index (wlgrab, kmsgrab, x11grab and `video.cpp`; the rule is `platf::is_output_name` in `src/platform/linux/misc.h`). An unknown name fails instead of falling back to another output, so the encoder probe picks one that can capture that GPU.
- If the display cannot be opened again for 20 s during a stream, the stream ends instead of leaving the client with a frozen image, like on macOS (`reinit_deadline` in `src/video.cpp`, inside `#ifdef __linux__`).
- Video delay: the FFmpeg options of NVENC (`delay=0`, `surfaces=1`, `zerolatency=1`) and VAAPI (`async_depth=1`) in `src/video.cpp` make the packet of each frame come out in the same call that sends it. Do not raise them without measuring again: one frame waiting in VAAPI only doubled the delay (see "Video delay on Linux" in `STATUS.md`).
- Configuration option `linux_virtual_display` (on by default): it is detected automatically and used on each stream. It can be turned off in Settings > Audio/Video.
- The AppImage `--install` installs the helper in `/usr/local/libexec/apollo/` and a sudoers rule in `/etc/sudoers.d/apollo-vdisplay`. On NixOS it prints the `security.sudo.extraRules` snippet.

## Virtual display on macOS

Code in `src/platform/macos/virtual_display/` (`follow`, `unfollow`, `set_client_connected`, `refresh`, `active_display`, `check`). Used by `src/process.cpp` inside `#ifdef __APPLE__` and `src/platform/macos/input.cpp`.

- Decision rule in `detail::wants_virtual`: with the lid open, the virtual display is never created. With the lid closed, only if there is no other monitor. On a Mac without a lid, only if there is no monitor at all.
- Replacement display: with the Mac awake, the lid closed and no display on, macOS shows an unnamed display (empty `NSScreen.localizedName`) that shows no image. It does not count as a monitor (`display_info_t::unnamed`). A display that `NSScreen` does not know yet does count, because it may be a monitor just plugged in. When a client connects with the lid closed, Apollo turns the displays on (`power::wake_display()`).
- A dedicated thread decides this, not the stream. That way the real desktop comes back even if the stream hangs.
- At least 10 s pass between two attempts to create it (`create_retry`), unless Apollo itself removed it. Otherwise, a display that macOS removes right away would be created in a loop.
- `active_display()` is published when the display is connected and has its mode. Capture waits up to 3 s for ScreenCaptureKit to offer it.
- macOS updates a process's display list only if its main thread handles AppKit events. Otherwise, the second virtual display does not appear in `CGGetOnlineDisplayList`, even though other processes see it. That is why `mainThreadLoop` always calls `platf::ui::process_events()`, and a test program must do the same.
- The order when removing it matters: first remove the display, then release the no-sleep request.
- `src/platform/macos/power.{h,mm}` handles the lid and sleep, and the guardian process (`--lid-guardian`) restores normal sleep if Apollo crashes.
- The kernel no-sleep request is not reflected in `AppleClamshellCausesSleep`. So it is only checked by closing the lid.
- `package` rewrites the build environment path in the dylibs (`relocate_dylibs`).
- Uses the private class `CGVirtualDisplay`, loaded by `NSClassFromString`. Any failure is logged and the configured display is kept.
- `vendorID` and `serialNum` cannot be 0. The serial comes from the client's identity, as on Linux.
- Layout changes use `kCGConfigureForAppOnly`, so macOS undoes them if Apollo exits.
- The display belongs to the process, so no state file is needed.
- Unit tests cover only the pure functions, because creating a display changes the desktop of whoever runs them.
- After applying a mode it must be verified: macOS may pick another one (with 3840x2160 non-Retina it picked 1920x1080). So `create_locked` checks the pixels and, if they do not match, picks the mode explicitly.
- `CGDisplayIsOnline` returns -1, not 0, for an ID that does not exist. To know whether a display is still there, check `CGGetOnlineDisplayList`.
- For real tests with a standalone app that needs the Screen Recording permission, put it in `.cache/` and not in `/tmp`: macOS does not recognize apps in temporary folders and System Settings cannot save the permission for them. These test apps are signed ad-hoc: rebuilding them changes the signature, and the permission must be granted again.
- Tests with a standalone app opened with `open` cannot write to files created earlier from the terminal: delete them first.
- Startup check (`check`, called from `src/main.cpp`): creates the test display only if the macOS build version changed from the one saved in `~/.config/sunshine/macos_vdisplay_check` (deleting that file forces the test). The status reaches the web UI in `macosVdisplayStatus` of `/api/config`, and `config.html` deletes it before saving. A failure to create the display, in the test or in a stream, deletes that file, and the next launch tests again.
- Administrator permission: with the lid closed and no charger, `powerd` clears the kernel flag used by `prevent_lid_sleep` when the charger is unplugged, and the Mac sleeps right away. Without privileges there is no way to avoid it. So `power::block_sleep` uses `pmset -a disablesleep`, which requires the administrator permission from `src/platform/macos/lid_permission.{h,mm}`.
- The password is requested by the macOS window, only once; Apollo does not see it. It installs `/etc/sudoers.d/apollo-lid-<uid>`, which lets only `/usr/bin/pmset -a disablesleep 1` and `... 0` run without a password.
- `disablesleep` is only turned on with a stream in use and the lid closed, or with the charger and the lid closed (`macos_stay_awake_on_charger`), and never with battery at 5% or less. Since it stays in the system even after a reboot, `~/.config/sunshine/macos_sleep_blocked` is created first. It is deleted at the end of the stream, when the lid is opened, by the guardian process and at the next Apollo launch.
- Never run the binary with `--lid-permission` (it opens the password window) or call `block_sleep` in automated tests.
- `powerd` clears the kernel flag when the charger is plugged in and unplugged, so it is renewed on every pass (250 ms). If the Mac is only partly awake (`power::fully_awake()` returns false), a virtual display created in that state never shows an image: wake the Mac and create it again.
- HDR: `transferFunction` = 1 on the mode gives HDR headroom (EDR 5.0, tested on 2026-12-20 on macOS 15.8.3). It is an undocumented property: it may change with a macOS update.
- **With the charger**: with the charger plugged in and Apollo open, the Mac does not sleep, even with the lid closed and no stream; the displays turn off anyway. On battery, closing the lid puts it to sleep as usual. A dedicated thread (`src/platform/macos/standby.{h,mm}`) checks the charger every 250 ms (`power::on_charger`) and calls `power::stay_awake_on_charger`. In `power.mm` this request is combined with the stream's: the Mac stays awake if either one asks. It uses the kernel flag, `pmset -a disablesleep` with the lid closed, and a `PreventUserIdleSystemSleep` assertion for idleness with the lid open. Option `macos_stay_awake_on_charger`, on by default.

## Secrets

- **Never** read or copy secrets (`.env`, keys, tokens, credentials) into the session, into files or into commits.
- If a command or a tool blocks access to a secret, do not get around it by another route: inform the user.
- Before a push, check that the new commits have no personal data (user name, paths `/Users/...` or `/home/...`, email, IP) in the files, the messages, the author or the binaries. When merging, the whole history of the branch comes in, not only the final state.
- Commit author: use GitHub's `noreply` address, not a personal email.

## References

- `STATUS.md`: current status and task board.
- `CHANGELOG.md`: changes to be published.
- `DOCKER_README.md`: notes about the repo's Docker environment.
