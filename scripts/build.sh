#!/bin/sh
# Builds everything generated in this repo, reproducibly, in a pinned Alpine
# container: the engine for x86_64 and aarch64 Linux (static musl), the
# WebAssembly DSP for the website, and the field shaders (.qsb + WebGL).
#
#   scripts/build.sh            build into place
#   scripts/build.sh --check    build into a scratch tree and fail if anything
#                               committed differs (what CI runs)
set -eu
cd "$(dirname "$0")/.."

IMAGE="alpine:3.24.4@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf"
VERSION="$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' manifest.json | head -n1)"

if [ "${NOIIISE_IN_CONTAINER:-}" != 1 ]; then
  exec docker run --rm -e NOIIISE_IN_CONTAINER=1 -v "$PWD":/src -w /src "$IMAGE" sh scripts/build.sh "$@"
fi

apk add -q --no-progress zig qt6-qtshadertools python3 >/dev/null

check=false
[ "${1:-}" = "--check" ] && check=true
out=.
if $check; then
  out=/tmp/noiiise-check
  rm -rf "$out"; mkdir -p "$out"
  cp -R . "$out/" 2>/dev/null || true
  cd "$out"
fi

CFLAGS="-O2 -std=c11 -ffp-contract=off -Wall -Wextra -Werror -Icore/include"
export ZIG_GLOBAL_CACHE_DIR=/tmp/zig-cache ZIG_LOCAL_CACHE_DIR=/tmp/zig-cache
export SOURCE_DATE_EPOCH=1765238400

mkdir -p bin site
for arch in x86_64 aarch64; do
  zig cc -target "$arch-linux-musl" $CFLAGS -static -s -DNOIIISE_VERSION="\"$VERSION\"" \
    -o "bin/noiiise-engine-$arch" engine/noiiise-engine.c engine/mpris.c core/src/noiiise.c
done
(cd bin && sha256sum noiiise-engine-x86_64 noiiise-engine-aarch64 > SHA256SUMS)

zig cc -target wasm32-wasi -O2 -std=c11 -ffp-contract=off -Wall -Wextra -Werror -Icore/include \
  -mexec-model=reactor -Wl,--strip-all -o site/noiiise.wasm core/src/web.c core/src/noiiise.c

python3 scripts/build-shaders.py /usr/lib/qt6/bin/qsb >/dev/null
python3 scripts/build-site.py >/dev/null

if $check; then
  status=0
  for f in bin/noiiise-engine-x86_64 bin/noiiise-engine-aarch64 bin/SHA256SUMS site/noiiise.wasm \
           shaders/clouds.frag.qsb shaders/grain.frag.qsb site/shaders/clouds.frag site/shaders/grain.frag \
           site/playback.js; do
    if ! cmp -s "$f" "/src/$f"; then echo "out of date: $f"; status=1; fi
  done
  [ $status = 0 ] && echo "generated files match their sources"
  exit $status
fi
echo "built $VERSION"
ls -l bin site/noiiise.wasm shaders/*.qsb
