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
// Panel: the field fills it. Keys: Space or Enter plays and pauses, Up/Down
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
    if (service) service.setMono(mono)
  }

  onBarChanged: bindService()
  onMonoChanged: if (service) service.setMono(mono)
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
          root.service.setMono(!root.service.mono)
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

        // One quiet line: where the noise sits, and how loud.
        Item {
          width: parent.width
          height: Math.max(stateLabel.implicitHeight, level.implicitHeight)

          Text {
            id: stateLabel
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: !root.service ? "starting"
              : root.service.error !== "" ? root.service.error
              : (root.playing ? "▸ " : "‖ ") + root.describe(root.service.brightness)
                + (root.service.mono ? " · mono" : "")
            color: root.service && root.service.error !== "" ? Commons.Color.urgent : Commons.Color.popups.text
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            elide: Text.ElideRight
            width: parent.width - level.width - Style.space(12)
          }

          Text {
            id: level
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: root.volumePercent + "%"
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
          }
        }

        // Shown until noise has played once.
        Text {
          visible: root.service ? !root.service.hasPlayed : true
          width: parent.width
          textFormat: Text.PlainText
          text: "click to play · drag ↕ volume · drag ↔ deep to bright · f full screen"
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.Wrap
        }
      }
    }
  }
}
