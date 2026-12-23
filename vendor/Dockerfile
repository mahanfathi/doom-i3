# spark-desktop vendored builds: two binaries that apt (Ubuntu 24.04) only has in
# older or plainer versions. Built for this exact distro and CPU (noble, arm64), so
# the results link against the same system libraries the host already has.
#
#   picom v13          apt has 10.2, which has no animations. v12+ adds animated
#                      open/close/workspace/tiling transitions and window rules.
#   i3lock-color 2.13  apt's i3lock draws a fixed-colour ring and nothing else;
#                      the -color fork adds a themed ring, clock, blur and text.
#
# Sources are pinned to the release commits below (annotated tags v13 and
# 2.13.c.5 dereferenced on 2026-12-22). vendor/build.sh drives this file.
#
# picom gets spark-desktop's own patches from vendor/patches on top of the release:
#   picom-dock-over-shadows.patch  windows' shadows fade out behind the bar, not over it
#   picom-shadow-spread.patch  a `shadow-spread` option, so the focused window's glow
#                              wraps its rounded corners as strongly as its edges.
# A config that sets shadow-spread still runs on an unpatched v13 (picom ignores keys it
# does not know); only the corners lose their glow.

FROM ubuntu:24.04

ARG DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates git build-essential pkg-config meson ninja-build cmake \
      # picom
      libconfig-dev libdbus-1-dev libegl-dev libev-dev libgl-dev libepoxy-dev \
      libpcre2-dev libpixman-1-dev libx11-dev libx11-xcb-dev libxext-dev uthash-dev \
      libxcb1-dev libxcb-composite0-dev libxcb-damage0-dev libxcb-glx0-dev \
      libxcb-image0-dev libxcb-present-dev libxcb-randr0-dev libxcb-render0-dev \
      libxcb-render-util0-dev libxcb-shape0-dev libxcb-sync-dev libxcb-util-dev \
      libxcb-xfixes0-dev \
      # i3lock-color
      autoconf automake libxcb-xkb-dev libxcb-xinerama0-dev libxcb-xrm-dev \
      libxkbcommon-dev libxkbcommon-x11-dev libcairo2-dev libjpeg-turbo8-dev \
      libpam0g-dev libgif-dev libfontconfig-dev \
    && rm -rf /var/lib/apt/lists/*

ARG PICOM_COMMIT=d87a5ba3af7a9ee3c4e040ee29b2dea7e9e46317
ARG I3LOCK_COLOR_COMMIT=7b2badbb407ef5fce1eb338a98974ad5f70e226e

RUN git clone https://github.com/yshui/picom.git /src/picom \
 && cd /src/picom \
 && git checkout --quiet "$PICOM_COMMIT" \
 && git submodule update --init --recursive

RUN git clone https://github.com/Raymo111/i3lock-color.git /src/i3lock-color \
 && cd /src/i3lock-color \
 && git checkout --quiet "$I3LOCK_COLOR_COMMIT" \
 && autoreconf -fi \
 && mkdir build && cd build \
 && ../configure --prefix=/usr --sysconfdir=/etc --disable-sanitizers \
 && make -j"$(nproc)" \
 && strip i3lock

# Patches last, so changing one rebuilds only picom.
COPY patches/ /patches/
RUN cd /src/picom \
 && for p in /patches/picom-*.patch; do git apply --verbose "$p" || exit 1; done \
 && meson setup --buildtype=release -Dwith_docs=false build \
 && ninja -C build \
 && strip build/src/picom \
 && ./build/src/picom --help | grep -q -- '--shadow-spread'

RUN mkdir -p /dist \
 && cp /src/picom/build/src/picom /dist/picom \
 && cp /src/i3lock-color/build/i3lock /dist/i3lock-color \
 && printf 'picom %s + %s\ni3lock-color %s\n' "$PICOM_COMMIT" "$(cd /patches && echo picom-*.patch)" \
      "$I3LOCK_COLOR_COMMIT" > /dist/VERSIONS \
 && chmod 0755 /dist/picom /dist/i3lock-color && chmod 0644 /dist/VERSIONS
