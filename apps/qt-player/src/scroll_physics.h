#pragma once

#include <QVariant>

// Installs a wheel-event filter on a Qt Quick Flickable (ListView, GridView,
// Flickable) that gives phased trackpad gestures macOS-style elastic
// rubber-band overscroll with a critically-damped spring rebound, while
// leaving discrete mouse-wheel scrolling clamped at the bounds.
// Installing twice on the same item is a no-op.
void installOverscrollFilter(const QVariant &item);
