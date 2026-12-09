#!/bin/sh
# The engine's protocol, on Linux, with a stand-in pw-cat that records its
# arguments and how many bytes it was fed. Usage: tests/engine.sh ENGINE
set -eu
engine=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
work=$(mktemp -d "${TMPDIR:-/tmp}/noiiise-engine-test.XXXXXX")
cleanup() { [ -n "$work" ] && [ -d "$work" ] && rm -r -- "$work"; }
trap cleanup EXIT

mkdir "$work/bin"
cat > "$work/bin/pw-cat" <<'FAKE'
#!/bin/sh
printf '%s\n' "$@" > "$NOIIISE_TEST_DIR/args"
n=$(ls "$NOIIISE_TEST_DIR" | grep -c '^bytes' || true)
wc -c > "$NOIIISE_TEST_DIR/bytes.$n"
FAKE
chmod +x "$work/bin/pw-cat"

fail() { echo "FAIL: $*" >&2; exit 1; }

# Offline render: one second of stereo float.
bytes=$(NOIIISE_SEED=1 "$engine" --stdout --play --seconds 1 | wc -c | tr -d ' ')
[ "$bytes" = 384000 ] || fail "--stdout rendered $bytes bytes"

# Live: play, change, pause (fades and closes), play again, quit.
{
  sleep 0.3; echo "volume 0.4"; echo "brightness 0.7"; echo play
  sleep 0.6; echo pause
  sleep 0.6; echo play
  sleep 0.4; echo bogus; echo quit
} | PATH="$work/bin:$PATH" NOIIISE_TEST_DIR="$work" "$engine" > "$work/events"

grep -q '"event":"ready"' "$work/events" || fail "no ready event"
# The pause closes the stream once its fade ends; quitting fades and closes the second.
sequence=$(grep -o '"open":[a-z]*' "$work/events" | tr '\n' ' ')
[ "$sequence" = '"open":true "open":false "open":true "open":false ' ] || fail "stream sequence: $sequence"
grep -q '"message":"unknown command"' "$work/events" || fail "bogus command not reported"
grep -qx -- '--format=f32' "$work/args" || fail "pw-cat not asked for float"
grep -q 'application.name = "Noiiise"' "$work/args" || fail "stream not named"
fed=$(tr -d ' ' < "$work/bytes.0")
# The stand-in reads as fast as it can (real pw-cat paces it), so only check it was fed.
[ "$fed" -gt 150000 ] || fail "first stream got $fed bytes"

# No pw-cat at all: an error and a stop, not a spin.
mkdir "$work/empty"
{ echo play; sleep 0.5; } | PATH="$work/empty" "$engine" > "$work/missing" 2>&1 || true
grep -q 'pw-cat was not found' "$work/missing" || fail "missing pw-cat not reported"
grep -q '"event":"stopped"' "$work/missing" || fail "missing pw-cat did not stop playback"

# SIGTERM while playing fades out and exits promptly.
{ echo play; sleep 5; } | PATH="$work/bin:$PATH" NOIIISE_TEST_DIR="$work" "$engine" > "$work/term" &
pid=$!
sleep 0.4
kill -TERM "$pid"
# Gone within a second (wait would also wait for the sleep feeding its stdin).
for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
! kill -0 "$pid" 2>/dev/null || fail "SIGTERM took too long"
grep -q '"open":false' "$work/term" || fail "SIGTERM did not close the stream"

# Malformed values are refused, not half read.
{ echo "volume 0.8oops"; echo "mono garbage"; echo quit; } | PATH="$work/empty" "$engine" > "$work/malformed"
[ "$(grep -c '"message":"unknown command"' "$work/malformed")" = 2 ] || fail "malformed commands accepted"

# A pause leaves no zombie behind while the engine idles.
mkfifo "$work/idle"
PATH="$work/bin:$PATH" NOIIISE_TEST_DIR="$work" "$engine" < "$work/idle" > "$work/idle-events" &
pid=$!
exec 3> "$work/idle"
echo play >&3; sleep 0.4; echo pause >&3; sleep 0.6
zombies=$(ps -o stat= --ppid "$pid" 2>/dev/null | grep -c Z || true)
[ "$zombies" = 0 ] || fail "paused engine keeps $zombies zombie(s)"
exec 3>&-
wait "$pid"

# A pw-cat that stops reading neither keeps the engine from leaving nor outlives it.
mkdir "$work/stall"
cat > "$work/stall/pw-cat" <<'FAKE'
#!/bin/sh
echo $$ > "$NOIIISE_TEST_DIR/stalled.pid"
exec sleep 30
FAKE
chmod +x "$work/stall/pw-cat"
{ echo play; sleep 0.4; echo quit; sleep 5; } | PATH="$work/stall:$PATH" NOIIISE_TEST_DIR="$work" "$engine" > /dev/null &
pid=$!
sleep 0.5
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
! kill -0 "$pid" 2>/dev/null || fail "quit with a stalled pw-cat took too long"
! kill -0 "$(cat "$work/stalled.pid")" 2>/dev/null || fail "stalled pw-cat outlived quit"

# Killed outright, the engine still takes pw-cat with it.
rm -f "$work/stalled.pid"
{ echo play; sleep 5; } | PATH="$work/stall:$PATH" NOIIISE_TEST_DIR="$work" "$engine" > /dev/null &
pid=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$work/stalled.pid" ] && break; sleep 0.1; done
child=$(cat "$work/stalled.pid")
kill -KILL "$pid"
for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$child" 2>/dev/null || break; sleep 0.1; done
! kill -0 "$child" 2>/dev/null || fail "pw-cat outlived a killed engine"

echo "engine: ok"
