#!/bin/bash
# Build Apollo on macOS (arm64) with every dependency isolated in .cache/, and package Apollo.app into a .dmg.
# Usage: scripts/macos_build.sh env|submodules|cmake|build|package|test [gtest-filter]|cert|all
# Nothing is installed outside the repo: micromamba, the conda-forge env, miniupnpc and the npm cache live in $APOLLO_CACHE_DIR.
# 'package' and 'all' need BUILD_VERSION, for example BUILD_VERSION=1.2.3. Each .dmg must have its own version.
# Exception: 'cert' creates a local self-signed signing certificate in $APOLLO_SIGN_DIR (see create_certificate).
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
# Self-signed certificate for a stable signature. It lives outside the repo so that cleaning .cache/ does not lose it.
SIGN_DIR="${APOLLO_SIGN_DIR:-$HOME/Library/Application Support/Apollo-for-all/signing}"
SIGN_KEYCHAIN="$SIGN_DIR/apollo-signing.keychain-db"
SIGN_PASSWORD_FILE="$SIGN_DIR/keychain-password"
SIGN_NAME="Apollo-for-all local build"
SIGN_ARGS=()
SIGN_USED_CERT=0
SIGN_HASH=""
USER_KEYCHAINS=""
USER_KEYCHAIN_ITEMS=()
_CERT_TMP=""
_CERT_MADE_KC=0
_CERT_MADE_PW=0
# cmake<4: Boost 1.89 (FetchContent) fails to configure with CMake 4.x (source_group in libs/locale).
PACKAGES=("cmake<4" ninja pkg-config openssl libopus nodejs zlib)
# Downloads are pinned: to update one, change its version and its sha256 together.
MICROMAMBA_VERSION=2.10.0-0
MICROMAMBA_SHA256=ac64879196cd2dac613001da3ca6692d50a2ae1610abea22de054de24dae6476
MINIUPNPC_TAG=miniupnpc_2_2_8
MINIUPNPC_SHA256=3d0d49f761f09c1321ceb663d1b008825361d7bd242640c60ae467e82642502a

export XDG_CACHE_HOME="$CACHE" npm_config_cache="$CACHE/npm" CCACHE_DIR="$CACHE/ccache"
export MAMBA_ROOT_PREFIX="$CACHE/micromamba/root" CONDARC="$CACHE/micromamba/condarc" MAMBARC="$CACHE/micromamba/condarc"
# Do not inherit the user's PATH: Homebrew/MacPorts/nvm tools must not leak into the build.
export PATH="$ENV_DIR/bin:/usr/bin:/bin:/usr/sbin:/sbin"

[ "$(uname -s)-$(uname -m)" = "Darwin-arm64" ] || { echo "error: this script only supports macOS arm64" >&2; exit 1; }

# Downloads a pinned file and checks its sha256. A partial or changed download never gets the final name,
# and a file already there is used only if its sha256 matches.
fetch() {
  local file="$1" url="$2" sha256="$3"
  if [ -f "$file" ] && echo "$sha256  $file" | shasum -a 256 -c --status - 2>/dev/null; then
    return 0
  fi
  rm -f "$file" "$file.tmp"
  curl -fL --max-time 300 -o "$file.tmp" "$url" || { rm -f "$file.tmp"; return 1; }
  if ! echo "$sha256  $file.tmp" | shasum -a 256 -c --status -; then
    echo "error: $url does not have the expected sha256" >&2
    rm -f "$file.tmp"
    return 1
  fi
  mv "$file.tmp" "$file"
}

# The version goes into Info.plist and into the signature: without it, every build would share the permissions of 0.0.0.
require_version() {
  if [ -z "${BUILD_VERSION:-}" ]; then
    echo "error: set BUILD_VERSION, for example: BUILD_VERSION=1.2.3 $0 $1" >&2
    exit 1
  fi
}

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

# Writes Contents/Info.plist. The version is BUILD_VERSION, which require_version already checked.
write_info_plist() {
  local version min_os
  version="${BUILD_VERSION#v}"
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
  # Keeps the build folder, which has the user's name, out of the binary (__FILE__ and Boost lambda names).
  local map="-ffile-prefix-map=$CACHE=.cache -ffile-prefix-map=$REPO=."
  # OpenSSL cache vars are pinned because third-party/Simple-Web-Server forces Homebrew's OpenSSL when it exists.
  cmake -G Ninja -S "$REPO" -B "$dir" \
    -DCMAKE_C_FLAGS="$map" -DCMAKE_CXX_FLAGS="$map" -DCMAKE_OBJC_FLAGS="$map" -DCMAKE_OBJCXX_FLAGS="$map" \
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

# Saves the user's keychain search list (paths only), so it can be put back exactly as it was.
save_user_keychains() {
  local line
  # Our own keychain is left out: a leftover from a run that was killed must not be saved as the user's.
  USER_KEYCHAINS="$(security list-keychains -d user | grep -v -F "\"$SIGN_KEYCHAIN\"" || true)"
  USER_KEYCHAIN_ITEMS=()
  while IFS= read -r line; do
    # Each line looks like:    "/path/to/keychain-db"
    line="${line#*\"}"
    line="${line%\"*}"
    [ -n "$line" ] || continue
    USER_KEYCHAIN_ITEMS+=("$line")
  done <<< "$USER_KEYCHAINS"
}

# Puts the user's keychain search list back, only if it differs from the saved one (our keychain counts as a
# difference, so a leftover from a killed run is removed). An empty saved list is never written back.
restore_user_keychains() {
  local now
  now="$(security list-keychains -d user 2>/dev/null || true)"
  if [ -n "$USER_KEYCHAINS" ] && [ "$now" != "$USER_KEYCHAINS" ] && [ "${#USER_KEYCHAIN_ITEMS[@]}" -gt 0 ]; then
    security list-keychains -d user -s "${USER_KEYCHAIN_ITEMS[@]}" >/dev/null 2>&1 || true
  fi
}

# On exit: remove the temporary dir; if this run failed midway, delete only what it created.
cleanup_certificate() {
  local rc=$?
  if [ "$rc" -ne 0 ]; then
    if [ "$_CERT_MADE_KC" = 1 ]; then
      security delete-keychain "$SIGN_KEYCHAIN" >/dev/null 2>&1 || true
    fi
    if [ "$_CERT_MADE_PW" = 1 ]; then
      rm -f "$SIGN_PASSWORD_FILE"
    fi
  fi
  if [ -n "$_CERT_TMP" ]; then
    rm -rf "$_CERT_TMP"
  fi
  restore_user_keychains
}

# Creates the local self-signed code-signing certificate (RSA 2048, 10 years) and its keychain, once.
# An existing keychain is never replaced. Everything lives in $SIGN_DIR, which is private (700) and not for git;
# the password is random, stored in a 600 file, and never printed. The default keychain and login.keychain-db are
# never touched: every security command gets the keychain path explicitly.
create_certificate() {
  if [ -e "$SIGN_KEYCHAIN" ]; then
    echo "signing keychain already exists, not replaced: $SIGN_KEYCHAIN" >&2
    return 0
  fi
  if [ -d "$SIGN_DIR" ] && [ -n "$(ls -A "$SIGN_DIR")" ]; then
    echo "error: $SIGN_DIR already has other files and nothing was touched. Remove them by hand, then run 'cert' again." >&2
    exit 1
  fi

  umask 077
  mkdir -p "$SIGN_DIR"
  chmod 700 "$SIGN_DIR"
  save_user_keychains
  trap cleanup_certificate EXIT
  _CERT_TMP="$(mktemp -d "$SIGN_DIR/tmp.XXXXXX")"

  /usr/bin/openssl rand -hex 32 > "$SIGN_PASSWORD_FILE"
  chmod 600 "$SIGN_PASSWORD_FILE"
  _CERT_MADE_PW=1
  local pw ids enddate
  pw="$(cat "$SIGN_PASSWORD_FILE")"

  cat > "$_CERT_TMP/req.cnf" <<EOF
[req]
distinguished_name=dn
prompt=no
x509_extensions=v3
[dn]
CN=$SIGN_NAME
[v3]
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
EOF
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -keyout "$_CERT_TMP/key.pem" -out "$_CERT_TMP/cert.pem" \
    -days 3650 -config "$_CERT_TMP/req.cnf" >/dev/null 2>&1

  security create-keychain -p "$pw" "$SIGN_KEYCHAIN" >/dev/null
  _CERT_MADE_KC=1
  security set-keychain-settings "$SIGN_KEYCHAIN"
  security unlock-keychain -p "$pw" "$SIGN_KEYCHAIN"
  security import "$_CERT_TMP/key.pem" -k "$SIGN_KEYCHAIN" -T /usr/bin/codesign >/dev/null
  security import "$_CERT_TMP/cert.pem" -k "$SIGN_KEYCHAIN" >/dev/null
  security set-key-partition-list -S apple-tool:,apple: -s -k "$pw" "$SIGN_KEYCHAIN" >/dev/null 2>&1

  ids="$(security find-identity -p codesigning "$SIGN_KEYCHAIN" 2>/dev/null || true)"
  case "$ids" in
    *"\"$SIGN_NAME\""*) ;;
    *) echo "error: the certificate was not imported correctly" >&2; exit 1 ;;
  esac

  enddate="$(/usr/bin/openssl x509 -in "$_CERT_TMP/cert.pem" -noout -enddate)"
  security lock-keychain "$SIGN_KEYCHAIN"
  restore_user_keychains

  echo "signing keychain created: $SIGN_KEYCHAIN"
  echo "certificate: $SIGN_NAME, expires: ${enddate#notAfter=}"
  echo "$SIGN_DIR is private: do not share it or commit it to git."
}

# Fills SIGN_ARGS for codesign. With the local certificate, package adds the version to the designated requirement,
# so each version has its own and macOS asks for the permissions again. Without it: ad-hoc, which changes with every build.
setup_signing() {
  SIGN_ARGS=()
  SIGN_USED_CERT=0
  SIGN_HASH=""
  if [ ! -e "$SIGN_KEYCHAIN" ]; then
    SIGN_ARGS=(--sign -)
    echo "note: ad-hoc signature, macOS will ask for the permissions again after every build; run 'scripts/macos_build.sh cert' once to avoid it" >&2
    return 0
  fi

  local ids hash
  [ -r "$SIGN_PASSWORD_FILE" ] || { echo "error: missing $SIGN_PASSWORD_FILE" >&2; exit 1; }
  if ! security unlock-keychain -p "$(cat "$SIGN_PASSWORD_FILE")" "$SIGN_KEYCHAIN" >/dev/null 2>&1; then
    echo "error: cannot unlock $SIGN_KEYCHAIN" >&2
    exit 1
  fi
  ids="$(security find-identity -p codesigning "$SIGN_KEYCHAIN" 2>/dev/null || true)"
  hash="$(printf '%s\n' "$ids" | awk -v n="\"$SIGN_NAME\"" 'index($0, n) { print $2; exit }')"
  if [ -z "$hash" ]; then
    echo "error: identity '$SIGN_NAME' not found in $SIGN_KEYCHAIN" >&2
    exit 1
  fi

  SIGN_ARGS=(--keychain "$SIGN_KEYCHAIN" --timestamp=none --sign "$hash")
  SIGN_HASH="$hash"
  SIGN_USED_CERT=1
}

# codesign only finds the signing keychain when it is in the search list, so it is added right before the
# first codesign and removed by end_signing. The rest of the time other apps never see it.
begin_signing() {
  [ "$SIGN_USED_CERT" = 1 ] || return 0
  security unlock-keychain -p "$(cat "$SIGN_PASSWORD_FILE")" "$SIGN_KEYCHAIN" >/dev/null 2>&1 || {
    echo "error: cannot unlock $SIGN_KEYCHAIN" >&2
    exit 1
  }
  save_user_keychains
  trap restore_user_keychains EXIT
  security list-keychains -d user -s "${USER_KEYCHAIN_ITEMS[@]+"${USER_KEYCHAIN_ITEMS[@]}"}" "$SIGN_KEYCHAIN"
}

# Restores the search list FIRST, then locks the signing keychain.
end_signing() {
  [ "$SIGN_USED_CERT" = 1 ] || return 0
  restore_user_keychains
  security lock-keychain "$SIGN_KEYCHAIN" || true
}

case "${1:-}" in
  env)
    mkdir -p "$(dirname "$MAMBA")"
    fetch "$MAMBA" "https://github.com/mamba-org/micromamba-releases/releases/download/$MICROMAMBA_VERSION/micromamba-osx-arm64" "$MICROMAMBA_SHA256"
    chmod +x "$MAMBA"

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
        fetch "$MINIUPNPC_TAG.tar.gz" "https://github.com/miniupnp/miniupnp/archive/refs/tags/$MINIUPNPC_TAG.tar.gz" "$MINIUPNPC_SHA256"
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
    require_version package
    # First, so a missing or broken keychain fails before anything is built.
    setup_signing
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
    # The linker's debug map lists the path of every object file; -S drops only those entries, not the symbols.
    strip -S "$APP/Contents/MacOS/sunshine"
    # Must run before signing: rewriting the bytes invalidates the signature.
    relocate_dylibs

    # Never publish a package with personal paths: a file that still contains $HOME/ stops the package here.
    # Regular files only (no symlinks), each listed once.
    personal="$(find "$APP" -type f -exec env LC_ALL=C grep -laF "$HOME/" {} + 2>/dev/null | sed "s|^$APP/|  |" || true)"
    if [ -n "$personal" ]; then
      echo "error: these files of the app still contain the home path $HOME/:" >&2
      echo "$personal" >&2
      exit 1
    fi

    # Signing (setup_signing): the local certificate if it exists, otherwise ad-hoc. Dylibs first, then the bundle.
    # With the certificate, the app carries its version in the designated requirement (see setup_signing).
    shopt -s nullglob
    dylibs=("$APP/Contents/Frameworks/"*.dylib)
    shopt -u nullglob
    begin_signing
    if [ "${#dylibs[@]}" -gt 0 ]; then
      codesign --force "${SIGN_ARGS[@]}" "${dylibs[@]}"
    fi
    if [ "$SIGN_USED_CERT" = 1 ]; then
      bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist" 2>/dev/null || true)"
      app_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist" 2>/dev/null || true)"
      if [ -z "$bundle_id" ] || [ -z "$app_version" ]; then
        echo "error: cannot read CFBundleIdentifier or CFBundleShortVersionString from $APP/Contents/Info.plist" >&2
        exit 1
      fi
      codesign --force "${SIGN_ARGS[@]}" --requirements "=designated => identifier \"$bundle_id\" and certificate leaf = H\"$SIGN_HASH\" and info[CFBundleShortVersionString] = \"$app_version\"" "$APP"
    else
      codesign --force "${SIGN_ARGS[@]}" "$APP"
    fi
    end_signing
    codesign --verify --strict --verbose=2 "$APP"
    if [ "$SIGN_USED_CERT" = 1 ]; then
      # The requirement must name the certificate and the version: each version gets its own, so macOS asks for the permissions again.
      designated="$(codesign -d -r- "$APP" 2>&1)"
      case "$designated" in
        *certificate*CFBundleShortVersionString*\"$app_version\"*) ;;
        *) echo "error: the designated requirement does not name the certificate and the version: $designated" >&2; exit 1 ;;
      esac
    fi

    DMG_ROOT="$BUILD/dmgroot"
    rm -rf "$DMG_ROOT" && mkdir -p "$DMG_ROOT" "$OUT_DIR"
    ditto "$APP" "$DMG_ROOT/$APP_NAME.app"
    ln -s /Applications "$DMG_ROOT/Applications"
    rm -f "$DMG"
    hdiutil create -volname "$APP_NAME" -srcfolder "$DMG_ROOT" -fs HFS+ -format UDZO -ov "$DMG"
    hdiutil verify "$DMG"
    echo "DMG: $DMG"
    ;;

  cert)
    create_certificate
    ;;

  all)
    require_version all
    for m in env submodules cmake build package; do
      "$0" "$m"
    done
    ;;

  *)
    sed -n 3p "$0" | sed 's/^# //' >&2
    exit 1
    ;;
esac
