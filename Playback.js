.pragma library
// The field's clocks and the shared control math, ported from the iOS app's
// NoiseFieldPlayback.swift and NoiseVolume.swift (without its first-open guide). Used by the Omarchy plugin
// and, with the pragma line stripped, by the website (site/playback.js is
// generated from this file by scripts/build-site.py).
//
// The sand has two kinds of energy: how fast the clouds roll, and how
// restless the grains inside them are. Both follow the noise, the grains much
// more steeply, so deep noise is slow clouds of quiet grains and bright noise
// lively clouds of busy ones. Both ease to rest on pause, and `life` follows:
// paused, the sand drifts on slowly at `pausedPace` while the field lies
// spent (ashen, dim and flat).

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

// Coming alive or dying down, which wants smooth frames.
function isWaking(clock) {
  return clock.lifePosition !== clock.lifeTarget
}

// Overall pace of the sand, clouds and grain alike, in every state: raised
// most at the deep end, where the sand is slowest.
function pace(brightness) {
  return 1.5 * (1.25 - 0.15 * clampBrightness(brightness))
}

// The paused drift is raised further at the deep end, where it would
// otherwise look still.
function pausedBoost(brightness) {
  return 1.6 - 0.6 * clampBrightness(brightness)
}

// Share of the playing pace the paused sand drifts at: livelier on opening,
// before anything has played, and slower once paused after playing.
var OPENING_PACE = 0.3
var PAUSED_PACE = 0.12

// Grain phase wrapped so float shaders stay exact in long sessions.
function shaderGrainPhase(clock) {
  return clock.grainPhase % GRAIN_CYCLE
}

// Where the clouds are, for the shader: the seed and the drift `time` has
// carried them, as one offset per octave of each cloud layer, wrapped into
// the noise's period. The shader then never sees a large number, so the sand
// stays as fine after a night as in its first minute (float precision would
// otherwise coarsen it after some hours). The layers mirror cloudColor in
// shaders/field.glsl: octave n of a layer is turned and scaled n times.
var CLOUD_PERIOD = 1024  // cloudPeriod in shaders/field.glsl

function wrapCloud(value) {
  var wrapped = value % CLOUD_PERIOD
  return wrapped < 0 ? wrapped + CLOUD_PERIOD : wrapped
}

function cloudOctaves(x, y) {
  var out = []
  for (var n = 0; n < 4; n++) {
    out.push(wrapCloud(x), wrapCloud(y))
    var turned = 2.03 * (0.8 * x - 0.6 * y)
    y = 2.03 * (0.6 * x + 0.8 * y)
    x = turned
  }
  return out
}

// { warpA, warpB, flow: [8 numbers: octaves 0..3, x and y], mist: [x, y] }
function cloudOffsets(time, seed) {
  var t = time * 0.28
  var sx = seed, sy = seed * 0.6180339
  return {
    warpA: cloudOctaves(sx + t * 0.48 + 1.8, sy - t * 0.4 + 3.2),
    warpB: cloudOctaves(sx - t * 0.48 + 8.1, sy + t * 0.4 + 5.4),
    flow: cloudOctaves(sx * 1.55 + t * 0.09, sy * 1.55 - t * 0.23),
    mist: [wrapCloud(sx * 0.8 + 3.7), wrapCloud(sy * 0.8 + t * 0.12)]
  }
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

// `animates` is false where the field cannot move (the app passes it off
// screen): the clocks stay still, and the field still shows whether noise is
// playing. Reduced motion does not set it: the moving sand is the whole interface. `pausedPace` is what the paused
// sand drifts at (OPENING_PACE, PAUSED_PACE, or 0 to rest it completely).
function advance(clock, delta, playing, animates, brightness, volume, pausedPace) {
  if (!animates) { suspend(clock, playing); return }
  if (!isFinite(delta) || delta <= 0) return
  var dt = Math.min(delta, 0.1)
  var level = clampVolume(volume)
  var b = clampBrightness(brightness)
  var drift = Number(pausedPace)
  drift = playing || !isFinite(drift) ? 0 : Math.min(Math.max(drift, 0) * pausedBoost(b), 1)
  var share = playing ? 1 : drift
  var target = share * pace(b) * (0.22 + level * 0.22) * cloudActivity(b)
  // Integrate rates rather than multiply elapsed time: no phase jumps.
  var targetGrainRate = share * pace(b) * 0.55 * Math.pow(8, b) * (0.55 + level * 0.55)
  var moving = playing || target > 0
  var cloudResponseTime = moving ? 0.4 : 0.07
  var response = 1 - Math.exp(-dt / cloudResponseTime)
  clock.time += target * dt + (clock.speed - target) * cloudResponseTime * response
  clock.speed += (target - clock.speed) * response
  var grainResponseTime = moving ? 0.18 : 0.07
  var grainResponse = 1 - Math.exp(-dt / grainResponseTime)
  clock.grainPhase += targetGrainRate * dt + (clock.grainRate - targetGrainRate) * grainResponseTime * grainResponse
  clock.grainRate += (targetGrainRate - clock.grainRate) * grainResponse
  if (clock.grainPhase > GRAIN_CYCLE * 64) clock.grainPhase -= GRAIN_CYCLE * 32
  clock.lifeTarget = playing ? 1 : 0
  clock.lifePosition = playing
    ? Math.min(1, clock.lifePosition + dt / WAKE_TIME)
    : Math.max(0, clock.lifePosition - dt / REST_TIME)
  if (!playing && target === 0 && !isSettling(clock)) suspend(clock, false)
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
