.pragma library
// The field's clocks and the shared control math, ported from the iOS app's
// NoiseFieldPlayback.swift and NoiseVolume.swift. Used by the Omarchy plugin
// and, with the pragma line stripped, by the website (site/playback.js is
// generated from this file by scripts/build-site.py).
//
// The sand has two kinds of energy: how fast the clouds roll, and how
// restless the grains inside them are. Both follow the noise, the grains much
// more steeply, so deep noise is slow clouds of quiet grains and bright noise
// lively clouds of busy ones. Both ease to rest on pause, and `life` follows:
// paused, the field lies spent (ashen, dim and flat).

// Mirrors core/include/noiiise.h; tests/constants.sh checks they agree.
var VOLUME_MINIMUM = 0.01
var VOLUME_DEFAULT = 0.6
var BRIGHTNESS_DEFAULT = 0.1
// Must match grainCycle in shaders/field.glsl.
var GRAIN_CYCLE = 1024
// Seconds to come alive with the sound, and to die down after it.
var WAKE_TIME = 0.7
var REST_TIME = 1.1

function clampVolume(value) {
  value = Number(value)
  if (!isFinite(value)) return VOLUME_DEFAULT
  return Math.min(1, Math.max(VOLUME_MINIMUM, value))
}

function clampBrightness(value) {
  value = Number(value)
  if (!isFinite(value)) return BRIGHTNESS_DEFAULT
  return Math.min(1, Math.max(0, value))
}

function create() {
  return { time: 0, grainPhase: 0, speed: 0, grainRate: 0, lifePosition: 0, lifeTarget: 0 }
}

// 0 paused, 1 playing, eased between them.
function life(clock) {
  var p = clock.lifePosition
  return p * p * (3 - 2 * p)
}

function isSettling(clock) {
  return clock.speed > 0.0001 || clock.grainRate > 0.001 || clock.lifePosition !== clock.lifeTarget
}

// Grain phase wrapped so float shaders stay exact in long sessions.
function shaderGrainPhase(clock) {
  return clock.grainPhase % GRAIN_CYCLE
}

// Clouds a little livelier at the deep end, over three times at the bright end.
function cloudActivity(brightness) {
  return 1.4 * Math.pow(2.5, clampBrightness(brightness))
}

// Motion stops at once, and the field shows the state it is in.
function suspend(clock, playing) {
  clock.speed = 0
  clock.grainRate = 0
  clock.lifeTarget = playing ? 1 : 0
  clock.lifePosition = clock.lifeTarget
}

// `animates` is false with reduced motion: the clocks stay still, and the
// field still shows whether noise is playing.
function advance(clock, delta, playing, animates, brightness, volume) {
  if (!animates) { suspend(clock, playing); return }
  if (!isFinite(delta) || delta <= 0) return
  var dt = Math.min(delta, 0.1)
  var level = clampVolume(volume)
  var b = clampBrightness(brightness)
  var target = playing ? (0.22 + level * 0.22) * cloudActivity(b) : 0
  // Integrate rates rather than multiply elapsed time: no phase jumps.
  var targetGrainRate = playing ? 0.55 * Math.pow(8, b) * (0.55 + level * 0.55) : 0
  var cloudResponseTime = playing ? 0.4 : 0.07
  var response = 1 - Math.exp(-dt / cloudResponseTime)
  clock.time += target * dt + (clock.speed - target) * cloudResponseTime * response
  clock.speed += (target - clock.speed) * response
  var grainResponseTime = playing ? 0.18 : 0.07
  var grainResponse = 1 - Math.exp(-dt / grainResponseTime)
  clock.grainPhase += targetGrainRate * dt + (clock.grainRate - targetGrainRate) * grainResponseTime * grainResponse
  clock.grainRate += (targetGrainRate - clock.grainRate) * grainResponse
  if (clock.grainPhase > GRAIN_CYCLE * 64) clock.grainPhase -= GRAIN_CYCLE * 32
  clock.lifeTarget = playing ? 1 : 0
  clock.lifePosition = playing
    ? Math.min(1, clock.lifePosition + dt / WAKE_TIME)
    : Math.max(0, clock.lifePosition - dt / REST_TIME)
  if (!playing && !isSettling(clock)) suspend(clock, false)
}

// --- words --------------------------------------------------------------------

// Where the tone sits, in one word: the panel, the website and the media
// player's track name all say it the same way.
function describe(brightness) {
  var b = clampBrightness(brightness)
  if (b < 0.2) return "deep"
  if (b < 0.45) return "warm"
  if (b < 0.7) return "soft"
  return "bright"
}

// The media player's track name: "Deep noise".
function trackTitle(brightness) {
  var word = describe(brightness)
  return word.charAt(0).toUpperCase() + word.substring(1) + " noise"
}

// --- theme ------------------------------------------------------------------

function hexChannel(hex, index) {
  return parseInt(hex.substr(1 + index * 2, 2), 16) / 255
}

function parseHex(value) {
  var match = /^#?([0-9a-fA-F]{6})/.exec(String(value || "").trim())
  if (!match) return null
  var hex = "#" + match[1]
  return [hexChannel(hex, 0), hexChannel(hex, 1), hexChannel(hex, 2)]
}

function mixRgb(a, b, t) {
  return [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t]
}

// colors.toml → { warm, cool } as [r, g, b]. Warm leans amber and rose (the
// theme's yellow toward its red); cool leans steel and lavender (its blue
// toward its magenta), as the app's field does at its two ends.
function themeTints(colorsToml, fallbackWarm, fallbackCool) {
  var named = {}
  var lines = String(colorsToml || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var match = /^\s*([A-Za-z0-9_-]+)\s*=\s*["']?(#[0-9A-Fa-f]{6})/.exec(lines[i])
    if (match) named[match[1]] = parseHex(match[2])
  }
  var yellow = named.color3 || named.yellow
  var red = named.color1 || named.red
  var blue = named.color4 || named.blue
  var magenta = named.color5 || named.magenta
  var warm = yellow && red ? mixRgb(yellow, red, 0.35) : (yellow || red || fallbackWarm)
  var cool = blue && magenta ? mixRgb(blue, magenta, 0.3) : (blue || magenta || fallbackCool)
  return { warm: warm, cool: cool }
}
