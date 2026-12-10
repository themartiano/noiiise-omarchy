import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// The card's controls, in Omarchy's own parts: a play button with the state
// beside it and the mono and full screen actions at the right, then the audio
// panel's sliders for volume and tone. Used under the panel's field and at the
// bottom of the full screen field.
Column {
  id: root

  property var service: null
  // The bar the panel hangs from; null in full screen, where the popup
  // colors stand in for it.
  property var bar: null
  property string fontFamily: Style.font.family
  // In full screen the right-hand action leaves it instead of entering it.
  property bool fullScreen: false
  // The state line before noise has played once.
  property string hint: "or click the field · drag to shape it"

  signal fullScreenRequested()

  readonly property bool playing: service ? service.playing : false
  readonly property color text: Commons.Color.popups.text
  readonly property color dim: Qt.darker(text, 1.55)

  QtObject {
    id: popupColors
    property color foreground: root.text
    property color background: Commons.Color.popups.background
  }
  readonly property var sliderBar: bar || popupColors

  function describe(brightness) {
    if (brightness < 0.2) return "deep"
    if (brightness < 0.45) return "warm"
    if (brightness < 0.7) return "soft"
    return "bright"
  }

  spacing: Style.spacing.panelGap

  // A fixed height, so the card never changes size under the pointer.
  Item {
    width: parent.width
    height: Math.max(playButton.height, Math.ceil(stateLabel.implicitHeight))

    PanelActionButton {
      id: playButton
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      iconText: root.playing ? "󰏤" : "󰐊"  // pause, play
      tooltipText: root.playing ? "Pause · space" : "Play · space"
      foreground: root.text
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
        : !root.service.hasPlayed && !root.playing ? root.hint
        : (root.playing ? "playing" : "paused") + (root.service.mono ? " · mono" : "")
      color: root.service && root.service.error !== "" ? Commons.Color.urgent
        : root.service && !root.service.hasPlayed && !root.playing ? root.dim
        : root.text
      font.family: root.fontFamily
      font.pixelSize: Style.font.body
      elide: Text.ElideRight
    }

    PanelActionButton {
      id: monoButton
      anchors.right: fullButton.left
      anchors.rightMargin: Style.space(2)
      anchors.verticalCenter: parent.verticalCenter
      iconText: "󰋋"  // headphones
      tooltipText: root.service && root.service.mono ? "Mono is on · m" : "Mono · m"
      foreground: root.service && root.service.mono ? Commons.Color.accent : root.dim
      hoverColor: root.service && root.service.mono ? Commons.Color.accent : root.text
      fontFamily: root.fontFamily
      enabled: !!root.service
      onClicked: root.service.setMono(!root.service.mono, true)
    }

    PanelActionButton {
      id: fullButton
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      iconText: root.fullScreen ? "󰊔" : "󰊓"  // fullscreen-exit, fullscreen
      tooltipText: root.fullScreen ? "Leave full screen · esc" : "Full screen · f"
      foreground: root.dim
      hoverColor: root.text
      fontFamily: root.fontFamily
      enabled: !!root.service
      onClicked: root.fullScreenRequested()
    }
  }

  NoiseSlider {
    width: parent.width
    bar: root.sliderBar
    title: "Volume"
    minimum: 0.01
    value: root.service ? root.service.volume : 0.6
    valueText: function(v) { return Math.round(v * 100) + "%" }
    fontFamily: root.fontFamily
    onMoved: function(v) { if (root.service) root.service.setVolume(v) }
  }

  NoiseSlider {
    width: parent.width
    bar: root.sliderBar
    title: "Tone"
    minimum: 0
    value: root.service ? root.service.brightness : 0.1
    valueText: function(v) { return root.describe(v) }
    fontFamily: root.fontFamily
    onMoved: function(v) { if (root.service) root.service.setBrightness(v) }
  }
}
