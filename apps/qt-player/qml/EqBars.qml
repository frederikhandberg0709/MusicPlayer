import QtQuick

// Tiny bouncing equalizer bars shown next to the track that is playing.
Item {
    id: root

    property color color: "#A78BFA"
    property bool running: true
    property int barCount: 3

    implicitWidth: 14
    implicitHeight: 12
    Accessible.ignored: true

    Row {
        anchors.fill: parent
        spacing: 2

        Repeater {
            model: root.barCount

            Rectangle {
                id: bar
                required property int index
                readonly property real minH: root.height * 0.22
                width: (root.width - (root.barCount - 1) * 2) / root.barCount
                height: minH
                anchors.bottom: parent.bottom
                radius: width / 2
                color: root.color

                SequentialAnimation on height {
                    running: root.running
                    loops: Animation.Infinite
                    alwaysRunToEnd: false
                    NumberAnimation {
                        to: root.height * [1.0, 0.65, 0.85][bar.index % 3]
                        duration: [420, 330, 520][bar.index % 3]
                        easing.type: Easing.InOutSine
                    }
                    NumberAnimation {
                        to: root.height * [0.3, 0.9, 0.4][bar.index % 3]
                        duration: [360, 470, 300][bar.index % 3]
                        easing.type: Easing.InOutSine
                    }
                }

                states: State {
                    when: !root.running
                    PropertyChanges { bar.height: root.height * [0.45, 0.8, 0.6][bar.index % 3] }
                }
            }
        }
    }
}
