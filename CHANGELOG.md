# Changelog

Format based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [0.2.6] - Unreleased

### Fixed

- macOS: less delay in the video, with the same frames per second. Each frame is sent as soon as it is encoded. Before, up to 6 frames stayed inside the encoder during the whole stream. When the encoder cannot keep up (for example, at 1440p and 144 fps), one frame waits in it. Measured on an M4 Pro with HEVC: from 15 to 6 ms at 1080p and 144 fps, and from 22 or more to 12 ms at 1440p and 144 fps with HDR. See "Video delay" in `STATUS.md`.
- The log no longer says "Encoder did not produce IDR frame when requested!" when the encoder did produce it.

## [0.2.5] - 2026-12-22

### Changed

- Linux: `scripts/apollo-dev-build.sh package` needs `BUILD_VERSION` and a binary built with that version. Before, without it, it built a 0.0.0 AppImage with no warning.

### Fixed

- Linux: if the display cannot be opened again for 20 s during a stream (for example, because the virtual display was disconnected), the stream ends, as on macOS. Before, Apollo retried forever and the client kept a frozen image.
- macOS: releasing Shift, Control, Option or Command no longer repeats the key pressed before it. The most common case: after Shift+Enter, an extra Enter ran when Shift was released.
- macOS: the Windows key of the client works as a full Command key. Moonlight must be set to send it: see "For MacOS" in the README.
- macOS: Shift+click, Command+click and the other combinations of a modifier and a click work.
- Windows: the display mode remapping entries that depend on the client FPS work again. Before, they never matched.
- Web UI: the manual resolution, the manual refresh rate and the random MAC address of the virtual controller show their names. Before, they showed an internal key.
- Tests: the 33 tests inherited from Sunshine that always failed now pass, on macOS and on Linux. The mouse test was removed. On macOS, the tests that need the Screen Recording permission are skipped when it is missing.
- Documentation: `docs/configuration.md` describes 17 Apollo options that were missing.

## [0.2.4] - 2026-12-22

### Changed

- All project files are now in English: code, comments and documentation. Subagent clones moved from `.ramas/` to `.tasks/`.
- Linux: the build script (`scripts/apollo-dev-build.sh`) pins the version and the SHA-256 of what it downloads (libva, linuxdeploy and its gtk plugin) and checks them before use. A download that was cut off is no longer reused. The AppImage version is set with `BUILD_VERSION`.
- macOS: the build script (`scripts/macos_build.sh`) pins the version and the SHA-256 of micromamba and miniupnpc and checks them before use. A download that was cut off is no longer reused.
- macOS: `scripts/macos_build.sh package` and `all` need `BUILD_VERSION`. Before, without it, they built a 0.0.0 `.dmg` with no warning.

### Fixed

- Linux: when a client asks for a mode that an EDID cannot describe (a pixel clock above 655.35 MHz, for example 3840x2160 at 120 Hz), Apollo logs a warning. The virtual display still gets a lower refresh rate.
- Linux: the virtual display helper, which runs as root, refuses internal or special connectors (eDP, LVDS, DSI and others) and connectors with a monitor in use. Before, only Apollo checked this, so any program of the user could change the EDID of a real monitor. To get this fix, install the new AppImage again with `--install`.
- Tests: the pairing test checks again that the paired client is saved with the certificate it sent.
- macOS: if macOS rejects HDR, the stream switches to SDR completely. Before, the client still received it as HDR, with wrong colors and brightness.
- macOS: if macOS removes the virtual display right after it is created, Apollo waits 10 s before creating it again. Before, it tried four times per second and the desktop rearranged itself in a loop.
- macOS: if the capture keeps failing for 20 s, the stream ends even if a frame arrives now and then. Before, a single frame restarted the count and the client was left with a frozen image.
- macOS: if the audio conversion fails, the client gets silence instead of loud noise.
- macOS: memory errors when streaming from a microphone (`audio_sink` set), which could crash Apollo and leaked memory on every stream.
- macOS: Apollo no longer restarts by itself when it was started from a terminal and the Screen Recording permission is granted.
- macOS: the web UI always shows the real status of the virtual display, even if the config file holds another value.

### Notes

- The macOS changes were made after the `v0.2.4` tag. The macOS `.dmg` of this version is built from commit `c5b92231`.

## [0.2.3] - 2026-12-21

### Added

- `docs/audit-2026-12-21.md`: audit of the fork's own code, with 19 findings ranked by importance.

### Changed

- `bins/` is no longer stored in git. The Linux AppImage and the macOS `.dmg` are downloaded from the GitHub releases.

### Fixed

- Linux and macOS: a command that Apollo launches (the virtual display helper, `swaymsg`, `xrandr` or `sudo pmset`) was sometimes reported as failed even though it had worked, because another part of Apollo collected its result first. On macOS, this could let the Mac sleep with the lid closed during a stream.
- Linux: if the virtual display cannot be disconnected when the stream ends, Apollo retries on the next start. Before, it stayed connected and nothing retried it.
- Linux: the virtual display helper, which runs as root with `sudo`, no longer looks up `bash` in the PATH of the caller. With a `sudo` that has no `secure_path`, a user program could get root without a password.

## [0.2.2] - 2026-12-21

### Changed

- macOS: each version has its own signature (the designated requirement includes the version). After updating, Apollo deletes the permissions of the previous version and macOS asks for them again.
- macOS: with the charger connected, the Mac does not sleep even when the lid is closed, so a client can connect at any time (option `macos_stay_awake_on_charger`, enabled by default). On battery, closing the lid puts it to sleep as usual.

### Fixed

- macOS: when a client connected with the lid closed after a while with no clients, the stream could show a black screen until the lid was opened and closed again. Apollo counted an unnamed replacement display, which macOS shows when no display is on, as a monitor.

### Notes

- Version 0.2.1 was not published: it was a test version.

## [0.2.0] - 2026-12-20

### Added

- macOS: HDR streaming (HEVC Main10, BT.2100 PQ) when the client asks for it and the streamed display supports HDR. Requires macOS 15 or later. With the lid closed, the virtual display is also created with HDR if the client asks for it.

### Notes

- HDR: the desktop and SDR apps look darker than in SDR. This is normal: SDR content goes to a fixed white level, below the maximum of the client's display. Brightness is adjusted on the client's display.
- HDR: to change HDR, close the app in Moonlight and open it again (with the lid open).

## [0.1.1] - 2026-12-20

### Fixed

- macOS: if the lid was closed right after connecting or disconnecting the charger, the Mac started to sleep, the virtual display showed no image, and the stream was cut.

## [0.1.0] - 2026-12-20

### Added

- Virtual display for Linux: an output is created with the client's resolution and refresh rate, with a custom-generated EDID.
- Configuration option `linux_virtual_display` (enabled by default), editable in Configuration > Audio/Video.
- Helper `apollo-vdisplay-helper` and the `--install` option of the AppImage, which installs the helper in `/usr/local/libexec/apollo/` and the sudoers rule `/etc/sudoers.d/apollo-vdisplay` (on NixOS it prints the `security.sudo.extraRules` snippet).
- Capture by output name (for example `HDMI-A-1`) in wlgrab, kmsgrab, x11grab and `video.cpp`.
- Script `scripts/apollo-dev-build.sh` (build, tests and AppImage packaging inside the container).
- AppImage build inside a Docker container (`apollo-dev`, image `apollo-dev:base`, started with `--init`; the original base was `ubuntu:22.04`).
- macOS (Apple Silicon) build and `.dmg`: `scripts/macos_build.sh` (modes `cert`, `env`, `submodules`, `cmake`, `build`, `package` and `all`). Dependencies go in a conda-forge environment inside `.cache/` (miniupnpc is built from source), and nothing is installed outside the repo.
- `Apollo-macos-arm64.dmg`, in the GitHub releases: `Apollo.app` signed with a local certificate, and its dylibs inside the bundle. Installed in `/Applications`.
- macOS: `scripts/macos_build.sh cert` creates a local signing certificate, so macOS permissions are kept across versions.
- macOS: system audio capture without a driver, with Core Audio process taps (macOS 14.2 or later). Used when `audio_sink` is empty. Ported from LizardByte/Sunshine#4209 and #6213.
- `scripts/macos_build.sh test [filter]`: builds and runs the tests on macOS.
- macOS: virtual display with the client's resolution and refresh rate, without a driver (option `macos_virtual_display`, enabled by default). It is only created when there is no real display to stream (lid closed and no other monitor). With the lid open, the real desktop is streamed, and Apollo switches only if the lid is opened or closed during the stream.
- macOS: at startup, Apollo checks that the virtual display still works, and warns in the web interface if a macOS update broke it.
- macOS: on launch, Apollo asks for each permission and restarts itself when the Screen Recording permission is granted. If the signature changed, it deletes the old signature's permissions once.
- macOS: administrator permission, requested once, so the Mac does not sleep with the lid closed when the charger is unplugged during a stream.

### Changed

- Capture fails if the output name does not exist, instead of falling back to another output. This way the encoder probe picks one that can capture that GPU.
- `.ramas/` is ignored by `.gitignore`.
- `MACOS_LINK_DIRECTORIES` (in `cmake/compile_definitions/macos.cmake`) can be overridden from the command line, so Homebrew or MacPorts libraries are not picked up.
- `.cache/` is ignored by `.gitignore`.
- macOS: the queue between audio capture and the encoder goes from 30 to 50 packets, so a capture delay does not drop audio. Linux and Windows are unchanged.
- macOS: the home page no longer looks for or offers new versions of the original Apollo, which have no macOS build.
- macOS: screen capture uses ScreenCaptureKit instead of AVFoundation. Adapted from LizardByte/Sunshine#5511, #6160 and #6214.

### Fixed

- Use-after-free in pairing (`nvhttp::clientpairingsecret`): the session was deleted from `map_id_sess` while still in use.
- Virtual display state file hardened: private location, no symlinks and validated entries.
- libva is built with the X11 backend, so the AppImage links.
- The AppImage `.DirIcon` is now a 256x256 PNG.
- Pairing and EDID tests fixed.
- macOS: `misc.mm` uses `boost::process::v1` (Boost 1.89), and `input.cpp` no longer uses a variable-length array.
- macOS: the unused-variable and unused-capture warnings that only clang gives in shared code no longer stop the build (adjusted in `cmake/compile_definitions/macos.cmake`).
- macOS: the display list no longer brings down the process if a display appears that has no name yet.
- macOS: when the lid was closed during a stream, the virtual display was created but could not be captured, and the connection was cut. Capture no longer depends on OpenGL. Confirmed with the real lid on 2026-12-20.
- macOS: the cursor could disappear from the stream even though it was visible on the Mac.
- macOS: if macOS delivered no frames, capture waited forever and Apollo got stuck. Now it retries and, if nothing comes, reports an error.
- macOS: Apollo no longer asks for permission to read the Desktop, because it does not look for files in the build folder.
- macOS: the second virtual display in one run could fail to appear if the menu bar icon was disabled. Apollo now always handles macOS events.
- macOS: the mouse kept pointing at the startup display even when it was no longer connected. Now it follows the display being streamed.
- macOS: the Mac went to sleep when the charger was unplugged with the lid closed during a stream.
- macOS: a control message that could not be verified cut the stream. Now it is discarded, and the stream is only cut if 20 in a row fail.
