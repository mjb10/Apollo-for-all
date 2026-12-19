#!/bin/bash
# Build Apollo inside the apollo-dev container (repo at /work/apollo, branch master) and package the AppImage into /out.
# Usage: scripts/apollo-dev-build.sh libva|cmake|build|build-tests|test [gtest-filter]|package
# Install it in the container with: ln -sfn /work/apollo/scripts/apollo-dev-build.sh /opt/apollo-tools/build.sh
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
REPO=/work/apollo
export BRANCH=master BUILD_VERSION="" COMMIT="$(git -C "$REPO" rev-parse --short HEAD)"
ARGS=(--appimage-build --skip-cleanup --skip-package --ubuntu-test-repo --sudo-off
      --publisher-name= --publisher-website= --publisher-issue-url=)
cd "$REPO"
mkdir -p build
# CUDA lives in /opt/cuda (installed by linux_build.sh --step=deps, trimmed to what nvcc needs).
[ -e build/cuda ] || ln -s /opt/cuda build/cuda

# Install Debian packages only if they are missing (apt lists are deleted to save disk space).
need_pkg() {
  local missing=()
  for p in "$@"; do dpkg -s "$p" >/dev/null 2>&1 || missing+=("$p"); done
  [ ${#missing[@]} -eq 0 ] && return 0
  apt-get update -qq && apt-get install -y "${missing[@]}" >/dev/null
}

case "${1:-}" in
  libva)
    # AppImage needs a recent libva (DRM + X11 backends: the prebuilt FFmpeg links libva-x11), like the upstream AppImage CI.
    LIBVA_VERSION=2.24.1
    need_pkg libx11-xcb-dev libxcb-dri3-dev
    mkdir -p /opt/src/libva && cd /opt/src/libva
    [ -f libva-$LIBVA_VERSION.tar.bz2 ] || wget -q https://github.com/intel/libva/releases/download/$LIBVA_VERSION/libva-$LIBVA_VERSION.tar.bz2
    rm -rf libva-$LIBVA_VERSION && tar -xjf libva-$LIBVA_VERSION.tar.bz2 && cd libva-$LIBVA_VERSION
    ./configure --prefix=/usr --libdir=/usr/lib/x86_64-linux-gnu --enable-drm --enable-x11 --disable-glx --disable-wayland >/dev/null
    make -j"$(nproc)" >/dev/null && make install >/dev/null
    pkg-config --modversion libva libva-drm
    ;;
  cmake)
    bash scripts/linux_build.sh --step=cmake "${ARGS[@]}"
    bash scripts/linux_build.sh --step=validation "${ARGS[@]}"
    ;;
  build)
    bash scripts/linux_build.sh --step=build "${ARGS[@]}"
    ;;
  build-tests)
    cmake -DBUILD_TESTS=ON build >/dev/null
    ninja -C build test_sunshine
    ;;
  test)
    cd build/tests
    export DISPLAY=:1
    (Xvfb :1 -screen 0 1024x768x24 >/dev/null 2>&1 &)
    sleep 1
    ./test_sunshine --gtest_color=no ${2:+--gtest_filter="$2"}
    ;;
  package)
    cd build
    rm -rf AppDir ./*.AppImage
    DESTDIR=AppDir cmake --install .   # install only; does not build the test target
    cp -f ../packaging/linux/AppImage/AppRun ./AppDir/
    chmod +x ./AppDir/AppRun
    need_pkg libgtk-3-dev librsvg2-dev
    [ -f linuxdeploy-x86_64.AppImage ] || wget -q https://github.com/linuxdeploy/linuxdeploy/releases/download/continuous/linuxdeploy-x86_64.AppImage
    [ -f linuxdeploy-plugin-gtk.sh ] || wget -q https://raw.githubusercontent.com/linuxdeploy/linuxdeploy-plugin-gtk/master/linuxdeploy-plugin-gtk.sh
    chmod +x linuxdeploy-x86_64.AppImage linuxdeploy-plugin-gtk.sh
    cp -f ../apollo.svg ./sunshine.svg   # the AppImage .desktop says Icon=sunshine
    need_pkg librsvg2-bin
    rsvg-convert -w 256 -h 256 ../apollo.svg -o ./sunshine.png   # PNG for .DirIcon
    export DEPLOY_GTK_VERSION=3 PATH="$PWD:$PATH"
    # The host registers AppImages in binfmt_misc (NixOS), and that interpreter does not exist in the
    # container, so never execute an AppImage here: extract linuxdeploy's squashfs and run its AppRun.
    if [ ! -x linuxdeploy-root/AppRun ]; then
      need_pkg squashfs-tools
      off=$(python3 -c "import struct;d=open('linuxdeploy-x86_64.AppImage','rb').read(64);o=struct.unpack_from('<Q',d,0x28)[0];e,n=struct.unpack_from('<HH',d,0x3A);print(o+e*n)")
      rm -rf linuxdeploy-root && unsquashfs -q -o "$off" -d linuxdeploy-root linuxdeploy-x86_64.AppImage >/dev/null
    fi
    ./linuxdeploy-root/AppRun --appdir ./AppDir --plugin gtk \
      --executable ./sunshine --icon-file ./sunshine.png \
      --desktop-file ./dev.lizardbyte.app.Sunshine.desktop --output appimage
    out=$(ls -1 ./*.AppImage | grep -v linuxdeploy-x86_64 | head -1)
    cp -f "$out" /out/Apollo-x86_64.AppImage
    chmod 755 /out/Apollo-x86_64.AppImage
    chown "${HOST_UID}:${HOST_GID}" /out/Apollo-x86_64.AppImage
    ls -la /out
    ;;
  *) echo "usage: $0 libva|cmake|build|build-tests|test [gtest-filter]|package"; exit 1 ;;
esac
