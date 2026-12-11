import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui

import "Store.js" as Store

// The field, full screen: the iPhone app on the desktop. Nothing on screen but
// the sand. The same pointer gestures as the panel, plus the panel's keys;
// Esc or f leaves. The panel's controls come up at the bottom while the
// pointer moves or something changes, then get out of the way.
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

  OverlayWindow {
    shown: root.opened
    WlrLayershell.namespace: "noiiise"

    Rectangle {
      anchors.fill: parent
      color: Commons.Color.background
    }

    // Built only while open: closed, full screen holds no field, no
    // full-screen textures and no clocks.
    Loader {
      anchors.fill: parent
      active: root.opened
      sourceComponent: Field {
        service: root.noise
        active: root.opened
        grainScale: 1.4
        onTouched: root.showStatus()
      }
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

    // Moving the pointer brings the panel's controls up at the bottom; they
    // leave again once it rests, unless the pointer is over them.
    HoverHandler {
      id: pointer
      readonly property point at: point.position
      onAtChanged: if (root.opened) root.showStatus()
    }

    BorderSurface {
      id: card
      readonly property bool shown: root.statusShown || cardHover.hovered
      readonly property real padding: Style.spacing.popupPadding
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.bottom: parent.bottom
      anchors.bottomMargin: Style.space(40) - (shown ? 0 : Style.space(8))
      width: Math.min(parent.width - Style.space(32), Style.space(380) + padding * 2)
      height: controls.implicitHeight + padding * 2
      radius: Style.cornerRadius
      color: Commons.Color.popups.background
      borderSpec: Border.flat(Commons.Color.popups.border, Math.max(1, Style.space(2)))
      // See-through until the pointer is on it, so the sand shows through.
      opacity: cardHover.hovered ? 1 : shown ? 0.6 : 0
      visible: opacity > 0
      enabled: shown

      Behavior on opacity {
        NumberAnimation { duration: Style.duration(card.shown ? 180 : 120); easing.type: Easing.OutCubic }
      }
      Behavior on anchors.bottomMargin {
        NumberAnimation { duration: Style.duration(card.shown ? 180 : 120); easing.type: Easing.OutCubic }
      }

      HoverHandler {
        id: cardHover
        onHoveredChanged: if (!hovered) root.showStatus()
      }

      Controls {
        id: controls
        x: card.padding
        y: card.padding
        width: card.width - card.padding * 2
        service: root.noise
        fullScreen: true
        hint: "or click the field · drag to shape it · esc leaves"
        onFullScreenRequested: root.dismiss()
      }
    }
  }
}
