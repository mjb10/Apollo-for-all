# STATUS.md

Cutoff date: **2026-12-22**

## macOS (.dmg), 2026-12-20

Developed on branch `dev/macos-dmg` and merged into `master`. Isolated arm64 macOS build: `scripts/macos_build.sh`, with the dependencies in `.cache/` (see `AGENTS.md`, "macOS build (.dmg)").

- **Build**: OK, with `-DBUILD_WERROR=ON`, on macOS 15.8 (Apple Silicon) with the Command Line Tools.
- **Package**: `Apollo-macos-arm64-<version>.dmg`, published in the GitHub releases (about 29 MB; the app is 64 MB). Signed with the local certificate (`codesign --verify --deep --strict` OK), valid `Info.plist`, no LC_RPATH, and all dylibs inside `Contents/Frameworks`. Requires macOS 15.8 or later (the version of the build machine). Checked with two different app versions, before adding the version to the signature requirement: both met the same requirement. With the per-version signature, each one has its own requirement (see "Per-version signature"). Still need to confirm that macOS asks for the permissions again when the next version is installed.
- **System audio**: works without a driver. Tested on 2026-12-20 on this Mac (macOS 15.8.3, output at 44.1 kHz) with a test app that uses the same `av_audio.mm`: it captured a 440 Hz tone in 2, 6 and 8 channels at 48 kHz, without losses, and silence when the tone stopped. Still need to test it on a real stream.
- **Virtual display**: tested on 2026-12-20 on the same Mac (macOS 15.8.3, M4 Pro) with a test app that uses the same `virtual_display.mm` and the previous capture (AVFoundation, `av_video.m`). Displays were created at 1920x1080@60, 2560x1440@120, 2340x1080@90, 3840x2160@60 (Retina) and 2732x2048@120 (Retina), all with the exact pixels and refresh rate. Creating took between 0.2 and 0.6 s and removing between 0.1 and 0.3 s; after removing it, the display layout is the same as the initial one. Capture gave 60 frames per second at 1920x1080 and at 3840x2160 (5 s each), with a maximum gap between frames of 40 ms and 24 ms. Still need to test capture above 60 Hz, and the mouse and keyboard on the virtual display.
- **Lid and real desktop**: the virtual display only exists with the lid closed and with no other monitor. Tested on 2026-12-20 with a program that uses the same `virtual_display.mm` and simulates the lid: with the lid open it is never created; when closed, the virtual one is ready to capture in 0.3 to 0.5 s; when opened, the real desktop comes back in 0.5 to 0.8 s, also with the stream stuck, with the client disconnected, with Apollo not responding, and after three cycles in a row. If the process dies, macOS removes the virtual display. Checked each time from another process. With the real lid, the Mac stayed awake when closed and the virtual display was seen in the stream. Not tested: unplugging the charger with the lid closed and an external monitor.
- **Startup check**: tested on 2026-12-20 with a test app that uses the same `virtual_display.mm`. The first time it takes 0.16 s, creates a single 1280x720 display and does not change the main one; later runs create nothing. With a simulated update it tests again; with a simulated failure it reports `failed`, deletes the file and recovers when the failure goes away; if the function is missing it reports `unavailable`. In the web UI, the `failed` and `unavailable` notices appear on the home page and in Audio/Video, `ready` only in Audio/Video, and nothing appears with `unknown`, on Linux or Windows. Not tested: full Apollo starting with the check (the app was not installed) and a real macOS update.
- **New version notice**: on macOS the home page does not query GitHub or offer versions of the original Apollo, and the option to report pre-release versions is not shown. Checked with the compiled web files and a test server; on Linux and Windows it stays the same.
- **Permissions**: the automatic reset was tested on 2026-12-20 with a separate app that uses the same `permissions.mm` (four cases: first time, no changes, new signature and opened from a terminal). It only touched its own permissions. The administrator window worked in the real app. Not tested: the automatic restart when the permission is granted.
- **macOS tests** (2026-12-22, commit `2e295f19`): none fail. The 102 macOS tests pass, and so do 229 of the rest and 22 audio tests that need no hardware. The 6 in `AudioTest` and `EncoderTest` are skipped, because the test program does not have the Screen Recording permission. The tests in `AVAudioTest` that need audio hardware were not run.
- **Smoke test**: `--help` works.
- **Real test**: on 2026-12-20 the user installed the app and used it with Moonlight on Linux. With the lid open it worked: real desktop image, system audio, mouse and keyboard. When the lid was closed, the virtual display was created and the Mac stayed awake, but capture failed for 8 s (`CGLChoosePixelFormat() returned NULL`) and the connection dropped; when opened, the real desktop came back fine. After reconnecting, the cursor was not visible in the stream. This `.dmg` changes the capture to fix both things; confirming the cursor is still pending. With the new capture, the virtual display with the lid closed worked. There were two drops: one when unplugging the charger (the Mac went to sleep) and another at 3 minutes, due to a damaged control message. Both are fixed. With the fix, a stream lasted more than 10 minutes with the lid closed and the sleep block active. Still need to confirm it holds when the charger is unplugged.

| Task | Branch | Status | Notes |
|---|---|---|---|
| D1. Build script and `.dmg` | `tarea/d1` | Merged into `dev/macos-dmg` | `scripts/macos_build.sh`, `MACOS_LINK_DIRECTORIES` configurable and `.cache/` in `.gitignore`. |
| D2. cmake<4, clean PATH, no ICU | `tarea/d2` | Merged into `dev/macos-dmg` | Boost 1.89 does not configure with CMake 4.x. |
| D3. zlib and pinned OpenSSL | `tarea/d3` | Merged into `dev/macos-dmg` | Simple-Web-Server forced the Homebrew OpenSSL. |
| F1. `boost::process::v1` and no VLA | `tarea/f1` | Merged into `dev/macos-dmg` | `misc.mm` and `input.cpp`. |
| F2. clang warnings | `tarea/f2` | Merged into `dev/macos-dmg` | Left visible without stopping the build, in `cmake/compile_definitions/macos.cmake`. Shared code stays as in master. |
| D4. Real binary inside the app | `tarea/d4` | Merged into `dev/macos-dmg` | The install leaves a symlink to `sunshine-<version>`. |
| D5. Minimum macOS version | `tarea/d5` | Merged into `dev/macos-dmg` | `LSMinimumSystemVersion` comes from `CMAKE_OSX_DEPLOYMENT_TARGET`. |
| Documentation | `tarea/doc-a`, `tarea/doc-b`, `tarea/doc-c` | Merged into `dev/macos-dmg` | README, `AGENTS.md`, `CHANGELOG.md` and `STATUS.md`. |
| A1-A3. System audio | `tarea/a1`, `tarea/a2`, `tarea/a3` | Merged into `dev/macos-dmg` | Core Audio process taps, ported from LizardByte/Sunshine#4209 and #6213. |
| I1. Independent changes per system | `tarea/i1` | Merged into `dev/macos-dmg` | macOS changes in shared code go inside `#ifdef __APPLE__`. |
| V1-V4. Virtual display | `tarea/v1`, `tarea/v2`, `tarea/v3`, `tarea/v4` | Merged into `dev/macos-dmg` | `CGVirtualDisplay` (private API), capture and mouse, connection to the stream, `macos_virtual_display` option and documentation. |
| W1-W2. Virtual display check | `tarea/w1`, `tarea/w2` | Merged into `dev/macos-dmg` | `check` at startup, status in `/api/config` and notice in the web UI. |
| X1. New version notice | `tarea/x1` | Merged into `dev/macos-dmg` | The home page does not offer the original Apollo's versions on macOS. |
| L1. Lid and sleep | `tarea/l1` | Merged into `dev/macos-dmg` | `power.{h,mm}`: lid state, no sleep with a client connected, and guardian process. |
| F1b. Display according to the lid | `tarea/f1` | Merged into `dev/macos-dmg` | A separate thread creates and removes the virtual display. |
| C1. Capture with time limit | `tarea/c1` | Merged into `dev/macos-dmg` | Retries, switches display during the stream and never waits forever. |
| I1b. Mouse | `tarea/i1` | Merged into `dev/macos-dmg` | Follows the display being streamed. |
| M1. macOS events | `tarea/m1` | Merged into `dev/macos-dmg` | The main thread always handles them; without that, the process stops seeing new displays. |
| P1. Package paths | `tarea/p1` | Merged into `dev/macos-dmg` | Libraries no longer look for files in the build folder. |
| K1. Signing certificate | `tarea/k1` | Merged into `dev/macos-dmg` | `cert` mode and stable signature, so permissions persist across versions. |
| SC1. ScreenCaptureKit module | `tarea/sc1` | Merged into `dev/macos-dmg` | Adapted from Sunshine, with time limits. |
| SC2. New capture | `tarea/sc2` | Merged into `dev/macos-dmg` | `display.mm` uses ScreenCaptureKit and `av_video` is removed. |
| PM1. Permissions on open | `tarea/pm1` | Merged into `dev/macos-dmg` | Renews permissions when the signature changes and restarts when the screen permission is granted. |
| ST1. Damaged message | `tarea/st1` | Merged into `dev/macos-dmg` | The message is discarded; the stream is cut only after 20 in a row. |
| LP1. Administrator permission | `tarea/lp1` | Merged into `dev/macos-dmg` | Asks once for the password for `pmset disablesleep`. |
| LP2. No sleep without charger | `tarea/lp2` | Merged into `dev/macos-dmg` | With the lid closed, the Mac stays awake when the charger is unplugged. |
| FX1. Lid close after plugging the charger | `tarea/fx1` | Merged into master. Manual test still pending (pending 5) | The kernel flag is renewed on every pass, and the display is recreated if the Mac is left half awake. |
| H1. HDR functions | `tarea/h1` | Merged into master | `src/platform/macos/hdr.{h,mm}`: HDR display, metadata and conversion to BT.2100 PQ. |
| H2. HDR capture | `tarea/h2` | Merged into master | ScreenCaptureKit asks for HDR and goes back to SDR if macOS refuses it. |
| H3. HDR in display.mm | `tarea/h3` | Merged into master | `display.mm` decides whether the stream goes HDR and gives the metadata to the client. |
| H4. HDR virtual display test | no branch, program in `.cache/pruebas/vd-hdr` | Run on 2026-12-20: `transferFunction` = 1 gives HDR (EDR 5.0) | Test program in `.cache/pruebas/vd-hdr`. |
| H5. HDR documentation | `tarea/h5` | Merged into master | `AGENTS.md`, `CHANGELOG.md`, `STATUS.md` and `README.md`. |
| H7. HDR virtual display | `tarea/h7` | Merged into master | With HDR requested, the virtual display is created with `transferFunction` = 1. |
| H8. HDR virtual display documentation | `tarea/h8` | Merged into master | `AGENTS.md`, `CHANGELOG.md`, `STATUS.md` and `README.md`. |
| H9. Version 0.2.0 documentation | `tarea/h9` | Merged into master | Real test, notes and the `.dmg` name with the version. |
| N1. Unnamed display and wake on connect | `tarea/n1` | Merged into master | The unnamed replacement display does not count as a monitor; displays wake when a client connects with the lid closed. |
| N2. Black screen documentation | `tarea/n2` | Merged into master | `AGENTS.md`, `STATUS.md` and `CHANGELOG.md`. |
| F1. Version signature | `tarea/f1` | Merged into master | `scripts/macos_build.sh` adds the version to the designated requirement. |
| F2. Permissions cleared on each new signature | `tarea/f2` | Merged into master | `forget_stale` is called on every startup. |
| F3. Per-version signature documentation | `tarea/f3` | Merged into master | `AGENTS.md`, `README.md`, `STATUS.md` and `CHANGELOG.md`. |
| P1. Charger request in power | `tarea/p1` | Merged into master | `power.mm` combines the stream's request with the charger's. |
| P2. Charger thread | `tarea/p2` | Merged into master | `standby.mm` checks the charger every 250 ms. |
| P3. macos_stay_awake_on_charger option | `tarea/p3` | Merged into master | Configuration, web, locales and `docs/configuration.md`. |
| P4. Documentation | `tarea/p4` | Merged into master | `AGENTS.md`, `README.md`, `STATUS.md` and `CHANGELOG.md`. |

## Video delay on macOS, 2026-12-22

**Status: merged into `master`, `.dmg` published in version 0.2.6. Tested by the user on 2026-12-22 in a real stream, and it works.** The logs show HEVC at 1080p and 144 fps in SDR, with the lid open and closed, and no "Encoder did not produce IDR frame when requested!".

- **Problem:** FFmpeg returns at most one packet for each frame it gets, and it does not wait for VideoToolbox. A frame that was late once, such as the first one, delayed all the frames after it until the stream ended.
- **Fix:** `src/platform/macos/encode_wait.cpp` waits until each frame is encoded. It replaces `VTCompressionSessionEncodeFrame` for the static FFmpeg library, so the FFmpeg shared with Linux and Windows does not change. Test: `EncodeWaitTest`.
- **Frames per second:** with one frame at a time the encoder has pauses, and large sizes or high rates lost frames (1440p at 144 fps stayed at about 103). So, when the encoder was busy for more than 90% of about one second, one frame may wait in it until the stream ends (`encode_wait.h`). The log says "The encoder is at its limit". With two or more waiting, the rate was the same and only the delay grew.
- **Discarded:** the low-latency mode of VideoToolbox for HEVC, which newer FFmpeg versions turn on. In the same test it was slower: 43 to 47 ms and about 110 fps at 1080p and 144 fps.
- **Measured** on an M4 Pro (macOS 15), with a test program that uses the settings of Apollo, its real `encode_wait.cpp` and generated images, half of them very demanding. The delay goes from the moment an image is due until its packet comes out: it is not the whole delay of the stream. "Before" is without `encode_wait.cpp`, and there the delay changes from one stream to another:

| Codec, size and rate | Delay before | Delay now | Frames per second before | Frames per second now | Frames waiting now |
|---|---|---|---|---|---|
| HEVC 1080p, 60 fps | 19 ms | 9 ms | 60 | 60 | 0 |
| HEVC 1080p, 144 fps | 15 ms | 6 ms | 144 | 144 | 0 |
| HEVC 1080p, 144 fps, HDR | 15 ms | 6 to 7 ms | 144 | 144 | 0 |
| HEVC 1080p, 240 fps | 18 ms | 7 ms | 240 | 240 | 1 |
| HEVC 1440p, 144 fps, HDR | 22 to 29 ms | 12 ms | 144 | 144 | 1 |
| HEVC 4K, 60 fps, HDR | 36 to 53 ms | 23 ms | 60 | 60 | 1 |
| HEVC 4K, 120 fps | 85 to 86 ms | 28 ms | 85 to 86 | 84 | 1 |
| H.264 1080p, 60 fps | 69 ms | 16 to 20 ms | 60 | 60 | 0 or 1 |
| H.264 1080p, 144 fps | 50 ms | 22 ms | 107 | 107 | 1 |
| H.264 4K, 60 fps | 27 ms | 27 ms | 54 | 54 | 0 |

- **Limits:** the first seconds of a stream with a large size or a high rate have fewer frames per second, until the encoder is found to be at its limit. With two clients at the same time, no frame waits.
- **IDR message:** "Encoder did not produce IDR frame when requested!" compared the request with the packet of an earlier frame. The check in `encode_avcodec` (`src/video.cpp`, shared code) now looks at the packet of that same frame. In the test, the encoder honored every request.
- **Not explained:** in the stream of 2026-12-22, Moonlight asked for an IDR frame once per minute, probably after losing packets. The delay between the Mac and the router also rose from 3 ms to between 36 and 98 ms once per minute. The cause is outside Apollo or not confirmed: try the Mac with a network cable.

## Video delay on Linux, 2026-12-22

- **Checked for version 0.2.6:** the macOS fix (each frame is sent as soon as it is encoded, and one frame may wait when the encoder is at its limit) was checked on Linux. Nothing needs to change.
- **Each frame comes out at once:** Apollo opens NVENC with `delay=0`, `surfaces=1` and `zerolatency=1`, and VAAPI with `async_depth=1` (`src/video.cpp`). With them FFmpeg waits for each frame, and the packet of a frame comes out in the same call that sends it. The encode thread always takes the newest captured image, so frames do not pile up before the encoder either.
- **One frame waiting does not help:** with VAAPI and `async_depth=2`, one frame stays in the encoder: the frames per second were the same and the delay doubled. With NVENC, FFmpeg kept no frame, even with `delay=1`, `surfaces=2` and `zerolatency=0`, and the frames per second did not change beyond the normal spread between runs.
- **Software:** libx264, the only software codec unless the settings force HEVC, sends each frame at once. libx265 keeps one frame during the whole stream, because FFmpeg gives it 2 frame threads. It is only used when the settings force HEVC and there is no hardware encoder. Not changed.
- **Measured** on a laptop with an Intel UHD 630 (VAAPI, iHD driver 22.3.1) and an NVIDIA Quadro RTX 3000 (NVENC, driver 620.85.02), with a test program that uses the FFmpeg 7.1 of Apollo, its encoder settings and generated images, half of them very demanding, as on macOS. Each case ran for 6 s. The delay goes from the moment an image is due until its packet comes out: it is not the whole delay of the stream. At the limit of the encoder, the frames per second changed up to about 40% from one run to another (for example NVENC HEVC 1440p at 144 fps: 72 and 102). The Intel GPU is an older model: with these images it does not reach 60 fps with HEVC at 1080p, and the content of a real desktop is much easier.

| Encoder, size and rate | Delay | Frames per second | Packet in the same call |
|---|---|---|---|
| NVENC HEVC 1080p, 60 fps | 5 ms | 60 | 100% |
| NVENC HEVC 1080p, 144 fps | 5 ms | 144 | 100% |
| NVENC HEVC 1080p, 240 fps | 5 to 9 ms | 140 to 229 | 100% |
| NVENC HEVC 1440p, 144 fps | 12 to 17 ms | 72 to 102 | 100% |
| NVENC HEVC 4K, 60 fps | 25 to 39 ms | 33 to 49 | 100% |
| NVENC H.264 1080p, 60 fps | 11 ms | 60 | 100% |
| NVENC H.264 1080p, 144 fps | 9 to 15 ms | 79 to 115 | 100% |
| VAAPI H.264 1080p, 60 fps | 10 ms | 60 | 100% |
| VAAPI H.264 1080p, 144 fps | 6 ms | 144 | 100% |
| VAAPI H.264 1440p, 60 fps | 19 ms | 60 | 100% |
| VAAPI HEVC 1080p, 60 fps | 27 ms | 55 | 100% |
| VAAPI HEVC 4K, 60 fps | 74 ms | 16 | 100% |
| libx264 720p, 60 fps (container, no GPU) | 6 to 8 ms | 60 | 100% |

With one frame waiting in VAAPI (`async_depth=2`):

| VAAPI, size and rate | Delay now | Delay with one waiting | Frames per second now | Frames per second with one waiting |
|---|---|---|---|---|
| H.264 1080p, 60 fps | 10 ms | 17 ms | 60 | 60 |
| H.264 1440p, 144 fps | 17 ms | 31 ms | 72 | 72 |
| HEVC 1080p, 144 fps | 22 ms | 41 ms | 53 | 54 |
| HEVC 1440p, 144 fps | 33 ms | 67 ms | 34 | 32 |
| HEVC 4K, 60 fps | 74 ms | 131 ms | 16 | 16 |

## Audit fixes on macOS, 2026-12-22

**Status: merged into `master`, `.dmg` published in version 0.2.4. Tested on 2026-12-22 on the real Mac:** an SDR stream (1920x1080, 144 Hz) with system audio started with the lid open and went on in the virtual display when the lid was closed. Findings 4, 5, 6, 7, 10, 14, 15, 17, 18, 19 and the macOS part of 11 of `docs/audit-2026-12-21.md`, where each one has its commit.

- Built on macOS 15.8 (Apple Silicon) with no new warnings. The 98 macOS tests pass, and so do 22 audio tests that need no hardware. Of the rest, 195 pass and the same 33 inherited ones fail.
- `macos_build.sh env` was tested with an empty cache and with a download cut off on purpose.
- Still need an HDR stream with this version (pending 10).

## Linux equivalents of the macOS fixes, 2026-12-22

**Status: merged into `staging`, for version 0.2.5. Not tested yet in a real stream.** Each macOS fix of `docs/audit-2026-12-21.md` was checked on Linux (section "Linux equivalents of the macOS fixes" there):

- Fixed: `scripts/apollo-dev-build.sh package` needs `BUILD_VERSION` and a binary of that version (commit `0f9173cd`), and the stream ends if the display cannot be opened again for 20 s (commit `ad29034b`).
- Not needed on Linux: findings 4, 5, 7, 14, 15, 17, 18 and 19.
- In the `apollo-dev` container: 283 tests run, 281 pass and none fails (the 2 skipped ones need a GPU). What macOS and Windows compile did not change.

## Stays awake on charger, 2026-12-21

**Status: published in version 0.2.2. Tested on 2026-12-21 on the real Mac:** with the charger and no stream, the lid was closed and the Mac stayed awake. The client connected without opening it, Apollo created the virtual display and the desktop was seen. Still need to test that, on battery, closing the lid puts the Mac to sleep.

- Problem: with the lid closed and no stream, macOS puts the MacBook to sleep after 5 seconds ("Clamshell Sleep"). Asleep, it cannot accept a connection: Moonlight times out. Apollo only kept it awake during a stream and up to 5 minutes after (test of 2026-12-21).
- Ruled out: waking it over the network (Wake-on-LAN). On a MacBook with an Apple chip over Wi-Fi it is not reliable.
- Solution: option `macos_stay_awake_on_charger` (on by default; Settings > Audio/Video). With the charger and Apollo open, the Mac does not sleep even if the lid is closed and there is no stream; the displays turn off anyway. On battery, closing the lid puts it to sleep as usual. Only on Macs with a lid.
- How: an Apollo thread (`src/platform/macos/standby.{h,mm}`) checks the charger every 250 ms (`power::on_charger`) and calls `power::stay_awake_on_charger`. In `power.mm`, that request is combined with the stream's. It uses the kernel flag, `pmset -a disablesleep` with the lid closed, and a `PreventUserIdleSystemSleep` assertion for inactivity with the lid open.
- When the charger is unplugged with no stream, Apollo releases the request and the Mac may sleep.

## Per-version signature, 2026-12-21

**Status: published in version 0.2.2. Tested on 2026-12-21:** when installing 0.2.2 over 0.2.1, Apollo deleted the permissions of the previous version, saved the new signature and restarted.

- F1: `scripts/macos_build.sh` signs with the designated requirement `identifier "io.github.apollo-for-all.apollo" and certificate leaf = H"..." and info[CFBundleShortVersionString] = "<version>"`. It fails if the requirement does not name the certificate and the version. Rebuilding the same version keeps the permissions; a new version asks for them again. Without a certificate, the signature is ad-hoc.
- F2: `permissions::forget_stale` is called on each startup, before checking the screen permission. If the signature changed from the one saved in `~/.config/sunshine/macos_permissions`, it runs `tccutil reset All io.github.apollo-for-all.apollo`, saves the new signature and runs Apollo again. This also clears permissions from an earlier version whose signature did not include the version (up to 0.2.0).
- Permissions asked again: Screen Recording, accessibility and system audio recording. The administrator permission (sudoers rule for `pmset`) does not depend on the signature and is not asked again.

## Black screen with the lid closed, 2026-12-21

**Status: published in version 0.2.2.** Tested on 2026-12-21: with the lid closed, the client connected, Apollo turned the displays on and created the virtual display. Still need to reproduce the case of the unnamed replacement display (more than 5 minutes without clients).

- Cause: the Mac stayed awake with the lid closed and no display on, after Apollo removed its virtual display (5 minutes without clients). macOS showed a replacement display (ID 24) that is not Apollo's, unnamed (`NSScreen.localizedName` empty), which gives no image and was not listed as asleep.
- When a client connected, Apollo counted it as a monitor, did not create its virtual display, and the client saw black. Opening and closing the lid fixed it.
- Fix: a display macOS knows but with an empty name does not count as a monitor (`display_info_t::unnamed`, `has_empty_name`). The log says it once per display: `Display <id> has no name (...)`.
- Fix: when a client connects with the lid closed, Apollo turns the displays on (`power::wake_display()`), with the log `A client connected with the lid closed: turning the displays on`. A display that `NSScreen` does not yet know does count, because it may be a newly plugged monitor.

## HDR on macOS, 2026-12-20

**Status: published in version 0.2.0. Tested on 2026-12-20 on a real stream, with the lid open and closed.** If the client asks for HDR and the streamed display supports it, Apollo captures in HDR, converts the frames to 10-bit BT.2100 PQ and sends HEVC Main10. If not, the stream stays SDR as before.

- Build result (2026-12-20): compiles without warnings. `HdrTest` (9) passes. The usual macOS tests (82) pass. Of the rest, 195 pass and the same 33 fail.
- Real test (2026-12-20, with Moonlight), lid open: HDR on the built-in display (log: `HDR capture of display 1: on`, `Color coding: HDR (Rec. 2020 + SMPTE 2084 PQ)`). Moonlight showed "HEVC 10-bit HDR".
- Real test (2026-12-20, with Moonlight), lid closed: the virtual display was created with `HDR yes` and HDR capture. Moonlight showed "HEVC 10-bit HDR". macOS delivers the image already in BT.2100 PQ (`converted to BT.2100 PQ: no`).
- In HDR, the desktop and SDR apps look darker than in SDR: SDR content goes to a fixed white level, below the client display's maximum. This is normal (on Windows it is the same). Brightness is adjusted on the client display (the TV's or monitor's HDR profile).
- Virtual display: with HDR requested by the client, it is created with `transferFunction` = 1, which gives HDR headroom (EDR 5.0, test of 2026-12-20). If macOS does not have that initializer, it stays SDR. Tested on 2026-12-20 on a real stream, with the lid closed.

## Current status

Apollo-for-all adds a **virtual display for Linux**. So, when a client connects, the host creates (or enables) an output with the client's resolution and refresh rate, without depending on a physical monitor.

**Work finished.** On 2026-12-18 the user confirmed the AppImage works correctly on the niri (Wayland) desktop of the main system.

All tasks (A to O) are merged into `master`. Their branches and clones were deleted.

### Results

- **Build**: OK (master at commit `3874a06`, before the documentation tasks).
- **Tests**: 275 run, 242 pass and 33 fail. The 33 failures are inherited upstream Sunshine tests that Apollo never updated; this work did not cause them. They were fixed on 2026-12-22 (see "Inherited tests"). The causes were:
  - `DisplayDeviceConfigTest` (28): Apollo stores refresh rates in millihertz, and the tests expect hertz.
  - `ConfigConsistencyTest` (2): Apollo options missing from `docs/configuration.md` and `en.json`, and order differences caused by `isolated_virtual_display_option`.
  - `MdnsInstanceNameTest` (3): the tests expect "Sunshine" and Apollo returns "Apollo".
  - The 32 virtual display tests (EDID, KMS, state file) pass. The 9 pairing tests pass too.
- **AppImage**: `bins/Apollo-x86_64.AppImage`, 43,764,216 bytes, executable. It is no longer stored in git: it is published in GitHub releases. Smoke test: `--help` works, no libraries missing, and it includes the helper `usr/libexec/apollo/apollo-vdisplay-helper`.
- **Real test**: works on niri (Wayland), on the user's main system. X11 not tested yet.
- **Disk**: the development image went from 20.1 GB to 6.6 GB. At the end of the work the `apollo-dev` container and the `apollo-dev:base` and `ubuntu:22.04` images were deleted.

## Task board

| Task | Branch | Status | Notes |
|---|---|---|---|
| A. EDID generator | `tarea/a-edid` | Merged into master | EDID 1.4 with CVT-RB v2 timings. Validated with edid-decode (conformance PASS). |
| B. KMS connector + root helper + installation in AppRun | `tarea/b-kms` | Merged into master | KMS connector, root helper `apollo-vdisplay-helper` and its installation from AppRun. |
| C. Compositor adapters | `tarea/c-compositor` | Merged into master | Desktop detection and output enabling on sway, Hyprland, niri, KDE, GNOME and X11. |
| D. Capture by output name | `tarea/d-captura` | Merged into master | Output name (for example `HDMI-A-1`) in addition to the numeric index. |
| E. Facade | `tarea/e-fachada` | Merged into master | Automatic backend selection in `virtual_display.{h,cpp}`. |
| F. Configuration option and web UI | `tarea/f-config` | Merged into master | Option `linux_virtual_display` and its screen in the web UI. |
| G. Integration in process/main/cmake | `tarea/g-integracion` | Merged into master | Wiring in process, main and CMake. |
| H. Documentation | `tarea/h-docs` | Merged into master | `AGENTS.md`, `STATUS.md` and `CHANGELOG.md`. |
| I. Hardened state file | `tarea/i-estado` | Merged into master | `$XDG_RUNTIME_DIR` only if private; otherwise `~/.config/sunshine/apollo-vdisplay.state`. O_NOFOLLOW, mode 0600, read through a trusted fd. Card and connector names validated during cleanup. |
| J. Pairing test adapted | `tarea/j-tests` | Merged into master | Pairing test adapted to Apollo's `clientpairingsecret`. |
| K. EDID test expectations | `tarea/k-edid-tests` | Merged into master | Two wrong expectations fixed. Verified with edid-decode: 1080p60 DTD 133.320 MHz, vertical blanking 31, conformance PASS. |
| L. Use-after-free in pairing | `tarea/l-nvhttp-uaf` | Merged into master | Fixed in `nvhttp::clientpairingsecret`: the session was deleted from `map_id_sess` while still in use. Upstream Apollo bug, pre-existing. |
| M. Pairing test with fresh state | `tarea/m-pairing-state` | Merged into master | The pairing test runs with `FRESH_STATE`, so it writes no state file. |
| N1. Build script in the repo | `tarea/n1-script` | Merged into master | `scripts/apollo-dev-build.sh`; in the container, `/opt/apollo-tools/build.sh` is a symlink to that file. Installs packages only if missing (`need_pkg`). |
| N2. Final documentation | `tarea/n2-docs` | Merged into master | `AGENTS.md`, `STATUS.md` and `CHANGELOG.md` updated. |
| O1. Final status | `tarea/o1-status` | Merged into master | `STATUS.md` with the finished work and the niri test. |
| O2. Container recipe | `tarea/o2-agents` | Merged into master | `AGENTS.md` explains how to recreate the container from scratch. |

## Inherited tests

The 33 upstream Sunshine tests that always failed were fixed on 2026-12-22, on `staging`:

| Tests | Cause | What was done |
|---|---|---|
| `DisplayDeviceConfigTest` (28) | Apollo stores the client frame rate in millihertz | They had found a real error: the display mode remapping entries never matched by FPS. Fixed in `src/display_device.cpp`, and the tests now pass millihertz. It only changes Windows, the only system where Apollo applies those entries. Not tested on Windows. |
| `MdnsInstanceNameTest` (3) | They expected the name "Sunshine" | They now expect "Apollo". |
| `ConfigConsistencyTest` (2) | 16 options missing from `docs/configuration.md`, labels missing from `en.json`, and a different order | Documented those options and `server_cmd`, which the test did not check. Added the labels of 3 options to the web UI. Same order in `config.html` and the documentation. |

Also changed: `MouseHIDTest` was removed (it was always skipped on Windows and Linux, and on macOS it would move the real pointer), and on macOS `AudioTest` and `EncoderTest` are skipped when the Screen Recording permission is missing, instead of failing and opening the permission dialog.

| System | Status |
|---|---|
| macOS | Done: no test fails (2026-12-22) |
| Linux | Done: no test fails (2026-12-22). 283 run and 281 pass; the 2 `EncoderTest` ones for NVENC and VAAPI are skipped because the container has no GPU |

## Development container

The `apollo-dev` container was created again on 2026-12-22, from `ubuntu:22.04`, and is kept for the next Linux versions: do not delete it at the end of a task. If it is missing, recreate it from scratch: see `AGENTS.md`, section "Recreate the container from scratch".

## Pending work

1. Test on X11 (on niri over Wayland it already works).
2. Done on 2026-12-22: the whole test suite also passes on Linux (see "Inherited tests").
3. Optional: fix the dead capture URL in `metainfo.xml`, so the validation step passes.
4. macOS: gamepad support. Today they do not work: the gamepad functions in `src/platform/macos/input.cpp` are not implemented. Sunshine added them in 2026 ([#5807](https://github.com/LizardByte/Sunshine/pull/5807)) with [libvirtualhid](https://github.com/LizardByte/libvirtualhid), but that route uses a separate paid-license service and an Apple entitlement (`com.apple.developer.hid.virtual.device`), which an app without an Apple developer account cannot have. Still need to assess whether there is another route.
5. **Manual test pending** (macOS, version 0.1.1): confirm on the real Mac that the stream continues if the lid is closed right after plugging in or unplugging the charger. The fix compiles and passes its tests, but the failure cannot be simulated without closing the lid. Steps, to repeat several times because the failure did not always appear:
   - With the lid open, connect from Moonlight, plug in the charger and close the lid 1 or 2 seconds later. The image may take a few seconds, but the stream must continue.
   - Open the lid, unplug the charger and close it right away.
   - With the lid closed, plug in and unplug the charger.
6. Optional (macOS, HDR): when resuming a session with a different HDR request, recreate the virtual display. Today you have to close the app in Moonlight.
7. Optional (macOS, HDR): an adjustment to raise the white level of SDR content in HDR, similar to Windows.
8. **Manual test pending** (macOS, black screen): with the lid closed, disconnect and wait more than 5 minutes (Apollo removes the virtual display). Then connect without opening the lid: the stream must show the desktop. The log must say `A client connected with the lid closed: turning the displays on`, and `Display ... has no name` if the replacement display appears. Do it with the charger plugged in.
9. **Manual test pending** (macOS, on battery): with the lid closed and no stream, unplug the charger. The Mac must go to sleep.
10. **Manual test pending** (macOS, version 0.2.4): an HDR stream, with the lid open and closed. SDR with system audio was tested on 2026-12-22. Optional: a stream with a microphone in `audio_sink` (audit finding 19). A rejected HDR capture and a virtual display removed by macOS (findings 4 and 5) cannot be forced; if they happen, the log says `macOS rejected the HDR capture` or repeats `No real display to stream: using a virtual one` at most every 10 s.
11. **Keyboard: Shift and the Windows key**: fixed on macOS in version 0.2.5 and tested by the user on 2026-12-22. Only Shift+click and Windows key + click are left to confirm. On Linux the code was checked again on 2026-12-22 and does not have these problems; a test on a real computer is pending (items 4 and 5). The tracking is in `docs/keyboard-2026-12-22.md`.
12. Done on 2026-12-22: the user tested version 0.2.6 in a real stream (see "Video delay on macOS").

## Known limitations

- NVIDIA's proprietary driver ignores the EDID override. There only the headless method works (sway and Hyprland).
- KDE, GNOME and niri use the connector method.
- Isolating the virtual display (turning off the other monitors) is not implemented on Linux yet.
- Modes above 655.35 MHz pixel clock (for example 3840x2160 at 120 Hz) get a lower refresh rate in the EDID. Apollo logs a warning when that happens.
- macOS: system audio needs macOS 14.2 or later and the audio recording permission. Without the permission, the stream is silent.
- macOS: the virtual display uses a private Apple API (`CGVirtualDisplay`), which may change with a system update. HDR works only if the streamed display supports it; the virtual display's HDR uses an undocumented property (`transferFunction`) that may change with a macOS update. If an update breaks it, Apollo warns in the web UI.
- macOS, HDR: to change HDR you have to close the app in Moonlight and reopen it (with the lid open; if closed, the Mac sleeps).
