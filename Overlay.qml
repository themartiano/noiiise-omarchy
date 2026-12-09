import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui

import "Store.js" as Store

// The field, full screen: the iPhone app on the desktop. Nothing on screen but
// the sand. The same pointer gestures as the panel, plus the panel's keys;
// Esc or f leaves. A line of state shows for a moment whenever something
// changes, then gets out of the way.
//
// Summon: omarchy-shell martiano.noiiise immersive
//         omarchy-shell shell toggle martiano.noiiise '{}'
Item {
  id: root

  // Injected by the shell.
  property var shell: null
  property var manifest: null
  property var service: null
  property string omarchyPath: ""

  property bool opened: false
  readonly property var noise: service || Store.get()
  readonly property string pluginId: manifest && manifest.id ? manifest.id : "martiano.noiiise"

  function open(payloadJson) {
    opened = true
    showStatus()
    Qt.callLater(function() { if (root.opened) keys.forceActiveFocus() })
  }

  function close() {
    opened = false
  }

  function dismiss() {
    if (shell && typeof shell.hide === "function" && shell.hide(pluginId)) return
    close()
  }

  // --- the passing line of state -----------------------------------------

  property bool statusShown: false
  function showStatus() {
    statusShown = true
    statusTimer.restart()
  }
  Timer {
    id: statusTimer
    interval: 2200
    onTriggered: root.statusShown = false
  }

  Connections {
    target: root.noise
    enabled: root.opened
    function onPlayingChanged() { root.showStatus() }
    function onVolumeChanged() { root.showStatus() }
    function onBrightnessChanged() { root.showStatus() }
  }

  function describe(brightness) {
    if (brightness < 0.2) return "deep"
    if (brightness < 0.45) return "warm"
    if (brightness < 0.7) return "soft"
    return "bright"
  }

  OverlayWindow {
    shown: root.opened
    WlrLayershell.namespace: "noiiise"

    Rectangle {
      anchors.fill: parent
      color: Commons.Color.background
    }

    Field {
      id: field
      anchors.fill: parent
      service: root.noise
      active: root.opened
      baseColor: Commons.Color.background
      grainScale: 1.4
      onTouched: root.showStatus()
    }

    Item {
      id: keys
      anchors.fill: parent
      focus: true

      Keys.onPressed: function(event) {
        var noise = root.noise
        var fine = event.modifiers & Qt.ShiftModifier
        var step = fine ? 0.01 : 0.05
        var handled = true
        if (event.key === Qt.Key_Escape || event.text === "f" || event.text === "F") root.dismiss()
        else if (!noise) handled = false
        else if (event.key === Qt.Key_Space || event.key === Qt.Key_Return || event.key === Qt.Key_Enter) noise.toggle()
        else if (event.key === Qt.Key_Up || event.text === "k") noise.adjustVolume(step)
        else if (event.key === Qt.Key_Down || event.text === "j") noise.adjustVolume(-step)
        else if (event.key === Qt.Key_Right || event.text === "l") noise.adjustBrightness(step)
        else if (event.key === Qt.Key_Left || event.text === "h") noise.adjustBrightness(-step)
        else if (event.text === "m" || event.text === "M") noise.setMono(!noise.mono, true)
        else handled = false
        if (handled) {
          root.showStatus()
          event.accepted = true
        }
      }
    }

    Text {
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.bottom: parent.bottom
      anchors.bottomMargin: Style.space(40)
      textFormat: Text.PlainText
      text: !root.noise ? "noiiise"
        : (root.noise.playing ? "▸ " : "‖ ") + root.describe(root.noise.brightness)
          + "   " + Math.round(root.noise.volume * 100) + "%"
          + (root.noise.hasPlayed ? "" : "   ·   click to play · drag to shape · esc")
      color: Commons.Color.foreground
      font.family: Style.font.family
      font.pixelSize: Style.font.body
      opacity: root.statusShown ? 0.72 : 0
      Behavior on opacity {
        NumberAnimation {
          duration: Style.duration(root.statusShown ? 180 : 120)
          easing.type: Easing.OutCubic
        }
      }
    }
  }
}
