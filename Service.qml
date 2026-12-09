import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons

import "Playback.js" as Playback
import "Store.js" as Store

// Noiiise, mounted once for the shell.
//
// Owns the one engine process (bin/noiiise-engine-<arch>), the playback state
// every surface shows, the saved volume and brightness, the theme tints the
// field is drawn with, and the `martiano.noiiise` IPC target. The bar builds
// a widget per monitor; a process in there would be one engine per screen.
//
// Like the iPhone app, a fresh start is always paused; volume and brightness
// are remembered.
Item {
  id: root
  width: 0
  height: 0
  visible: false

  // Injected by the shell.
  property var shell: null
  property var manifest: null
  property string omarchyPath: ""

  readonly property string pluginId: manifest && manifest.id ? manifest.id : "martiano.noiiise"

  // --- state --------------------------------------------------------------

  property bool playing: false
  property real volume: Playback.VOLUME_DEFAULT
  property real brightness: Playback.BRIGHTNESS_DEFAULT
  property bool mono: false
  // Once noise has played, the panel stops explaining itself.
  property bool hasPlayed: false
  property bool loaded: false
  property string error: ""
  readonly property bool ready: engine.running && engineReady
  property bool engineReady: false

  // Theme: the field steps from `background` toward `foreground`, tinted
  // `warm` at the deep end and `cool` at the bright end.
  readonly property color background: Commons.Color.background
  readonly property color foreground: Commons.Color.foreground
  readonly property color popupBackground: Qt.rgba(Commons.Color.popups.background.r,
    Commons.Color.popups.background.g, Commons.Color.popups.background.b, 1)
  property color warm: Commons.Color.warning
  property color cool: Commons.Color.accent

  // Where the field was last touched, for the light that breathes out when
  // noise starts (normalized; the center until someone touches it).
  property point lastTouch: Qt.point(0.5, 0.5)

  // Asks the bar widget on the focused screen to open (or close) its panel.
  signal panelRequested()
  signal panelCloseRequested()

  // --- control ------------------------------------------------------------

  function play() { setPlaying(true) }
  function pause() { setPlaying(false) }
  function toggle() { setPlaying(!playing) }

  function setPlaying(value) {
    value = !!value
    if (value === playing) return
    playing = value
    if (value && !hasPlayed) {
      hasPlayed = true
      saveSoon()
    }
    send(value ? "play" : "pause")
  }

  function setVolume(value) {
    var next = Playback.clampVolume(value)
    if (Math.abs(next - volume) < 1e-6) return
    volume = next
    queue("volume")
  }

  function setBrightness(value) {
    var next = Playback.clampBrightness(value)
    if (Math.abs(next - brightness) < 1e-6) return
    brightness = next
    queue("brightness")
  }

  function adjustVolume(delta) { setVolume(volume + delta) }
  function adjustBrightness(delta) { setBrightness(brightness + delta) }

  function setMono(value) {
    value = !!value
    if (value === mono) return
    mono = value
    send("mono " + (value ? 1 : 0))
  }

  function toggleImmersive() {
    if (shell && typeof shell.toggle === "function" && shell.toggle(pluginId, "{}")) return
    Quickshell.execDetached(["omarchy-shell", "-q", "shell", "toggle", pluginId, "{}"])
  }

  function openPanel() { panelRequested() }
  function closePanel() { panelCloseRequested() }

  // A drag sends dozens of changes a frame; the engine needs the last one.
  property var pending: ({})
  function queue(key) {
    var next = Object.assign({}, pending)
    next[key] = true
    pending = next
    flushTimer.restart()
    saveSoon()
  }
  Timer {
    id: flushTimer
    interval: 0
    onTriggered: {
      if (root.pending.volume) root.send("volume " + root.volume.toFixed(5))
      if (root.pending.brightness) root.send("brightness " + root.brightness.toFixed(5))
      root.pending = ({})
    }
  }

  function send(line) {
    if (engine.running) engine.write(line + "\n")
  }

  function sendAll() {
    send("volume " + volume.toFixed(5))
    send("brightness " + brightness.toFixed(5))
    send("mono " + (mono ? 1 : 0))
    send(playing ? "play" : "pause")
  }

  // --- engine -------------------------------------------------------------

  property string arch: ""
  readonly property string pluginDir: {
    var url = Qt.resolvedUrl(".").toString()
    return url.indexOf("file://") === 0 ? decodeURIComponent(url.substring(7)).replace(/\/$/, "") : url
  }
  readonly property string enginePath: arch !== "" ? pluginDir + "/bin/noiiise-engine-" + arch : ""
  property bool stopping: false
  property var restartTimes: []

  Process {
    id: archProbe
    command: ["uname", "-m"]
    running: true
    stdout: StdioCollector {
      onStreamFinished: {
        var machine = String(text).trim()
        root.arch = machine === "arm64" ? "aarch64" : machine
      }
    }
  }

  Process {
    id: engine
    command: root.enginePath !== "" ? [root.enginePath] : []
    stdinEnabled: true

    stdout: SplitParser {
      onRead: function(line) { root.handleEvent(line) }
    }
    stderr: SplitParser {
      onRead: function(line) { console.warn("noiiise-engine: " + line) }
    }

    onStarted: {
      root.engineReady = false
      root.sendAll()
    }
    onExited: function(exitCode) {
      root.engineReady = false
      if (root.stopping) return
      // Started again in a second, unless it keeps dying.
      var now = Date.now()
      var recent = root.restartTimes.filter(function(t) { return now - t < 60000 })
      recent.push(now)
      root.restartTimes = recent
      if (recent.length > 5) {
        root.error = "The noise engine keeps stopping (exit " + exitCode + ")."
        root.playing = false
        root.stopping = true
        return
      }
      restartTimer.restart()
    }
  }

  Timer {
    id: restartTimer
    interval: 1000
    onTriggered: root.startEngine()
  }

  function startEngine() {
    if (stopping || enginePath === "" || !loaded || engine.running) return
    engine.running = true
  }
  onEnginePathChanged: startEngine()
  onLoadedChanged: startEngine()

  function handleEvent(line) {
    var event
    try { event = JSON.parse(line) } catch (e) { return }
    if (event.event === "ready") {
      engineReady = true
      error = ""
    } else if (event.event === "error") {
      error = String(event.message || "")
    } else if (event.event === "stopped") {
      // The engine could not play (no PipeWire); show paused.
      playing = false
    } else if (event.event === "stream" && event.open) {
      error = ""
    }
  }

  // --- saved settings -----------------------------------------------------

  readonly property string stateDir: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/noiiise"

  Process {
    id: makeStateDir
    command: ["mkdir", "-p", root.stateDir]
    running: true
  }

  FileView {
    id: stateFile
    path: root.stateDir + "/state.json"
    printErrors: false
    atomicWrites: true
    onLoaded: root.restore(text())
    onLoadFailed: root.restore("")
  }

  function restore(raw) {
    var saved = {}
    try { saved = JSON.parse(raw || "{}") || {} } catch (e) { saved = {} }
    volume = Playback.clampVolume(saved.volume === undefined ? Playback.VOLUME_DEFAULT : saved.volume)
    brightness = Playback.clampBrightness(saved.brightness === undefined ? Playback.BRIGHTNESS_DEFAULT : saved.brightness)
    hasPlayed = saved.hasPlayed === true
    loaded = true
  }

  function saveSoon() { if (loaded) saveTimer.restart() }
  Timer {
    id: saveTimer
    interval: 800
    onTriggered: stateFile.setText(JSON.stringify({
      volume: Number(root.volume.toFixed(4)),
      brightness: Number(root.brightness.toFixed(4)),
      hasPlayed: root.hasPlayed
    }, null, 2) + "\n")
  }

  // --- theme tints --------------------------------------------------------

  FileView {
    id: themeColors
    path: Commons.Color.currentThemePath + "/colors.toml"
    printErrors: false
    onLoaded: root.applyTints(text())
    onLoadFailed: root.applyTints("")
  }

  function applyTints(raw) {
    var tints = Playback.themeTints(raw, null, null)
    warm = tints.warm ? Qt.rgba(tints.warm[0], tints.warm[1], tints.warm[2], 1) : Commons.Color.warning
    cool = tints.cool ? Qt.rgba(tints.cool[0], tints.cool[1], tints.cool[2], 1) : Commons.Color.accent
  }

  // A theme switch pushes new colors through IPC rather than rewriting the
  // file the shell already read; follow the palette and read the tints again.
  Connections {
    target: Commons.Color
    function onBackgroundChanged() { themeColors.reload() }
    function onForegroundChanged() { themeColors.reload() }
    function onAccentChanged() { themeColors.reload() }
  }

  // --- IPC ----------------------------------------------------------------
  //
  //   omarchy-shell martiano.noiiise toggle | play | pause
  //   omarchy-shell martiano.noiiise volume 60 | +5 | -5
  //   omarchy-shell martiano.noiiise brightness 30 | +10 | -10
  //   omarchy-shell martiano.noiiise open|close  (the panel on the focused screen)
  //   omarchy-shell martiano.noiiise immersive   (full screen field)
  //   omarchy-shell martiano.noiiise status      (JSON)

  function percentValue(current, raw) {
    var text = String(raw || "").trim()
    var number = Number(text)
    if (text === "" || !isFinite(number)) return current
    var relative = text.charAt(0) === "+" || text.charAt(0) === "-"
    return relative ? current + number / 100 : number / 100
  }

  function statusJson() {
    return JSON.stringify({
      playing: playing,
      volume: Math.round(volume * 100),
      brightness: Math.round(brightness * 100),
      mono: mono,
      engine: ready ? "ready" : (error !== "" ? "error" : "starting"),
      error: error
    })
  }

  ShellIpc {
    target: root.pluginId

    function toggle(): string { root.toggle(); return root.playing ? "playing" : "paused" }
    function play(): string { root.play(); return "playing" }
    function pause(): string { root.pause(); return "paused" }
    function volume(value: string): string {
      root.setVolume(root.percentValue(root.volume, value))
      return String(Math.round(root.volume * 100))
    }
    function brightness(value: string): string {
      root.setBrightness(root.percentValue(root.brightness, value))
      return String(Math.round(root.brightness * 100))
    }
    function open(): string { root.openPanel(); return "ok" }
    function close(): string { root.closePanel(); return "ok" }
    function immersive(): string { root.toggleImmersive(); return "ok" }
    function status(): string { return root.statusJson() }
  }

  Component.onCompleted: Store.set(root)
  Component.onDestruction: {
    Store.clear(root)
    stopping = true
    // The engine fades out on SIGTERM rather than cutting off mid-wave.
    if (engine.running) engine.running = false
  }
}
