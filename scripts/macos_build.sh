#!/bin/bash
# Build Apollo on macOS (arm64) with every dependency isolated in .cache/, and package Apollo.app into a .dmg.
# Usage: scripts/macos_build.sh env|submodules|cmake|build|package|test [gtest-filter]|all
# Nothing is installed outside the repo: micromamba, the conda-forge env, miniupnpc and the npm cache live in $APOLLO_CACHE_DIR.
# The app must be installed in /Applications: the assets path is fixed at compile time.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CACHE="${APOLLO_CACHE_DIR:-$REPO/.cache}"
OUT_DIR="${APOLLO_OUT_DIR:-$REPO/bins}"
BUILD="$REPO/build"
TEST_BUILD="$BUILD/macos-tests"
ENV_DIR="$CACHE/macos-env"
MAMBA="$CACHE/micromamba/bin/micromamba"
APP_NAME=Apollo
APP_ROOT="/Applications/$APP_NAME.app"
STAGE="$BUILD/stage"
APP="$STAGE$APP_ROOT"
DMG="$OUT_DIR/$APP_NAME-macos-arm64.dmg"
# cmake<4: Boost 1.89 (FetchContent) fails to configure with CMake 4.x (source_group in libs/locale).
PACKAGES=("cmake<4" ninja pkg-config openssl libopus nodejs zlib)
MINIUPNPC_TAG=miniupnpc_2_2_8

export XDG_CACHE_HOME="$CACHE" npm_config_cache="$CACHE/npm" CCACHE_DIR="$CACHE/ccache"
export MAMBA_ROOT_PREFIX="$CACHE/micromamba/root" CONDARC="$CACHE/micromamba/condarc" MAMBARC="$CACHE/micromamba/condarc"
# Do not inherit the user's PATH: Homebrew/MacPorts/nvm tools must not leak into the build.
export PATH="$ENV_DIR/bin:/usr/bin:/bin:/usr/sbin:/sbin"

[ "$(uname -s)-$(uname -m)" = "Darwin-arm64" ] || { echo "error: this script only supports macOS arm64" >&2; exit 1; }

# Runs install_name_tool and hides only its "invalidate the code signature" notice (we re-sign later).
install_names() {
  local out
  if ! out="$(install_name_tool "$@" 2>&1)"; then
    echo "$out" >&2
    exit 1
  fi
  if [ -n "$out" ]; then
    printf '%s\n' "$out" | grep -v 'invalidate the code signature' >&2 || true
  fi
}

# Copies non-system dylibs needed by the binary (recursively) into Contents/Frameworks and rewrites their references.
bundle_dylibs() {
  local fw="$APP/Contents/Frameworks"
  mkdir -p "$fw"

  local queue=("$APP/Contents/MacOS/sunshine")
  local i=0
  while [ "$i" -lt "${#queue[@]}" ]; do
    local f="${queue[$i]}"
    i=$((i + 1))

    local self deps dep name src
    self="$(otool -D "$f" | tail -n +2)"
    deps="$(otool -L "$f" | tail -n +2 | awk '{print $1}')"

    while read -r dep; do
      [ -n "$dep" ] || continue
      case "$dep" in
        */libc++.1.dylib|*/libc++abi.1.dylib)
          # Always use the system C++ runtime, never a copy from the env.
          install_names -change "$dep" "/usr/lib/$(basename "$dep")" "$f"
          continue ;;
        /usr/lib/*|/System/*) continue ;;
        @executable_path/../Frameworks/*) continue ;;
      esac
      [ "$dep" = "$self" ] && continue

      name="$(basename "$dep")"
      case "$dep" in
        @rpath/*|@loader_path/*) src="$ENV_DIR/lib/$name" ;;
        *) src="$dep" ;;
      esac

      if [ ! -e "$src" ]; then
        echo "error: missing dependency $dep of $f" >&2
        exit 1
      fi

      if [ ! -e "$fw/$name" ]; then
        cp -L "$src" "$fw/$name"
        chmod u+w "$fw/$name"
        install_names -id "@executable_path/../Frameworks/$name" "$fw/$name"
        queue+=("$fw/$name")
      fi

      install_names -change "$dep" "@executable_path/../Frameworks/$name" "$f"
    done <<< "$deps"
  done

  # Drop build/cache rpaths from the main binary so it only loads from the bundle.
  local rpaths p
  rpaths="$(otool -l "$APP/Contents/MacOS/sunshine" | awk '/cmd LC_RPATH/{getline; getline; print $2}')"
  while read -r p; do
    [ -n "$p" ] || continue
    case "$p" in
      "$CACHE"*|"$BUILD"*) install_names -delete_rpath "$p" "$APP/Contents/MacOS/sunshine" ;;
    esac
  done <<< "$rpaths"
}

# Rewrites the build env prefix baked into the bundled dylibs (OpenSSL/libcurl/Kerberos paths such as
# ssl/openssl.cnf) to the installed location. Otherwise the app reads files from the repo, and macOS asks
# for Desktop access or breaks when the repo is removed. Same-length rewrite: the new path is NUL-padded,
# so the Mach-O layout does not change and the signature is still applied afterwards.
relocate_dylibs() {
  local fw="$APP/Contents/Frameworks"
  local new_prefix="$APP_ROOT/Contents/Resources/env"
  shopt -s nullglob
  local dylibs=("$fw/"*.dylib)
  shopt -u nullglob
  [ "${#dylibs[@]}" -gt 0 ] || return 0
  if [ "${#new_prefix}" -gt "${#ENV_DIR}" ]; then
    echo "warning: the build path is too short to rewrite; the app will look for OpenSSL files in $ENV_DIR" >&2
    return 0
  fi

  python3 -I - "$ENV_DIR" "$new_prefix" "${dylibs[@]}" <<'PY'
import re
import sys

old, new = sys.argv[1].encode(), sys.argv[2].encode()
if len(new) > len(old):
    sys.exit(f"error: new prefix {sys.argv[2]!r} is longer than the build prefix {sys.argv[1]!r}")
pattern = re.escape(old) + rb"[^\0]*\0"


def fix(m):
    s = m.group(0).replace(old, new)
    return s + b"\0" * (len(m.group(0)) - len(s))


for path in sys.argv[3:]:
    with open(path, "rb") as f:
        data = f.read()
    out = re.sub(pattern, fix, data)
    assert len(out) == len(data), path
    if out != data:
        with open(path, "wb") as f:
            f.write(out)
PY

  local f
  for f in "${dylibs[@]}"; do
    if grep -aqF -- "$ENV_DIR" "$f"; then
      echo "error: $f still contains the build prefix $ENV_DIR" >&2
      exit 1
    fi
  done
}

# Writes Contents/Info.plist; the version comes from the CMake cache.
write_info_plist() {
  local version min_os
  version="$(sed -n 's/^CMAKE_PROJECT_VERSION:STATIC=//p' "$BUILD/CMakeCache.txt")"
  [ -n "$version" ] || version="0.0.0"
  # The binary targets the macOS version it was built for: declare the same minimum.
  min_os="$(sed -n 's/^CMAKE_OSX_DEPLOYMENT_TARGET:STRING=//p' "$BUILD/CMakeCache.txt")"
  [ -n "$min_os" ] || min_os="$(sw_vers -productVersion)"

  cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>sunshine</string>
  <key>CFBundleIconFile</key>
  <string>apollo</string>
  <key>CFBundleIdentifier</key>
  <string>io.github.apollo-for-all.apollo</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Apollo</string>
  <key>CFBundleDisplayName</key>
  <string>Apollo</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>$version</string>
  <key>CFBundleVersion</key>
  <string>$version</string>
  <key>LSMinimumSystemVersion</key>
  <string>$min_os</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>Apollo captures audio from an input device to stream it to Moonlight/Artemis clients.</string>
  <key>NSAudioCaptureUsageDescription</key>
  <string>Apollo captures the system audio to stream it to Moonlight/Artemis clients.</string>
</dict>
</plist>
PLIST
}

# Configures a CMake build dir with the macOS arguments; extra arguments go last.
configure() {
  local dir="$1"
  shift
  # OpenSSL cache vars are pinned because third-party/Simple-Web-Server forces Homebrew's OpenSSL when it exists.
  cmake -G Ninja -S "$REPO" -B "$dir" \
    -DCMAKE_BUILD_TYPE=Release -DBUILD_WERROR=ON -DBUILD_DOCS=OFF -DBUILD_TESTS=OFF \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_PREFIX_PATH="$ENV_DIR" -DOPENSSL_ROOT_DIR="$ENV_DIR" \
    -DOPENSSL_INCLUDE_DIR="$ENV_DIR/include" -DOPENSSL_SSL_LIBRARY="$ENV_DIR/lib/libssl.dylib" \
    -DOPENSSL_CRYPTO_LIBRARY="$ENV_DIR/lib/libcrypto.dylib" \
    -DCMAKE_IGNORE_PREFIX_PATH="/opt/homebrew;/opt/local;/usr/local" \
    -DMACOS_LINK_DIRECTORIES="$ENV_DIR/lib" \
    -DBOOST_USE_STATIC=ON \
    -DBOOST_LOCALE_ENABLE_ICU=OFF \
    -DCMAKE_INSTALL_PREFIX="$APP_ROOT/Contents/Resources" -DSUNSHINE_ASSETS_DIR=assets \
    -DSUNSHINE_EXECUTABLE_PATH="$APP_ROOT/Contents/MacOS/sunshine" \
    "$@"
}

case "${1:-}" in
  env)
    if [ ! -x "$MAMBA" ]; then
      mkdir -p "$(dirname "$MAMBA")"
      curl -fL --max-time 300 -o "$MAMBA" https://github.com/mamba-org/micromamba-releases/releases/latest/download/micromamba-osx-arm64
      chmod +x "$MAMBA"
    fi

    if [ ! -f "$CACHE/micromamba/condarc" ]; then
      mkdir -p "$CACHE/micromamba"
      printf 'channels: [conda-forge]\nchannel_priority: strict\n' > "$CACHE/micromamba/condarc"
    fi

    if [ ! -d "$ENV_DIR/conda-meta" ]; then
      "$MAMBA" create -y -p "$ENV_DIR" -c conda-forge --override-channels "${PACKAGES[@]}"
    else
      "$MAMBA" install -y -p "$ENV_DIR" -c conda-forge --override-channels "${PACKAGES[@]}"
    fi

    # miniupnpc is not on conda-forge: build it from source into the env.
    if [ ! -f "$ENV_DIR/lib/pkgconfig/miniupnpc.pc" ]; then
      (
        mkdir -p "$CACHE/src" && cd "$CACHE/src"
        [ -f "$MINIUPNPC_TAG.tar.gz" ] || curl -fL --max-time 300 -o "$MINIUPNPC_TAG.tar.gz" "https://github.com/miniupnp/miniupnp/archive/refs/tags/$MINIUPNPC_TAG.tar.gz"
        rm -rf "miniupnp-$MINIUPNPC_TAG" miniupnpc-build && tar xzf "$MINIUPNPC_TAG.tar.gz"
        cmake -G Ninja -S "miniupnp-$MINIUPNPC_TAG/miniupnpc" -B miniupnpc-build -DCMAKE_BUILD_TYPE=Release \
          -DCMAKE_INSTALL_PREFIX="$ENV_DIR" -DCMAKE_OSX_ARCHITECTURES=arm64 \
          -DUPNPC_BUILD_STATIC=ON -DUPNPC_BUILD_SHARED=OFF -DUPNPC_BUILD_TESTS=OFF -DUPNPC_BUILD_SAMPLE=OFF
        cmake --build miniupnpc-build && cmake --install miniupnpc-build
      )
    fi

    pkg-config --modversion openssl opus miniupnpc libcurl
    ;;

  submodules)
    git -C "$REPO" submodule update --init --recursive --depth 1 --jobs 8
    ;;

  cmake)
    configure "$BUILD"
    ;;

  test)
    # Separate build dir with BUILD_TESTS=ON (the last -D wins), so the app build is left alone.
    configure "$TEST_BUILD" -DBUILD_TESTS=ON
    cmake --build "$TEST_BUILD" --target test_sunshine
    # HOME is redirected so the tests never touch ~/.config/sunshine.
    mkdir -p "$TEST_BUILD/home"
    (cd "$TEST_BUILD/tests" && HOME="$TEST_BUILD/home" ./test_sunshine --gtest_filter="${2:-*}")
    ;;

  build)
    cmake --build "$BUILD"
    ;;

  package)
    rm -rf "$STAGE"
    DESTDIR="$STAGE" cmake --install "$BUILD"

    mkdir -p "$APP/Contents/MacOS"
    # bin/sunshine is a symlink to bin/sunshine-<version>: copy the real binary and drop bin/.
    cp -L "$APP/Contents/Resources/bin/sunshine" "$APP/Contents/MacOS/sunshine"
    rm -rf "$APP/Contents/Resources/bin"

    write_info_plist
    cp "$REPO/apollo.icns" "$APP/Contents/Resources/apollo.icns"
    bundle_dylibs

    # OpenSSL/libcurl read these files at run time; the dylibs point to them at the installed location.
    mkdir -p "$APP/Contents/Resources/env/ssl"
    for f in openssl.cnf cacert.pem cert.pem; do
      cp -L "$ENV_DIR/ssl/$f" "$APP/Contents/Resources/env/ssl/$f"
    done
    # Must run before signing: rewriting the bytes invalidates the signature.
    relocate_dylibs

    # Ad-hoc signing: dylibs first, then the bundle.
    shopt -s nullglob
    dylibs=("$APP/Contents/Frameworks/"*.dylib)
    shopt -u nullglob
    if [ "${#dylibs[@]}" -gt 0 ]; then
      codesign --force --sign - "${dylibs[@]}"
    fi
    codesign --force --sign - "$APP"
    codesign --verify --strict --verbose=2 "$APP"

    DMG_ROOT="$BUILD/dmgroot"
    rm -rf "$DMG_ROOT" && mkdir -p "$DMG_ROOT" "$OUT_DIR"
    ditto "$APP" "$DMG_ROOT/$APP_NAME.app"
    ln -s /Applications "$DMG_ROOT/Applications"
    rm -f "$DMG"
    hdiutil create -volname "$APP_NAME" -srcfolder "$DMG_ROOT" -fs HFS+ -format UDZO -ov "$DMG"
    hdiutil verify "$DMG"
    echo "DMG: $DMG"
    ;;

  all)
    for m in env submodules cmake build package; do
      "$0" "$m"
    done
    ;;

  *)
    sed -n 3p "$0" | sed 's/^# //' >&2
    exit 1
    ;;
esac
