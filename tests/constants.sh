#!/bin/sh
# Values that live in more than one language must agree.
set -eu
cd "$(dirname "$0")/.."
fail() { echo "FAIL: $*" >&2; exit 1; }
h() { sed -n "s/^#define $1 \([0-9.]*\).*/\1/p" core/include/noiiise.h; }
js() { sed -n "s/^var $1 = \([0-9.]*\).*/\1/p" Playback.js; }
[ "$(h NZ_VOLUME_MINIMUM)" = "$(js VOLUME_MINIMUM)" ] || fail "volume minimum"
[ "$(h NZ_VOLUME_DEFAULT)" = "$(js VOLUME_DEFAULT)" ] || fail "default volume"
[ "$(h NZ_BRIGHTNESS_DEFAULT)" = "$(js BRIGHTNESS_DEFAULT)" ] || fail "default brightness"
grep -q "const float grainCycle = $(js GRAIN_CYCLE).0;" shaders/field.glsl || fail "grain cycle"
echo "constants: ok"
