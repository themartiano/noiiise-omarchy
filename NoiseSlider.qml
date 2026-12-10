import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// A titled slider as in Omarchy's audio panel: a small bold header with the
// value at its right, over a PanelSlider. The header lines up with the track.
Column {
  id: root

  property var bar: null
  property string title: ""
  property real value: 0
  property real minimum: 0
  property real maximum: 1
  property real step: 0.05
  property var valueText: function(v) { return String(v) }
  property string fontFamily: Style.font.family

  readonly property real shownValue: slider.dragging ? slider.liveValue : value
  // The panel's text color, as the rest of the card, rather than the bar's.
  readonly property color foreground: Commons.Color.popups.text

  signal moved(real value)

  spacing: 0

  Item {
    width: parent.width
    implicitHeight: Math.max(header.implicitHeight, amount.implicitHeight)

    PanelSectionHeader {
      id: header
      anchors.left: parent.left
      anchors.leftMargin: slider.knobSize / 2
      anchors.verticalCenter: parent.verticalCenter
      text: root.title
      foreground: root.foreground
      fontFamily: root.fontFamily
    }

    Text {
      id: amount
      anchors.right: parent.right
      anchors.rightMargin: slider.knobSize / 2
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: root.valueText(root.shownValue)
      color: Qt.darker(root.foreground, 1.4)
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      font.bold: true
    }
  }

  PanelSlider {
    id: slider
    width: parent.width
    bar: root.bar
    minimum: root.minimum
    maximum: root.maximum
    step: root.step
    value: root.value
    fillColor: root.foreground
    knobColor: root.foreground
    trackColor: Style.selectedFillFor(root.foreground, Commons.Color.accent)
    onMoved: function(v) { root.moved(v) }
  }
}
