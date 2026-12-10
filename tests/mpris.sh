#!/bin/sh
# The engine as an MPRIS player, on a private session bus. Usage:
#   tests/mpris.sh ENGINE
# Needs dbus-run-session, dbus-send and dbus-monitor; skips without them
# unless NOIIISE_REQUIRE_DBUS=1 (CI).
set -eu
engine=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
for tool in dbus-run-session dbus-send dbus-monitor; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    [ "${NOIIISE_REQUIRE_DBUS:-}" = 1 ] && { echo "FAIL: $tool is missing" >&2; exit 1; }
    echo "mpris: skipped (no $tool)"; exit 0
  fi
done
work=$(mktemp -d "${TMPDIR:-/tmp}/noiiise-mpris-test.XXXXXX")
cleanup() { [ -n "$work" ] && [ -d "$work" ] && rm -r -- "$work"; }
trap cleanup EXIT
mkdir "$work/bin"
printf '#!/bin/sh\nexec cat > /dev/null\n' > "$work/bin/pw-cat"
chmod +x "$work/bin/pw-cat"

export ENGINE="$engine" WORK="$work" PATH="$work/bin:$PATH"
dbus-run-session -- sh -eu <<'SESSION'
fail() { echo "FAIL: $*" >&2; exit 1; }
mkfifo "$WORK/in"
"$ENGINE" --mpris < "$WORK/in" > "$WORK/events" &
engine_pid=$!
exec 3> "$WORK/in"
dbus-monitor --session "type='signal',interface='org.freedesktop.DBus.Properties',member='PropertiesChanged'" > "$WORK/signals" 2>/dev/null &
monitor=$!
echo "title Deep noise" >&3
echo "volume 0.4" >&3
D="dbus-send --session --print-reply --dest=org.mpris.MediaPlayer2.noiiise /org/mpris/MediaPlayer2"
get() { $D org.freedesktop.DBus.Properties.Get string:org.mpris.MediaPlayer2"$1" string:"$2" | tail -n 1; }
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  get .Player PlaybackStatus > /dev/null 2>&1 && break; sleep 0.1
done

get .Player PlaybackStatus | grep -q '"Paused"' || fail "not Paused at start"
get "" Identity | grep -q '"Noiiise"' || fail "Identity"
get .Player Volume | grep -q 'double 0.4' || fail "Volume"
$D org.freedesktop.DBus.Properties.GetAll string:org.mpris.MediaPlayer2.Player | grep -q '"Deep noise"' || fail "title in Metadata"
$D org.freedesktop.DBus.Introspectable.Introspect | grep -q 'org.mpris.MediaPlayer2.Player' || fail "Introspect"

# Requests go to the shell as events; the player only shows what it sends back.
$D org.mpris.MediaPlayer2.Player.PlayPause > /dev/null
$D org.mpris.MediaPlayer2.Player.Pause > /dev/null
$D org.mpris.MediaPlayer2.Raise > /dev/null
$D org.freedesktop.DBus.Properties.Set string:org.mpris.MediaPlayer2.Player string:Volume variant:double:0.25 > /dev/null
! $D org.mpris.MediaPlayer2.Player.Bogus > /dev/null 2>&1 || fail "an unknown method succeeded"
! $D org.mpris.MediaPlayer2.Player.Pause string:x > /dev/null 2>&1 || fail "Pause with an argument succeeded"
$D org.freedesktop.DBus.Peer.Ping > /dev/null || fail "Ping"
sleep 0.2
grep -q '"action":"toggle"' "$WORK/events" || fail "PlayPause did not reach the shell"
grep -q '"action":"pause"' "$WORK/events" || fail "Pause did not reach the shell"
grep -q '"action":"raise"' "$WORK/events" || fail "Raise did not reach the shell"
grep -q '"action":"volume","value":0.2500' "$WORK/events" || fail "Volume did not reach the shell"
get .Player PlaybackStatus | grep -q '"Paused"' || fail "a request changed the state by itself"

# A title in any language survives; bytes that aren't UTF-8 don't reach the bus.
echo "title Café ruído" >&3
sleep 0.2
$D org.freedesktop.DBus.Properties.Get string:org.mpris.MediaPlayer2.Player string:Metadata | grep -q 'Café ruído' || fail "UTF-8 title"
printf 'title bad \377 byte\n' >&3
sleep 0.2
$D org.freedesktop.DBus.Properties.Get string:org.mpris.MediaPlayer2.Player string:Metadata | grep -q 'bad ? byte' || fail "invalid UTF-8 title"

echo play >&3
sleep 0.3
get .Player PlaybackStatus | grep -q '"Playing"' || fail "not Playing after play"
grep -q '"Playing"' "$WORK/signals" || fail "no PropertiesChanged for Playing"

echo quit >&3
exec 3>&-
wait "$engine_pid"
kill "$monitor" 2>/dev/null || true
SESSION
echo "mpris: ok"
