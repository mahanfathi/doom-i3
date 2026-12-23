# Headless test image for spark-desktop: the same apt packages as setup-system.sh,
# plus Xvfb/Mesa/dev tools so configs can be validated and screenshotted.
#   docker build -t spark-desktop-test -f test/Dockerfile .
FROM ubuntu:24.04
ENV DEBIAN_FRONTEND=noninteractive TZ=America/Toronto LANG=C.UTF-8 LC_ALL=C.UTF-8
COPY packages.txt /tmp/packages.txt
# Keep man pages and /usr/share/doc (the minimised image strips them) so the
# exact upstream docs for these versions can be read inside the container.
RUN rm -f /etc/dpkg/dpkg.cfg.d/excludes \
 && apt-get update \
 && apt-get install -y --no-install-recommends \
      $(grep -vE '^\s*(#|$)' /tmp/packages.txt | awk '{print $1}') \
      man-db less file procps psmisc curl ca-certificates sudo \
      xvfb xauth dbus-x11 dbus-user-session at-spi2-core \
      libgl1-mesa-dri libglx-mesa0 libegl-mesa0 libgles2 mesa-utils \
      fontconfig fonts-dejavu-core x11-apps xterm \
      python3 shellcheck tmux zsh ffmpeg \
 && rm -rf /var/lib/apt/lists/* \
 && if [ -f /usr/bin/man.REAL ]; then rm -f /usr/bin/man && dpkg-divert --quiet --remove --rename /usr/bin/man; fi
# tester is uid 1999, a uid the host user does not have: without user namespaces the
# kernel counts per-uid limits (inotify instances: 128) across the host and every
# container, so a test session as uid 1000 ate into the desktop user's own budget, and the
# host's `pgrep -u 1000` saw the tests' picom, polybar and i3lock. test/entry.sh hands
# the repo copy and /out to tester for a run and back to the host user afterwards.
RUN (id -u ubuntu >/dev/null 2>&1 && userdel -r ubuntu) || true \
 && useradd -m -u 1999 -s /bin/bash tester \
 && mkdir -p /run/user/1999 && chown tester:tester /run/user/1999 && chmod 700 /run/user/1999
USER tester
ENV HOME=/home/tester XDG_RUNTIME_DIR=/run/user/1999 USER=tester
WORKDIR /home/tester
