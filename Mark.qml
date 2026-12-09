pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons
import qs.Commons as Commons

// The three dotted i's of the Noiiise wordmark (docs/branding/wordmark.svg in
// the app), drawn natively so they stay crisp in a small bar slot. Geometry
// is the wordmark's own: the middle i stands taller than the two beside it.
Item {
  id: root

  property real iconSize: Style.font.icon
  property color color: Commons.Color.foreground

  // Wordmark units: the i's span x 362...547 and y 0...270.
  readonly property real unit: iconSize / 270
  width: 185 * unit
  height: iconSize
  implicitWidth: width
  implicitHeight: height

  Repeater {
    model: [
      { x: 362, dot: 33, stem: 89 },
      { x: 433, dot: 0, stem: 56 },
      { x: 505, dot: 33, stem: 89 }
    ]

    Item {
      id: letter
      required property var modelData
      x: (modelData.x - 362) * root.unit
      width: 42 * root.unit
      height: root.height

      Rectangle {
        y: letter.modelData.dot * root.unit
        width: parent.width
        height: width
        radius: width / 2
        color: root.color
        antialiasing: true
      }

      Rectangle {
        y: letter.modelData.stem * root.unit
        width: parent.width
        height: (270 - letter.modelData.stem) * root.unit
        radius: width / 2
        color: root.color
        antialiasing: true
      }
    }
  }
}
