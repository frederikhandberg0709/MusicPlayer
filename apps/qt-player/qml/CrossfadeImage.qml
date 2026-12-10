import QtQuick

// Image that crossfades when `source` changes: the old picture stays put while the new one
// loads in a second slot, then the new one fades in on top. Fading to/from "no image" fades
// the whole thing. Uses only opacity/z (never `visible`), so it is safe inside a hidden
// MultiEffect source item.
Item {
    id: root

    property string source: ""
    property int sourceSize: 256
    property int duration: 600
    property int fillMode: Image.PreserveAspectCrop
    property bool mipmap: false

    // True while an image (rather than nothing) is being shown
    readonly property bool hasImage: shownSource.length > 0
    property string shownSource: ""
    property Item frontImage: imgA

    function backImage() {
        return frontImage === imgA ? imgB : imgA
    }

    function load() {
        if (source.length === 0) {
            shownSource = ""
            return
        }
        if (source === shownSource)
            return
        var back = backImage()
        if (back.source.toString() === source && back.status === Image.Ready) {
            swap(back)
            return
        }
        back.source = source
    }

    function check(img) {
        if (img !== backImage() || img.source.toString() !== root.source)
            return
        if (img.status === Image.Ready)
            swap(img)
        else if (img.status === Image.Error)
            shownSource = ""
    }

    function swap(img) {
        var wasEmpty = !hasImage
        frontImage = img
        shownSource = root.source
        if (wasEmpty || root.duration <= 0) {
            fadeIn.stop()
            img.opacity = 1.0
        } else {
            fadeIn.stop()
            img.opacity = 0.0
            fadeIn.target = img
            fadeIn.start()
        }
    }

    onSourceChanged: load()
    Component.onCompleted: load()

    NumberAnimation {
        id: fadeIn
        property: "opacity"
        to: 1.0
        duration: root.duration
        easing.type: Easing.InOutQuad
    }

    Item {
        anchors.fill: parent
        opacity: root.hasImage ? 1.0 : 0.0
        Behavior on opacity {
            enabled: root.duration > 0
            NumberAnimation { duration: root.duration; easing.type: Easing.InOutQuad }
        }

        Image {
            id: imgA
            anchors.fill: parent
            z: root.frontImage === imgA ? 1 : 0
            sourceSize.width: root.sourceSize
            sourceSize.height: root.sourceSize
            fillMode: root.fillMode
            asynchronous: true
            cache: true
            smooth: true
            mipmap: root.mipmap
            onStatusChanged: root.check(imgA)
        }

        Image {
            id: imgB
            anchors.fill: parent
            z: root.frontImage === imgB ? 1 : 0
            sourceSize.width: root.sourceSize
            sourceSize.height: root.sourceSize
            fillMode: root.fillMode
            asynchronous: true
            cache: true
            smooth: true
            mipmap: root.mipmap
            onStatusChanged: root.check(imgB)
        }
    }
}
