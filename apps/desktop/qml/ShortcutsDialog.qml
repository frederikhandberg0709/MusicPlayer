import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Music.Player

Dialog {
    id: root

    required property var theme

    title: qsTr("Keyboard Shortcuts & Gestures")
    modal: true
    anchors.centerIn: Overlay.overlay
    standardButtons: Dialog.Close
    width: Math.min(parent ? parent.width - 32 : 460, 480)
    height: Math.min(parent ? parent.height - 64 : 520, 520)

    readonly property var shortcutsList: [
        { keys: "Space", desc: qsTr("Play / Pause current track") },
        { keys: "Ctrl/Cmd + F", desc: qsTr("Jump to instant Search") },
        { keys: "Ctrl/Cmd + O", desc: qsTr("Open local audio file") },
        { keys: "Ctrl/Cmd + Shift + O", desc: qsTr("Add watched music folder") },
        { keys: "Left / Right", desc: qsTr("Seek backward / forward 5 seconds (Shift: 15s)") },
        { keys: "Ctrl/Cmd + Left / Right", desc: qsTr("Previous / Next track") },
        { keys: "Ctrl/Cmd + Up / Down", desc: qsTr("Volume up / down 5%") },
        { keys: "M", desc: qsTr("Mute / Unmute volume") },
        { keys: "S / R", desc: qsTr("Cycle Shuffle / Repeat mode") },
        { keys: "Q", desc: qsTr("Toggle Playback Queue pane") },
        { keys: "Ctrl/Cmd + 1..4", desc: qsTr("Switch Library / Playlists / Search / Settings") },
        { keys: "Ctrl/Cmd + ,", desc: qsTr("Open Settings") },
        { keys: "Ctrl/Cmd + Shift + T", desc: qsTr("Cycle Dark / Light / OLED Black theme") },
        { keys: "Esc", desc: qsTr("Close full-screen player or Queue panel") },
        { keys: qsTr("Mobile Swipe"), desc: qsTr("Swipe mini-player left/right to skip, pull up for full player") }
    ]

    ListView {
        id: shortcutsListView
        anchors.fill: parent
        clip: true
        spacing: 6
        model: root.shortcutsList
        boundsBehavior: (Qt.platform.os === "ios" || Qt.platform.os === "android") ? Flickable.DragAndOvershootBounds : Flickable.StopAtBounds
        rebound: Transition { NumberAnimation { properties: "x,y"; duration: 420; easing.type: Easing.OutQuint } }
        Component.onCompleted: ScrollPhysics.installOverscrollFilter(shortcutsListView)
        ScrollBar.vertical: OverlayScrollBar {
            policy: shortcutsListView.contentHeight + shortcutsListView.topMargin + shortcutsListView.bottomMargin > shortcutsListView.height + 0.5
                ? ScrollBar.AsNeeded
                : ScrollBar.AlwaysOff
        }
        Accessible.role: Accessible.List
        Accessible.name: qsTr("Keyboard shortcuts and touch gestures reference")

        delegate: Rectangle {
            required property var modelData
            width: ListView.view.width
            height: 36
            radius: 6
            color: root.theme.bgSurfaceAlt
            border.color: root.theme.borderSubtle
            border.width: 1

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 10
                anchors.rightMargin: 10
                spacing: 10

                Rectangle {
                    radius: 4
                    color: root.theme.bgElevated
                    border.color: root.theme.borderStrong
                    implicitWidth: keyLbl.implicitWidth + 14
                    implicitHeight: 24

                    Label {
                        id: keyLbl
                        anchors.centerIn: parent
                        text: modelData.keys
                        color: root.theme.textAccent
                        font.pixelSize: 11
                        font.family: "monospace"
                        font.weight: Font.DemiBold
                    }
                }

                Label {
                    Layout.fillWidth: true
                    text: modelData.desc
                    color: root.theme.textPrimary
                    font.pixelSize: 12
                    elide: Text.ElideRight
                }
            }
        }
    }
}
