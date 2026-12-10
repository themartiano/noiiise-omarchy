import QtQuick
import Quickshell
import Quickshell.Hyprland
import qs.Commons
import qs.Commons as Commons
import qs.Ui

import "Store.js" as Store

// The bar mark and its panel.
//
// Bar: left click opens the field; right or middle click plays or pauses;
// scrolling over the mark changes the volume. The mark is full strength while
// noise plays and dimmed while paused.
//
// Panel: the field, a play button, mono and full screen, and sliders for
// volume and tone (deep to bright), like Omarchy's audio panel. Keys: Space or Enter plays and pauses, Up/Down
// (k/j) volume, Left/Right (h/l) deeper and brighter, Shift for fine steps,
// f full screen, m mono, Esc closes, Tab moves to the next panel.
Panel {
  id: root

  moduleName: "martiano.noiiise"
  // The service answers the plugin's IPC target; this widget is one per bar.
  manageIpc: false

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property color dim: Qt.darker(Commons.Color.popups.text, 1.55)

  readonly property bool mono: setting("mono", false)
  readonly property bool showLevel: setting("showLevel", false)

  // --- the service --------------------------------------------------------

  property var service: null

  function bindService() {
    var host = bar && bar.shell ? bar.shell : null
    var found = host && typeof host.serviceFor === "function" ? host.serviceFor("martiano.noiiise") : null
    // Replacement bars hand widgets a facade without services; see Store.js.
    if (!found) found = Store.get()
    if (found && found !== service) service = found
    // A choice made in the panel outlasts the setting each bar passes on.
    if (service && !service.monoSaved) service.setMono(mono, false)
  }

  onBarChanged: bindService()
  onMonoChanged: if (service) service.followMonoSetting(mono)
  Component.onCompleted: bindService()
  // The service may come up after this widget.
  Timer {
    interval: 250
    repeat: true
    running: root.service === null
    onTriggered: root.bindService()
  }

  readonly property bool playing: service ? service.playing : false
  readonly property int volumePercent: service ? Math.round(service.volume * 100) : 60
  readonly property int brightnessPercent: service ? Math.round(service.brightness * 100) : 10

  // `omarchy-shell martiano.noiiise open` opens the panel on the focused screen.
  Connections {
    target: root.service
    function onPanelRequested() {
      var window = button.QsWindow.window
      var focused = Hyprland.focusedMonitor
      if (!window || !window.screen || (focused && focused.name !== window.screen.name)) return
      root.open()
    }
    function onPanelCloseRequested() { root.close() }
  }

  function describe(brightness) {
    if (brightness < 0.2) return "deep"
    if (brightness < 0.45) return "warm"
    if (brightness < 0.7) return "soft"
    return "bright"
  }

  // --- bar ----------------------------------------------------------------

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    labelText: root.showLevel && root.playing ? root.volumePercent + "%" : ""
    tooltipText: !root.service ? "Noiiise"
      : root.service.error !== "" ? "Noiiise · " + root.service.error
      : "Noiiise · " + (root.playing ? "playing" : "paused") + " · " + root.describe(root.service.brightness)
        + " · " + root.volumePercent + "%"
    iconComponent: Component {
      Item {
        Mark {
          x: (parent.width - width) / 2
          y: (parent.height - height) / 2
          iconSize: button.iconSize
          color: root.playing ? root.barForeground : Qt.darker(root.barForeground, 1.55)
        }
      }
    }
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton || mouseButton === Qt.MiddleButton) {
        if (root.service) root.service.toggle()
      } else {
        root.toggle()
      }
    }
    onWheelMoved: function(delta) {
      if (root.service) root.service.adjustVolume(delta / 120 * 0.04)
    }
  }

  // --- panel --------------------------------------------------------------

  readonly property int panelWidth: Style.space(380)
  readonly property int fieldHeight: Style.space(236)

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: root.panelWidth
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(640))

    content: PanelKeyCatcher {
      id: keys
      anchors.fill: parent
      implicitHeight: column.implicitHeight

      onActivateRequested: if (root.service) root.service.toggle()
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onMoveRequested: function(dx, dy) {
        if (!root.service) return
        var step = keys.shiftHeld ? 0.01 : 0.05
        if (dy !== 0) root.service.adjustVolume(-dy * step)
        else root.service.adjustBrightness(dx * step)
      }
      onTextKey: function(text) {
        if (!root.service) return
        if (text === "f" || text === "F") {
          root.close()
          root.service.toggleImmersive()
        } else if (text === "m" || text === "M") {
          root.service.setMono(!root.service.mono, true)
        }
      }

      Column {
        id: column
        width: parent.width
        spacing: Style.spacing.panelGap

        Field {
          id: field
          width: parent.width
          height: root.fieldHeight
          service: root.service
          active: root.opened
          baseColor: root.service ? root.service.popupBackground : Commons.Color.popups.background
          radius: Math.max(2, Style.cornerRadius - Style.spacing.popupPadding / 2)
        }

        // Omarchy's own controls: a play button with the state beside it and
        // the mono and full screen actions at the right, then the audio
        // panel's sliders. A fixed height, so the card never changes size
        // under the pointer.
        Item {
          width: parent.width
          height: Math.max(playButton.height, Math.ceil(stateLabel.implicitHeight))

          PanelActionButton {
            id: playButton
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            iconText: root.playing ? "\udb80\udfe4" : "\udb81\udc0a"  // pause, play
            tooltipText: root.playing ? "Pause · space" : "Play · space"
            foreground: Commons.Color.popups.text
            fontFamily: root.fontFamily
            enabled: !!root.service
            onClicked: root.service.toggle()
          }

          Text {
            id: stateLabel
            anchors.left: playButton.right
            anchors.leftMargin: Style.space(6)
            anchors.right: monoButton.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: !root.service ? "starting"
              : root.service.error !== "" ? root.service.error
              : !root.service.hasPlayed && !root.playing ? "or click the field · drag to shape it"
              : (root.playing ? "playing" : "paused") + (root.service.mono ? " · mono" : "")
            color: root.service && root.service.error !== "" ? Commons.Color.urgent
              : root.service && !root.service.hasPlayed && !root.playing ? root.dim
              : Commons.Color.popups.text
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            elide: Text.ElideRight
          }

          PanelActionButton {
            id: monoButton
            anchors.right: fullButton.left
            anchors.rightMargin: Style.space(2)
            anchors.verticalCenter: parent.verticalCenter
            iconText: "\udb80\udecb"  // headphones
            tooltipText: root.service && root.service.mono ? "Mono is on · m" : "Mono · m"
            foreground: root.service && root.service.mono ? Commons.Color.accent : root.dim
            hoverColor: root.service && root.service.mono ? Commons.Color.accent : Commons.Color.popups.text
            fontFamily: root.fontFamily
            enabled: !!root.service
            onClicked: root.service.setMono(!root.service.mono, true)
          }

          PanelActionButton {
            id: fullButton
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            iconText: "\udb80\ude93"  // fullscreen
            tooltipText: "Full screen · f"
            foreground: root.dim
            hoverColor: Commons.Color.popups.text
            fontFamily: root.fontFamily
            enabled: !!root.service
            onClicked: {
              root.close()
              root.service.toggleImmersive()
            }
          }
        }

        NoiseSlider {
          width: parent.width
          bar: root.bar
          title: "Volume"
          minimum: 0.01
          value: root.service ? root.service.volume : 0.6
          valueText: function(v) { return Math.round(v * 100) + "%" }
          fontFamily: root.fontFamily
          onMoved: function(v) { if (root.service) root.service.setVolume(v) }
        }

        NoiseSlider {
          width: parent.width
          bar: root.bar
          title: "Tone"
          minimum: 0
          value: root.service ? root.service.brightness : 0.1
          valueText: function(v) { return root.describe(v) }
          fontFamily: root.fontFamily
          onMoved: function(v) { if (root.service) root.service.setBrightness(v) }
        }
      }
    }
  }
}
