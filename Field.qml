import QtQuick
import qs.Commons
import qs.Commons as Commons

import "Playback.js" as Playback

// The Noiiise field: clouds of sand with depth that the noise moves, drawn in
// the theme's colors. Click anywhere to play or pause. Drag up or down for
// volume, right or left for brighter or deeper noise; a drag follows its
// dominant direction and turns when you deliberately turn. Scroll does the
// same: vertical for volume, horizontal (or with Shift) for brightness.
//
// The sand answers the pointer: held, it gathers the grains in; let go, they
// leave as a wave, stronger after a longer hold. Drags plough through and
// leave only small ripples.
//
// Two passes, as on the phone: broad clouds at half resolution, then grain at
// the display's full resolution (shaders/field.glsl). Nothing is drawn while
// the field is closed, paused and settled.
Item {
  id: field

  property var service: null
  // Whether the surface holding the field is open. Items in a hidden window
  // still report themselves visible, so the surface says.
  property bool active: false
  property bool interactive: true
  property color baseColor: Commons.Color.background
  property real radius: 0
  // Grain size in logical pixels.
  property real grainScale: 1.25

  readonly property bool playing: service ? service.playing : false
  readonly property real volume: service ? service.volume : Playback.VOLUME_DEFAULT
  readonly property real brightness: service ? service.brightness : Playback.BRIGHTNESS_DEFAULT
  readonly property color inkColor: service ? service.foreground : Commons.Color.foreground
  readonly property color warmColor: service ? service.warm : (Commons.Color.warning || Commons.Color.urgent)
  readonly property color coolColor: service ? service.cool : Commons.Color.accent
  // The window's own ratio where Qt exposes it, else its screen's; never 0.
  readonly property real dpr: {
    var ratio = Window.window ? Number(Window.window.devicePixelRatio) : NaN
    if (!(ratio > 0)) ratio = Screen.devicePixelRatio
    return ratio > 0 ? ratio : 1
  }
  readonly property bool animates: !Style.reduceMotion

  // Someone used the field: dragged, clicked or scrolled.
  signal touched()

  // --- clocks -------------------------------------------------------------

  property var clock: Playback.create()
  property real cloudTime: 0
  property real grainPhase: 0
  property real life: 0
  property bool settling: false

  // Pointer state.
  property real gather: 0
  property real gatherTarget: 0
  property point touchPoint: Qt.point(-1000, -1000)
  property vector4d wave: Qt.vector4d(0, 0, 0, 0)
  property real pulse: 0
  property point pulseCenter: Qt.point(0.5, 0.5)

  readonly property bool needsFrames: active && width > 0 && height > 0
    && (playing || settling || gather > 0.001 || gatherTarget > 0 || wave.w > 0 || Math.abs(pulse) > 0.001)

  function syncClock() {
    cloudTime = clock.time
    grainPhase = Playback.shaderGrainPhase(clock)
    life = Playback.life(clock)
    settling = Playback.isSettling(clock)
  }

  function advance(delta) {
    Playback.advance(clock, delta, playing, animates, brightness, volume)
    syncClock()
    var dt = Math.min(Math.max(delta, 0), 0.1)
    if (!animates) {
      gather = 0
      wave = Qt.vector4d(0, 0, 0, 0)
      pulse = 0
      return
    }
    // A held pointer gathers for as long as it stays, up to about a second.
    gather += (gatherTarget - gather) * (1 - Math.exp(-dt / (gatherTarget > gather ? 0.55 : 0.12)))
    if (gather < 0.001 && gatherTarget === 0) gather = 0
    if (wave.w > 0) {
      let age = wave.z + dt
      wave = age > 2.6 ? Qt.vector4d(0, 0, 0, 0) : Qt.vector4d(wave.x, wave.y, age, wave.w)
    }
    if (pulse !== 0) {
      pulse *= Math.exp(-dt / 0.32)
      if (Math.abs(pulse) < 0.001) pulse = 0
    }
  }

  FrameAnimation {
    running: field.needsFrames
    onTriggered: field.advance(frameTime)
  }

  // Shown again: the field shows the state it is in rather than replaying
  // the fade it missed.
  onActiveChanged: {
    if (!active) return
    Playback.suspend(clock, playing)
    syncClock()
  }

  // Starting breathes light out from where the field was last touched;
  // pausing dims it briefly. Whatever started it: a click, a key, IPC.
  onPlayingChanged: {
    if (!active || !animates) return
    pulseCenter = service ? service.lastTouch : Qt.point(0.5, 0.5)
    pulse = playing ? 1 : -0.5
  }

  Component.onCompleted: {
    Playback.suspend(clock, playing)
    syncClock()
  }

  // --- drawing ------------------------------------------------------------

  ShaderEffect {
    id: clouds
    width: field.width
    height: field.height
    fragmentShader: Qt.resolvedUrl("shaders/clouds.frag.qsb")

    property vector2d resolution: Qt.vector2d(width, height)
    property real brightness: field.brightness
    property real loudness: field.volume
    property real life: field.life
    property real cloudTime: field.cloudTime
    property real seed: field.seed
    property vector4d touch: Qt.vector4d(field.touchPoint.x, field.touchPoint.y, field.gather, 0)
    property vector4d wave: field.wave
    property color backgroundColor: field.baseColor
    property color foregroundColor: field.inkColor
    property color warmColor: field.warmColor
    property color coolColor: field.coolColor
  }

  ShaderEffectSource {
    id: cloudMap
    sourceItem: clouds
    hideSource: true
    visible: false
    smooth: true
    // Broad clouds hold no detail worth full resolution.
    textureSize: Qt.size(Math.max(1, Math.ceil(field.width * field.dpr / 2)),
                         Math.max(1, Math.ceil(field.height * field.dpr / 2)))
  }

  ShaderEffect {
    anchors.fill: parent
    fragmentShader: Qt.resolvedUrl("shaders/grain.frag.qsb")

    property variant clouds: cloudMap
    property vector2d resolution: Qt.vector2d(width * field.dpr, height * field.dpr)
    property real loudness: field.volume
    property real life: field.life
    property real grainPhase: field.grainPhase
    // Never finer than a pixel and a half, or the grain turns to static.
    property real grainSize: Math.max(1.6, field.grainScale * field.dpr)
    property real seed: field.seed
    property real radius: field.radius * field.dpr
    property vector4d pulse: Qt.vector4d(field.pulseCenter.x * width * field.dpr,
                                         field.pulseCenter.y * height * field.dpr, field.pulse, 0)
    property color backgroundColor: field.baseColor
    property color foregroundColor: field.inkColor
  }

  // A fresh pattern each time the shell starts, as each launch of the app.
  readonly property real seed: Math.floor(Math.random() * 997) + 3.17

  // --- input --------------------------------------------------------------

  property real pressX: 0
  property real pressY: 0
  property real lastX: 0
  property real lastY: 0
  property double lastMoveTime: 0
  property bool dragging: false
  property string axis: ""
  property real alongTravel: 0
  property real acrossTravel: 0

  function remember(x, y) {
    if (service) service.lastTouch = Qt.point(x / Math.max(1, width), y / Math.max(1, height))
  }

  MouseArea {
    anchors.fill: parent
    enabled: field.interactive
    acceptedButtons: Qt.LeftButton
    hoverEnabled: false
    preventStealing: true
    cursorShape: pressed && field.dragging ? Qt.ClosedHandCursor : Qt.OpenHandCursor

    onPressed: function(mouse) {
      field.pressX = field.lastX = mouse.x
      field.pressY = field.lastY = mouse.y
      field.lastMoveTime = Date.now()
      field.dragging = false
      field.axis = ""
      field.alongTravel = field.acrossTravel = 0
      field.touchPoint = Qt.point(mouse.x, mouse.y)
      field.gatherTarget = 1
      field.touched()
    }

    onPositionChanged: function(mouse) {
      var dx = mouse.x - field.lastX
      var dy = mouse.y - field.lastY
      var now = Date.now()
      var elapsed = Math.max(1, now - field.lastMoveTime)
      field.lastX = mouse.x
      field.lastY = mouse.y
      field.lastMoveTime = now
      field.touchPoint = Qt.point(mouse.x, mouse.y)

      if (!field.dragging) {
        let tx = mouse.x - field.pressX, ty = mouse.y - field.pressY
        if (Math.sqrt(tx * tx + ty * ty) < 6) return
        field.dragging = true
        field.axis = Math.abs(tx) > Math.abs(ty) ? "x" : "y"
        field.gatherTarget = 0
        dx = tx
        dy = ty
      }

      // Turning: the other direction has clearly taken over lately.
      var along = field.axis === "x" ? Math.abs(dx) : Math.abs(dy)
      var across = field.axis === "x" ? Math.abs(dy) : Math.abs(dx)
      field.alongTravel = field.alongTravel * 0.85 + along
      field.acrossTravel = field.acrossTravel * 0.85 + across
      if (field.acrossTravel > 24 && field.acrossTravel > field.alongTravel * 2.2) {
        field.axis = field.axis === "x" ? "y" : "x"
        field.alongTravel = field.acrossTravel
        field.acrossTravel = 0
      }

      // Slow movements fine-tune; fast strokes cover more ground.
      var speed = Math.sqrt(dx * dx + dy * dy) / elapsed
      var gain = 1 + Math.min(2, Math.max(0, (speed - 0.35) * 1.4))
      if (!field.service) return
      // Brightness has half the sensitivity of volume.
      if (field.axis === "y") field.service.adjustVolume(-dy / 280 * gain)
      else field.service.adjustBrightness(dx / 560 * gain)
    }

    onReleased: function(mouse) {
      field.gatherTarget = 0
      field.remember(mouse.x, mouse.y)
      if (!field.dragging) {
        // Let go: the gathered sand leaves as a wave, stronger after a longer hold.
        if (field.animates) field.wave = Qt.vector4d(mouse.x, mouse.y, 0, 0.45 + 0.55 * field.gather)
        if (field.service) field.service.toggle()
      } else if (field.animates) {
        field.wave = Qt.vector4d(mouse.x, mouse.y, 0, 0.16)
      }
      field.dragging = false
    }

    onCanceled: {
      field.gatherTarget = 0
      field.dragging = false
    }

    onWheel: function(wheel) {
      if (!field.service) return
      var dy = wheel.pixelDelta.y !== 0 ? wheel.pixelDelta.y : wheel.angleDelta.y / 120 * 20
      var dx = wheel.pixelDelta.x !== 0 ? wheel.pixelDelta.x : wheel.angleDelta.x / 120 * 20
      if (wheel.modifiers & Qt.ShiftModifier) {
        dx = dx !== 0 ? dx : dy
        dy = 0
      }
      if (Math.abs(dy) >= Math.abs(dx)) field.service.adjustVolume(dy / 400)
      else field.service.adjustBrightness(-dx / 800)
      field.remember(wheel.x, wheel.y)
      field.touched()
      wheel.accepted = true
    }
  }
}
