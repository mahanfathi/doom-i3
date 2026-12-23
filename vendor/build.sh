#!/usr/bin/env bash
# Build the vendored binaries (picom v13, i3lock-color) inside Docker and copy them
# to vendor/bin. No sudo and nothing installed on the host: their runtime libraries
# come from the apt packages in packages.txt, which setup-system.sh installs.
# Rerun after an Ubuntu release upgrade or a change in vendor/patches. Delete vendor/bin to fall back to the apt
# picom / i3lock: spark-compositor and spark-lock use these only if they run.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
img=spark-desktop-vendor

docker build -t "$img" -f "$here/Dockerfile" "$here"
mkdir -p "$here/bin"
# --remove-destination: a picom that is running cannot be overwritten ("Text file busy")
docker run --rm --user "$(id -u):$(id -g)" -v "$here/bin:/out" "$img" \
  sh -c 'cp --remove-destination /dist/picom /dist/i3lock-color /dist/VERSIONS /out/'

echo "vendor/bin:"
ls -l "$here/bin"
missing=$(ldd "$here/bin/picom" "$here/bin/i3lock-color" 2>/dev/null | grep 'not found' || true)
if [ -n "$missing" ]; then
  echo "missing runtime libraries (setup-system.sh installs them):"
  echo "$missing" | sort -u
fi
if pgrep -u "$(id -u)" -x picom >/dev/null 2>&1; then
  echo "The desktop still runs the picom it started with; switch it over with:  spark-compositor reload"
fi
