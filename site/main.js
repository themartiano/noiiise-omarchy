// The page: one Noiiise, as in the plugin's service. The bar mark, the card's
// field and its keys all act on the same state; the worklet plays it.

import { Field } from "./field.js"

const P = window.NoiiisePlayback
const $ = (id) => document.getElementById(id)

const store = {
  get(key) { try { return localStorage.getItem("noiiise." + key) } catch { return null } },
  set(key, value) { try { localStorage.setItem("noiiise." + key, value) } catch {} },
}

const state = {
  playing: false,
  volume: P.VOLUME_DEFAULT,
  brightness: P.BRIGHTNESS_DEFAULT,
  mono: false,
  hasPlayed: false,
  lastTouch: [0.5, 0.5],
  error: "",
}

// --- sound ------------------------------------------------------------------

const audio = {
  context: null,
  node: null,
  starting: null,
  sleepTimer: 0,

  async start() {
    if (this.node) return
    // A failed start (offline, say) is tried afresh on the next play.
    if (!this.starting) this.starting = this.create().catch((error) => {
      this.starting = null
      if (this.context) this.context.close().catch(() => {})
      this.context = null
      throw error
    })
    return this.starting
  },

  async create() {
    const AudioContextType = window.AudioContext || window.webkitAudioContext
    if (!AudioContextType || !window.AudioWorkletNode) throw new Error("this browser can't play it")
    const context = new AudioContextType({ latencyHint: "playback" })
    this.context = context
    const [bytes] = await Promise.all([
      fetch("noiiise.wasm").then((r) => { if (!r.ok) throw new Error("noise engine missing"); return r.arrayBuffer() }),
      context.audioWorklet.addModule("worklet.js"),
    ])
    const node = new AudioWorkletNode(context, "noiiise", {
      numberOfInputs: 0,
      outputChannelCount: [2],
      processorOptions: { bytes, seed: Math.floor(Math.random() * 2 ** 31), state: this.snapshot() },
    })
    node.port.onmessage = (event) => {
      const data = event.data
      if (data.error) fail(data.error)
      // Faded out and still paused: let the audio device sleep.
      if (data.silent && !state.playing) this.sleepSoon()
    }
    node.connect(context.destination)
    this.node = node
  },

  snapshot() {
    return { brightness: state.brightness, volume: state.volume, playing: state.playing, mono: state.mono }
  },

  sync() {
    if (!this.node) return
    this.node.port.postMessage(this.snapshot())
    if (state.playing) {
      clearTimeout(this.sleepTimer)
      if (this.context.state !== "running") this.context.resume()
    }
  },

  sleepSoon() {
    clearTimeout(this.sleepTimer)
    this.sleepTimer = setTimeout(() => {
      if (!state.playing && this.context) this.context.suspend()
    }, 400)
  },
}

function fail(message) {
  state.error = String(message).replace(/^Error:\s*/, "")
  state.playing = false
  render()
}

// --- the service --------------------------------------------------------------

const service = {
  state,
  toggle() { state.playing ? this.pause() : this.play() },
  play() {
    state.playing = true
    state.hasPlayed = true
    state.error = ""
    changed()
    // Starting needs this gesture: browsers only let a page make sound
    // after the person asks for it.
    audio.start().then(() => audio.sync(), (error) => fail(error.message || error))
    if (audio.context && audio.context.state !== "running") audio.context.resume()
  },
  pause() {
    state.playing = false
    changed()
  },
  setVolume(v) { state.volume = P.clampVolume(v); changed() },
  setBrightness(v) { state.brightness = P.clampBrightness(v); changed() },
  adjustVolume(d) { this.setVolume(state.volume + d) },
  adjustBrightness(d) { this.setBrightness(state.brightness + d) },
  setMono(on) { state.mono = !!on; changed() },
  touched() { card.focus({ preventScroll: true }) },
  wantsWheel() { return document.fullscreenElement === stage || card.contains(document.activeElement) },
  // Closed, the field has nothing to draw.
  visible() { return card.classList.contains("open") || document.fullscreenElement === stage },
}

let field = null
let saveTimer = 0

function save() {
  clearTimeout(saveTimer)
  saveTimer = 0
  store.set("volume", state.volume.toFixed(3))
  store.set("brightness", state.brightness.toFixed(3))
  store.set("mono", state.mono ? "1" : "0")
}

function changed() {
  audio.sync()
  if (field) field.update()
  render()
  clearTimeout(saveTimer)
  saveTimer = setTimeout(save, 300)
}

// A hidden tab stops drawing; coming back picks it up again.
document.addEventListener("visibilitychange", () => { if (!document.hidden && field) field.request() })

// Leaving before the save comes round still keeps the change.
addEventListener("pagehide", () => { if (saveTimer) save() })

// --- what the page shows ----------------------------------------------------------

const card = $("card")
const screen = $("screen")
const fieldBox = $("fieldBox")
// What goes full screen: the field, with the controls floating over it.
const stage = $("stage")
const mark = $("mark")

function describe(b) {
  if (b < 0.2) return "deep"
  if (b < 0.45) return "warm"
  if (b < 0.7) return "soft"
  return "bright"
}

// The fill up to the knob is drawn from --p, as Omarchy's PanelSlider fills.
function setSlider(input, value, minimum) {
  if (document.activeElement !== input || !input.matches(":active")) input.value = String(value)
  input.style.setProperty("--p", ((value - minimum) / (1 - minimum) * 100).toFixed(2) + "%")
}

function render() {
  if (document.fullscreenElement === stage) wake()
  const percent = Math.round(state.volume * 100)
  const stateEl = $("state")
  const hint = !state.hasPlayed && !state.playing && !state.error
  stateEl.textContent = state.error ? state.error
    : hint ? "or click the field · drag to shape it"
    : (state.playing ? "playing" : "paused") + (state.mono ? " · mono" : "")
  stateEl.className = "state" + (state.error ? " error" : hint ? " hint" : "")
  const play = $("play")
  play.classList.toggle("on", state.playing)
  play.title = state.playing ? "Pause · space" : "Play · space"
  play.setAttribute("aria-label", state.playing ? "Pause" : "Play")
  $("mono").setAttribute("aria-pressed", String(state.mono))
  $("mono").title = state.mono ? "Mono is on · m" : "Mono · m"
  setSlider($("volume"), state.volume, 0.01)
  setSlider($("brightness"), state.brightness, 0)
  $("level").textContent = percent + "%"
  $("tone").textContent = describe(state.brightness)
  mark.classList.toggle("playing", state.playing)
  mark.title = state.error ? "Noiiise · " + state.error
    : "Noiiise · " + (state.playing ? "playing" : "paused") + " · " + describe(state.brightness) + " · " + percent + "%"
}

// --- the bar mark -------------------------------------------------------------

function setOpen(open) {
  card.classList.toggle("open", open)
  screen.classList.toggle("closed", !open)
  mark.setAttribute("aria-expanded", String(open))
  if (field) field.request()
  if (open) card.focus({ preventScroll: true })
}

mark.addEventListener("click", () => setOpen(!card.classList.contains("open")))
mark.addEventListener("contextmenu", (e) => { e.preventDefault(); service.toggle() })
mark.addEventListener("auxclick", (e) => { if (e.button === 1) { e.preventDefault(); service.toggle() } })
mark.addEventListener("wheel", (e) => {
  e.preventDefault()
  const notches = -e.deltaY / (e.deltaMode === 1 ? 3 : 100)
  service.adjustVolume(notches * 0.04)
}, { passive: false })

// --- keys, as the panel's -------------------------------------------------------

// Where focus goes back to after full screen: the control that asked for it.
let focusBeforeFullScreen = null

function toggleFullScreen() {
  if (document.fullscreenElement) document.exitFullscreen()
  else if (stage.requestFullscreen) {
    focusBeforeFullScreen = document.activeElement
    stage.requestFullscreen().catch(() => {})
  }
}

function onKey(e) {
  if (e.metaKey || e.ctrlKey || e.altKey) return
  // A focused button or slider handles its own keys.
  const tag = e.target.tagName
  if (tag === "BUTTON" && (e.key === " " || e.key === "Enter")) return
  if (tag === "INPUT" && e.key.startsWith("Arrow")) return
  const step = e.shiftKey ? 0.01 : 0.05
  switch (e.key) {
    case " ": case "Enter": service.toggle(); break
    case "ArrowUp": case "k": case "K": service.adjustVolume(step); break
    case "ArrowDown": case "j": case "J": service.adjustVolume(-step); break
    case "ArrowRight": case "l": case "L": service.adjustBrightness(step); break
    case "ArrowLeft": case "h": case "H": service.adjustBrightness(-step); break
    case "f": case "F": toggleFullScreen(); break
    case "m": case "M": service.setMono(!state.mono); break
    case "Escape":
      if (document.fullscreenElement) return
      setOpen(false)
      mark.focus()
      break
    default: return
  }
  e.preventDefault()
}
// The field is inside the card, so its keys reach the card too.
card.addEventListener("keydown", onKey)

// --- the card's controls, as the panel's ------------------------------------------

$("play").addEventListener("click", () => service.toggle())
$("mono").addEventListener("click", () => service.setMono(!state.mono))
$("full").addEventListener("click", toggleFullScreen)
// iPhone Safari can't put an element full screen.
if (!stage.requestFullscreen) $("full").hidden = true
$("volume").addEventListener("input", (e) => service.setVolume(Number(e.target.value)))
$("brightness").addEventListener("input", (e) => service.setBrightness(Number(e.target.value)))
document.addEventListener("fullscreenchange", () => {
  const full = document.fullscreenElement === stage
  if (field) {
    field.radius = full ? 0 : 2
    field.request()
  }
  const leave = $("full")
  leave.classList.toggle("on", full)
  leave.title = full ? "Leave full screen · esc" : "Full screen · f"
  leave.setAttribute("aria-label", full ? "Leave full screen" : "Full screen")
  const back = full ? stage
    : focusBeforeFullScreen && card.contains(focusBeforeFullScreen) ? focusBeforeFullScreen : card
  if (!full) focusBeforeFullScreen = null
  back.focus({ preventScroll: true })
  wake()
})

// In full screen, moving the pointer brings the controls up at the bottom;
// they leave once it rests, unless the pointer or focus is on them.
let restTimer = 0
function wake() {
  clearTimeout(restTimer)
  if (document.fullscreenElement !== stage) { stage.classList.remove("awake"); return }
  stage.classList.add("awake")
  restTimer = setTimeout(rest, 2200)
}
function rest() {
  if ($("controls").matches(":hover, :has(:focus-visible)")) { restTimer = setTimeout(rest, 2200); return }
  stage.classList.remove("awake")
}
stage.addEventListener("pointermove", (e) => { if (e.pointerType === "mouse") wake() })
stage.addEventListener("pointerdown", wake)

// --- themes --------------------------------------------------------------------

let themes = []

function rgbOf(hex) { return P.parseHex(hex) || [0, 0, 0] }

function tintsFor(t) {
  const toml = ["color1", "color3", "color4", "color5", "red", "yellow", "blue", "magenta"]
    .filter((k) => t[k]).map((k) => `${k} = "${t[k]}"`).join("\n")
  return P.themeTints(toml, rgbOf(t.yellow || t.color3 || t.accent), rgbOf(t.accent || t.blue))
}

function applyTheme(t, remember) {
  const root = document.documentElement
  root.dataset.theme = t.id
  const accent = t.accent || t.blue || t.foreground
  root.style.setProperty("--bg", t.background)
  root.style.setProperty("--fg", t.foreground)
  root.style.setProperty("--accent", accent)
  root.style.setProperty("--muted", t.muted || t.color8 || accent)
  root.style.setProperty("--sel", t.selection || t.muted || t.background)
  root.style.colorScheme = t.mode === "light" ? "light" : "dark"
  document.querySelector('meta[name="color-scheme"]').content = t.mode === "light" ? "light" : "dark"
  for (const chip of document.querySelectorAll(".theme")) {
    chip.setAttribute("aria-checked", String(chip.dataset.id === t.id))
    chip.tabIndex = chip.dataset.id === t.id ? 0 : -1
  }
  if (field) {
    const tints = tintsFor(t)
    field.setColors({ background: rgbOf(t.background), ink: rgbOf(t.foreground), warm: tints.warm, cool: tints.cool })
  }
  if (remember) store.set("theme", t.id)
}

function buildThemes() {
  const box = $("themes")
  for (const t of themes) {
    const chip = document.createElement("button")
    chip.type = "button"
    chip.className = "theme"
    chip.dataset.id = t.id
    chip.setAttribute("role", "radio")
    chip.style.setProperty("--chip-bg", t.background)
    chip.style.setProperty("--chip-fg", t.foreground)
    chip.style.setProperty("--chip-accent", t.accent || t.blue || t.foreground)
    chip.style.setProperty("--chip-muted", t.muted || t.color8 || t.foreground)
    chip.innerHTML = "<i></i>"
    chip.append(t.name)
    chip.addEventListener("click", () => applyTheme(t, true))
    box.append(chip)
  }
  // Arrow keys move through the radio group.
  box.addEventListener("keydown", (e) => {
    const step = e.key === "ArrowRight" || e.key === "ArrowDown" ? 1 : e.key === "ArrowLeft" || e.key === "ArrowUp" ? -1 : 0
    if (!step) return
    e.preventDefault()
    const current = themes.findIndex((t) => t.id === document.documentElement.dataset.theme)
    const next = themes[(current + step + themes.length) % themes.length]
    applyTheme(next, true)
    box.querySelector(`[data-id="${next.id}"]`).focus()
  })
}

function initialTheme() {
  const saved = themes.find((t) => t.id === store.get("theme"))
  if (saved) return saved
  const light = matchMedia("(prefers-color-scheme: light)").matches
  return themes.find((t) => t.id === (light ? "catppuccin-latte" : "tokyo-night")) || themes[0]
}

// --- copy buttons --------------------------------------------------------------

for (const button of document.querySelectorAll(".copy")) {
  button.addEventListener("click", async () => {
    const text = $(button.dataset.copy).textContent
    try {
      await navigator.clipboard.writeText(text)
      button.textContent = "copied"
      button.classList.add("done")
    } catch {
      getSelection().selectAllChildren($(button.dataset.copy))
      button.textContent = "selected"
    }
    setTimeout(() => { button.textContent = "copy"; button.classList.remove("done") }, 1400)
  })
}

// --- the bar clock ---------------------------------------------------------------

function tick() {
  const now = new Date()
  $("clock").textContent = now.toLocaleString(undefined, { weekday: "short", hour: "2-digit", minute: "2-digit" })
  setTimeout(tick, 60000 - (now.getSeconds() * 1000 + now.getMilliseconds()) + 50)
}
tick()

// --- start ----------------------------------------------------------------------

{
  const v = parseFloat(store.get("volume")), b = parseFloat(store.get("brightness"))
  if (isFinite(v)) state.volume = P.clampVolume(v)
  if (isFinite(b)) state.brightness = P.clampBrightness(b)
  state.mono = store.get("mono") === "1"
}
render()
// For the console: noiiise.state, noiiise.audio.
window.noiiise = { state, audio, service }

const text = (url) => fetch(url).then((r) => { if (!r.ok) throw new Error(url); return r.text() })

// No field (no WebGL 2, or its shaders would not load): say so, and the box
// still plays and pauses.
function withoutField(error) {
  console.warn("noiiise field:", error)
  $("nogl").hidden = false
  fieldBox.addEventListener("click", () => { service.toggle(); card.focus({ preventScroll: true }) })
}

Promise.all([
  fetch("themes.json").then((r) => r.json()).then((data) => { themes = data.themes }),
  Promise.all([text("shaders/clouds.frag"), text("shaders/grain.frag")]).then(([clouds, grain]) => {
    field = new Field($("field"), { clouds, grain }, service)
  }).catch(withoutField),
]).then(() => {
  buildThemes()
  applyTheme(initialTheme(), false)
}).catch((error) => console.warn("noiiise:", error))
