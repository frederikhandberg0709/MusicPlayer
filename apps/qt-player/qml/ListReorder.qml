import QtQuick

// Drag-to-reorder for a ListView whose rows all have the same height.
//
// The grabbed row is drawn by `ghost`, a lifted copy that follows the pointer and lives
// in the view's content item. The original row hides itself (`from === index`) and every
// other row slides by `shiftFor(index) * rowStride` to open a gap where the ghost would
// land. The view auto-scrolls near its edges. On release the ghost settles into its new
// slot, and only then does `moveRequested(from, to)` fire (remove-then-insert indices),
// so the model can be rebuilt without tearing down a row in the middle of its own event.
Item {
    id: reorder

    required property ListView view
    required property Item ghost
    required property real rowHeight

    readonly property real rowStride: rowHeight + view.spacing
    readonly property bool active: from >= 0
    // True while the row is held; false once it has been dropped and is settling.
    readonly property bool lifted: active && !settling

    property int from: -1
    property int to: -1
    property var item: null
    property bool settling: false

    signal moveRequested(int from, int to)

    // The ghost is positioned in content coordinates, like the rows. A child declared inside
    // a ListView stays a child of the view itself, so move it into the content item;
    // otherwise it drifts from the pointer by contentY (e.g. the height of a list header).
    Component.onCompleted: ghost.parent = view.contentItem

    property real _slotY: 0        // content y of the dragged row's original slot
    property real _grabY: 0        // where the row was grabbed, from its top
    property real _pointerY: 0     // pointer y in view coordinates
    property int _savedCurrentIndex: -1

    // -1 / +1 when the row at `index` slides up / down to make room, else 0.
    function shiftFor(index) {
        if (!active || index === from)
            return 0
        if (index > from && index <= to)
            return -1
        if (index < from && index >= to)
            return 1
        return 0
    }

    // `row` is the delegate being dragged, `grabY` the press position within it and
    // `pointerY` the current pointer position in view coordinates.
    function begin(index, data, row, grabY, pointerY) {
        if (active)
            return
        _slotY = row.y
        _grabY = grabY
        _pointerY = pointerY
        item = data
        to = index
        from = index
        settling = false
        // The view never destroys its current item, so the row that holds the mouse
        // grab survives being scrolled out of view.
        _savedCurrentIndex = view.currentIndex
        view.currentIndex = index
        _reposition()
    }

    function move(pointerY) {
        _pointerY = pointerY
        _reposition()
    }

    function end(commit) {
        if (!active || settling)
            return
        if (!commit)
            to = from
        settling = true
        settleAnimation.to = _slotY + (to - from) * rowStride
        settleAnimation.restart()
    }

    function _reposition() {
        if (!active || settling)
            return
        var minY = _slotY - from * rowStride
        var maxY = _slotY + (view.count - 1 - from) * rowStride
        ghost.y = Math.max(minY, Math.min(maxY, view.contentY + _pointerY - _grabY))
        to = Math.max(0, Math.min(view.count - 1, from + Math.round((ghost.y - _slotY) / rowStride)))
    }

    function _finish() {
        var f = from
        var t = to
        var keepY = view.contentY
        // Clear the drag before the model is rebuilt: rows created while it is still
        // active would start out shifted and then visibly slide back into place.
        _clear()
        if (f !== t)
            moveRequested(f, t)
        _restoreView(keepY)
    }

    function _reset(keepY) {
        _clear()
        _restoreView(keepY)
    }

    function _clear() {
        settleAnimation.stop()
        from = -1
        to = -1
        item = null
        settling = false
    }

    function _restoreView(keepY) {
        // Restoring the current index can scroll the view, and rebuilding the model
        // resets it, so put the scroll position back afterwards.
        view.currentIndex = Math.min(_savedCurrentIndex, view.count - 1)
        var maxY = Math.max(view.originY - view.topMargin,
                            view.originY + view.contentHeight + view.bottomMargin - view.height)
        view.contentY = Math.max(view.originY - view.topMargin, Math.min(maxY, keepY))
    }

    NumberAnimation {
        id: settleAnimation
        target: reorder.ghost
        property: "y"
        duration: 200
        easing.type: Easing.OutCubic
        onFinished: reorder._finish()
    }

    Connections {
        target: reorder.view
        function onContentYChanged() { reorder._reposition() }
        // The rows were rebuilt underneath the drag (e.g. an external refresh): drop it.
        function onModelChanged() {
            if (reorder.active)
                reorder._reset(reorder.view.contentY)
        }
    }

    // Auto-scroll while the pointer is near (or past) the top or bottom edge.
    Timer {
        interval: 16
        repeat: true
        running: reorder.lifted
        onTriggered: {
            var v = reorder.view
            var edge = Math.min(48, v.height / 4)
            var p = reorder._pointerY
            var speed = 0
            if (p < edge)
                speed = -Math.min(1, (edge - p) / edge)
            else if (p > v.height - edge)
                speed = Math.min(1, (p - (v.height - edge)) / edge)
            if (speed === 0)
                return
            var minY = v.originY - v.topMargin
            var maxY = Math.max(minY, v.originY + v.contentHeight + v.bottomMargin - v.height)
            var y = Math.max(minY, Math.min(maxY, v.contentY + speed * 14))
            if (y !== v.contentY)
                v.contentY = y
        }
    }
}
