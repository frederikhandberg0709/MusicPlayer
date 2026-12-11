#include "scroll_physics.h"

#include <QAbstractAnimation>
#include <QElapsedTimer>
#include <QMetaObject>
#include <QMouseEvent>
#include <QPointer>
#include <QQuickItem>
#include <QQuickWindow>
#include <QTimer>
#include <QWheelEvent>
#include <algorithm>
#include <cmath>
#include <functional>

namespace {

class SpringReboundAnimation final : public QAbstractAnimation {
public:
    explicit SpringReboundAnimation(QObject *parent, std::function<void(int)> onTick)
        : QAbstractAnimation(parent)
        , onTick_(std::move(onTick))
    {
    }

    int duration() const override { return -1; }

protected:
    void updateCurrentTime(int currentTime) override
    {
        if (onTick_)
            onTick_(currentTime);
    }

private:
    std::function<void(int)> onTick_;
};

// Provides native macOS-style elastic rubber-band overscroll and VSync-driven
// critically-damped spring rebound for phased trackpad scroll gestures on a
// Qt Quick Flickable, while leaving discrete mouse-wheel scrolling untouched.
class ListOverscrollFilter final : public QObject {
public:
    static constexpr double kRubberBandCoefficient = 0.55;
    static constexpr double kMinRubberBandDim = 80.0;
    static constexpr double kMaxRubberBandDim = 640.0;
    static constexpr double kSpringOmega = 12.0; // rad/s; momentum peak at ~83ms
    static constexpr double kBoundEpsilon = 0.01;
    static constexpr double kSettleEpsilonPx = 0.30;
    static constexpr double kSettleEpsilonVel = 8.0;
    static constexpr double kMaxReboundSeconds = 1.6;
    static constexpr double kVelocityStaleMs = 45.0;
    static constexpr double kMaxMomentumOvershootRatio = 0.30;
    // Inertia events arrive every frame; a gap this long (generous, for stalled frames) means
    // they belong to another gesture.
    static constexpr quint64 kOwnedGestureGapMs = 400;

    explicit ListOverscrollFilter(QQuickItem *flickable)
        : QObject(flickable)
        , flickable_(flickable)
        , reboundAnim_(this, [this](int elapsedMs) { stepRebound(elapsedMs); })
    {
        // Desktop lists scroll via wheel/trackpad/scrollbar, never mouse click+drag.
        // TouchBegin re-enables interactive flicking on touchscreen laptops.
        flickable_->setProperty("interactive", false);
        flickable_->setAcceptTouchEvents(true);
        flickable_->installEventFilter(this);

        QObject::connect(flickable_, &QQuickItem::visibleChanged, this, [this]() {
            if (!flickable_ || flickable_->isVisible())
                return;
            stopRebound();
            inMomentum_ = false;
            inMomentumOvershoot_ = false;
            gestureActive_ = false;
            ownsGesture_ = false;
            rawOverscroll_ = 0.0;
            clampContentYToBounds();
        });

        if (auto *contentItem = flickable_->property("contentItem").value<QQuickItem *>()) {
            QObject::connect(contentItem, &QQuickItem::yChanged, this, [this]() {
                if (updatingContentY_)
                    return;
                stopRebound();
                inMomentumOvershoot_ = false;
                rawOverscroll_ = 0.0;
            });
        }
    }

protected:
    bool eventFilter(QObject *watched, QEvent *event) override
    {
        if (watched != flickable_ || !flickable_)
            return false;

        if (event->type() == QEvent::TouchBegin) {
            if (!flickable_->property("interactive").toBool())
                flickable_->setProperty("interactive", true);
            return false;
        }
        if (event->type() == QEvent::MouseButtonPress) {
            auto *mouse = static_cast<QMouseEvent *>(event);
            if (mouse->source() == Qt::MouseEventNotSynthesized
                && flickable_->property("interactive").toBool()) {
                flickable_->setProperty("interactive", false);
            }
            return false;
        }
        if (event->type() != QEvent::Wheel)
            return false;
        if (!flickable_->isVisible() || !flickable_->isEnabled())
            return false;

        auto *wheel = static_cast<QWheelEvent *>(event);

        // Horizontal-only Flickable (Flickable.HorizontalFlick == 1):
        // scroll horizontally on X wheel deltas and let vertical wheel events bubble to parent.
        if (flickable_->property("flickableDirection").toInt() == 1) {
            double deltaX = 0.0;
            if (!wheel->pixelDelta().isNull()) {
                deltaX = static_cast<double>(wheel->pixelDelta().x());
            } else if (!wheel->angleDelta().isNull()) {
                deltaX = static_cast<double>(wheel->angleDelta().x()) * 0.4;
            }
            if (deltaX == 0.0)
                return false;
            const double minX = minContentX();
            const double maxX = maxContentX();
            if (maxX <= minX)
                return false;
            const double curX = currentContentX();
            const double nextX = std::clamp(curX - deltaX, minX, maxX);
            if (nextX != curX)
                flickable_->setProperty("contentX", nextX);
            wheel->accept();
            return true;
        }

        const Qt::ScrollPhase phase = wheel->phase();

        // Leave discrete scroll wheels (NoScrollPhase) to QQuickFlickable when interactive.
        // Non-interactive desktop flickables (where click-drag is reserved for
        // drag-and-drop) still need discrete wheel scrolling handled here.
        if (phase == Qt::NoScrollPhase) {
            if (isRebounding() || isOverscrolled()) {
                stopRebound();
                inMomentum_ = false;
                inMomentumOvershoot_ = false;
                gestureActive_ = false;
                rawOverscroll_ = 0.0;
                clampContentYToBounds();
            }
            if (!flickable_->property("interactive").toBool()) {
                double deltaY = 0.0;
                if (!wheel->pixelDelta().isNull()) {
                    deltaY = static_cast<double>(wheel->pixelDelta().y());
                } else if (!wheel->angleDelta().isNull()) {
                    deltaY = static_cast<double>(wheel->angleDelta().y()) * 0.4;
                }
                if (deltaY != 0.0) {
                    const double minY = minContentY();
                    const double maxY = maxContentY();
                    if (maxY > minY) {
                        const double nextY = std::clamp(currentContentY() - deltaY, minY, maxY);
                        if (nextY != currentContentY())
                            setContentY(nextY);
                        wheel->accept();
                        return true;
                    }
                }
            }
            return false;
        }

        // Stop any internal QQuickFlickable kinetic timeline so it never fights us.
        QMetaObject::invokeMethod(flickable_, "cancelFlick", Qt::DirectConnection);

        double deltaY = 0.0;
        if (!wheel->pixelDelta().isNull()) {
            deltaY = static_cast<double>(wheel->pixelDelta().y());
        } else if (!wheel->angleDelta().isNull()) {
            deltaY = static_cast<double>(wheel->angleDelta().y()) * 0.5;
        }
        const double stepY = -deltaY;

        // Qt sends each scroll event to whatever is under the pointer, so when something that
        // was under the pointer moves away mid-gesture (the full-screen player swiped down),
        // the rest of that gesture's inertia lands here. Like a native scroll view, only
        // scroll on inertia from a gesture this list was tracking: its own begin/update or
        // momentum came just before. Fingers resting mid-gesture send nothing, but the next
        // movement is an update, which re-establishes ownership before any momentum.
        const quint64 eventMs = wheel->timestamp();
        if (phase == Qt::ScrollBegin || phase == Qt::ScrollUpdate) {
            ownsGesture_ = true;
            lastOwnedEventMs_ = eventMs;
        } else if (phase == Qt::ScrollMomentum) {
            const bool recent = ownsGesture_ && eventMs >= lastOwnedEventMs_
                && eventMs - lastOwnedEventMs_ <= kOwnedGestureGapMs;
            if (!recent) {
                ownsGesture_ = false;
                wheel->accept();
                return true;
            }
            lastOwnedEventMs_ = eventMs;
        } else if (phase == Qt::ScrollEnd) {
            const bool owned = ownsGesture_;
            ownsGesture_ = false;
            if (!owned) {
                wheel->accept();
                return true;
            }
        }

        switch (phase) {
        case Qt::ScrollBegin:
            stopRebound();
            inMomentum_ = false;
            inMomentumOvershoot_ = false;
            gestureActive_ = true;
            resetVelocity();
            syncRawOverscrollFromCurrentY();
            if (stepY != 0.0) {
                recordVelocity(stepY, wheel->timestamp());
                applyTrackpadDelta(stepY);
            }
            wheel->accept();
            return true;

        case Qt::ScrollUpdate:
            if (!gestureActive_) {
                stopRebound();
                inMomentum_ = false;
                inMomentumOvershoot_ = false;
                gestureActive_ = true;
                resetVelocity();
                syncRawOverscrollFromCurrentY();
            } else if (isRebounding()) {
                stopRebound();
                syncRawOverscrollFromCurrentY();
            }
            if (stepY != 0.0) {
                recordVelocity(stepY, wheel->timestamp());
                applyTrackpadDelta(stepY);
            }
            wheel->accept();
            return true;

        case Qt::ScrollMomentum:
            handleMomentum(stepY, wheel->timestamp());
            wheel->accept();
            return true;

        case Qt::ScrollEnd:
            handleScrollEnd(wheel->timestamp());
            wheel->accept();
            return true;

        case Qt::NoScrollPhase:
            break;
        }

        return false;
    }

private:
    static double rubberBand(double rawDistance, double dim)
    {
        if (rawDistance <= 0.0 || dim <= 0.0)
            return 0.0;
        return (rawDistance * dim * kRubberBandCoefficient)
            / (dim + kRubberBandCoefficient * rawDistance);
    }

    static double inverseRubberBand(double visualOffset, double dim)
    {
        if (visualOffset <= 0.0 || dim <= 0.0)
            return 0.0;
        const double clamped = std::min(visualOffset, dim * 0.95);
        return (clamped * dim) / (kRubberBandCoefficient * (dim - clamped));
    }

    static double rubberBandSlope(double rawDistance, double dim)
    {
        if (dim <= 0.0)
            return 0.0;
        const double r = std::max(0.0, rawDistance);
        const double denom = dim + kRubberBandCoefficient * r;
        return (kRubberBandCoefficient * dim * dim) / (denom * denom);
    }

    double rubberBandDim() const
    {
        const double h = flickable_ ? flickable_->height() : 480.0;
        if (h <= 0.0)
            return 480.0;
        return std::clamp(h, kMinRubberBandDim, kMaxRubberBandDim);
    }

    double currentContentX() const
    {
        return flickable_ ? flickable_->property("contentX").toDouble() : 0.0;
    }

    double minContentX() const
    {
        if (!flickable_)
            return 0.0;
        const double originX = flickable_->property("originX").toDouble();
        const double leftMargin = flickable_->property("leftMargin").toDouble();
        return originX - leftMargin;
    }

    double maxContentX() const
    {
        if (!flickable_)
            return 0.0;
        const double originX = flickable_->property("originX").toDouble();
        const double leftMargin = flickable_->property("leftMargin").toDouble();
        const double rightMargin = flickable_->property("rightMargin").toDouble();
        const double contentW = flickable_->property("contentWidth").toDouble();
        const double viewW = flickable_->width();
        const double minX = originX - leftMargin;
        return std::max(minX, originX + contentW + rightMargin - viewW);
    }

    double currentContentY() const
    {
        return flickable_ ? flickable_->property("contentY").toDouble() : 0.0;
    }

    double minContentY() const
    {
        if (!flickable_)
            return 0.0;
        const double originY = flickable_->property("originY").toDouble();
        const double topMargin = flickable_->property("topMargin").toDouble();
        return originY - topMargin;
    }

    double maxContentY() const
    {
        if (!flickable_)
            return 0.0;
        const double originY = flickable_->property("originY").toDouble();
        const double topMargin = flickable_->property("topMargin").toDouble();
        const double bottomMargin = flickable_->property("bottomMargin").toDouble();
        const double contentH = flickable_->property("contentHeight").toDouble();
        const double viewH = flickable_->height();
        const double minY = originY - topMargin;
        return std::max(minY, originY + contentH + bottomMargin - viewH);
    }

    void setContentY(double y)
    {
        if (!flickable_)
            return;
        updatingContentY_ = true;
        flickable_->setProperty("contentY", y);
        lastWrittenContentY_ = currentContentY();
        hasLastWrittenContentY_ = true;
        updatingContentY_ = false;
    }

    bool isOverscrolled() const
    {
        const double y = currentContentY();
        const double minY = minContentY();
        const double maxY = maxContentY();
        return y < minY - kBoundEpsilon || y > maxY + kBoundEpsilon;
    }

    bool isRebounding() const
    {
        return reboundAnim_.state() == QAbstractAnimation::Running;
    }

    void stopRebound()
    {
        if (isRebounding()) {
            stoppingRebound_ = true;
            reboundAnim_.stop();
            stoppingRebound_ = false;
        }
    }

    void clampContentYToBounds()
    {
        const double y = currentContentY();
        const double minY = minContentY();
        const double maxY = maxContentY();
        if (y < minY)
            setContentY(minY);
        else if (y > maxY)
            setContentY(maxY);
    }

    void resetVelocity()
    {
        recentVelocityY_ = 0.0;
        hasLastEventTimestamp_ = false;
        lastEventTimestamp_ = 0;
        lastMoveTimer_.invalidate();
    }

    void recordVelocity(double stepY, quint64 eventTimestamp)
    {
        double dtMs = 1000.0 / 60.0;
        bool hadPrevious = lastMoveTimer_.isValid() || hasLastEventTimestamp_;
        if (hasLastEventTimestamp_ && eventTimestamp > lastEventTimestamp_) {
            dtMs = static_cast<double>(eventTimestamp - lastEventTimestamp_);
        } else if (lastMoveTimer_.isValid()) {
            dtMs = static_cast<double>(lastMoveTimer_.elapsed());
        }

        const double dtSec = std::clamp(dtMs / 1000.0, 0.004, 0.1);
        const double instantVel = stepY / dtSec;

        if (!hadPrevious || dtMs > 80.0) {
            recentVelocityY_ = instantVel;
        } else {
            recentVelocityY_ = 0.65 * instantVel + 0.35 * recentVelocityY_;
        }

        if (eventTimestamp > 0) {
            lastEventTimestamp_ = eventTimestamp;
            hasLastEventTimestamp_ = true;
        }
        lastMoveTimer_.restart();
    }

    bool isVelocityStale(quint64 eventTimestamp) const
    {
        if (!lastMoveTimer_.isValid() && !hasLastEventTimestamp_)
            return true;
        double idleMs = lastMoveTimer_.isValid()
            ? static_cast<double>(lastMoveTimer_.elapsed())
            : 0.0;
        if (hasLastEventTimestamp_ && eventTimestamp > 0 && eventTimestamp >= lastEventTimestamp_) {
            idleMs = std::max(idleMs, static_cast<double>(eventTimestamp - lastEventTimestamp_));
        }
        return idleMs > kVelocityStaleMs;
    }

    void syncRawOverscrollFromCurrentY()
    {
        const double y = currentContentY();
        const double minY = minContentY();
        const double maxY = maxContentY();
        const double dim = rubberBandDim();
        if (y < minY - kBoundEpsilon) {
            rawOverscroll_ = -inverseRubberBand(minY - y, dim);
        } else if (y > maxY + kBoundEpsilon) {
            rawOverscroll_ = inverseRubberBand(y - maxY, dim);
        } else {
            rawOverscroll_ = 0.0;
        }
    }

    void applyTrackpadDelta(double stepY)
    {
        const double y = currentContentY();
        const double minY = minContentY();
        const double maxY = maxContentY();
        const double dim = rubberBandDim();
        double nextY = y;

        if (rawOverscroll_ < 0.0 || y < minY - kBoundEpsilon) {
            if (rawOverscroll_ >= 0.0)
                rawOverscroll_ = -inverseRubberBand(minY - y, dim);
            rawOverscroll_ += stepY;
            if (rawOverscroll_ < 0.0) {
                nextY = minY - rubberBand(-rawOverscroll_, dim);
            } else {
                const double excess = rawOverscroll_;
                rawOverscroll_ = 0.0;
                if (minY + excess <= maxY) {
                    nextY = minY + excess;
                } else {
                    rawOverscroll_ = (minY + excess) - maxY;
                    nextY = maxY + rubberBand(rawOverscroll_, dim);
                }
            }
        } else if (rawOverscroll_ > 0.0 || y > maxY + kBoundEpsilon) {
            if (rawOverscroll_ <= 0.0)
                rawOverscroll_ = inverseRubberBand(y - maxY, dim);
            rawOverscroll_ += stepY;
            if (rawOverscroll_ > 0.0) {
                nextY = maxY + rubberBand(rawOverscroll_, dim);
            } else {
                const double leftover = rawOverscroll_;
                rawOverscroll_ = 0.0;
                if (maxY + leftover >= minY) {
                    nextY = maxY + leftover;
                } else {
                    rawOverscroll_ = (maxY + leftover) - minY;
                    nextY = minY - rubberBand(-rawOverscroll_, dim);
                }
            }
        } else {
            const double candidate = y + stepY;
            if (candidate < minY) {
                rawOverscroll_ = candidate - minY;
                nextY = minY - rubberBand(-rawOverscroll_, dim);
            } else if (candidate > maxY) {
                rawOverscroll_ = candidate - maxY;
                nextY = maxY + rubberBand(rawOverscroll_, dim);
            } else {
                rawOverscroll_ = 0.0;
                nextY = candidate;
            }
        }

        setContentY(nextY);
    }

    void startRebound(bool isTop, double initialOffset, double initialVelocity)
    {
        stopRebound();

        const double dim = rubberBandDim();
        const double maxPeak = std::min(150.0, dim * kMaxMomentumOvershootRatio);
        const double maxOutwardVel = maxPeak * std::exp(1.0) * kSpringOmega;

        double v0 = initialVelocity;
        if (isTop) {
            // Keep initialOffset <= 0; prevent inward velocity from crossing past 0
            // and cap outward velocity so bounce stays comfortably within viewport.
            initialOffset = std::min(0.0, initialOffset);
            v0 = std::clamp(v0, -maxOutwardVel, -kSpringOmega * initialOffset);
        } else {
            initialOffset = std::max(0.0, initialOffset);
            v0 = std::clamp(v0, -kSpringOmega * initialOffset, maxOutwardVel);
        }

        const double boundY = isTop ? minContentY() : maxContentY();
        if (std::abs(initialOffset) < kSettleEpsilonPx && std::abs(v0) < kSettleEpsilonVel) {
            rawOverscroll_ = 0.0;
            setContentY(boundY);
            return;
        }

        reboundIsTop_ = isTop;
        reboundX0_ = initialOffset;
        reboundV0_ = v0;
        rawOverscroll_ = 0.0;
        lastWrittenContentY_ = currentContentY();
        hasLastWrittenContentY_ = true;
        reboundAnim_.start();
    }

    void stepRebound(int elapsedMs)
    {
        if (stoppingRebound_ || !flickable_) {
            if (!stoppingRebound_)
                stopRebound();
            return;
        }
        if (hasLastWrittenContentY_
            && std::abs(currentContentY() - lastWrittenContentY_) > kBoundEpsilon) {
            stopRebound();
            inMomentumOvershoot_ = false;
            rawOverscroll_ = 0.0;
            return;
        }
        const double t = static_cast<double>(elapsedMs) / 1000.0;
        const double boundY = reboundIsTop_ ? minContentY() : maxContentY();
        const double decay = std::exp(-kSpringOmega * t);
        const double c1 = reboundV0_ + kSpringOmega * reboundX0_;
        const double offset = (reboundX0_ + c1 * t) * decay;
        const double velocity = (reboundV0_ - kSpringOmega * c1 * t) * decay;

        if (t >= kMaxReboundSeconds
            || (t > 0.0 && std::abs(offset) < kSettleEpsilonPx
                && std::abs(velocity) < kSettleEpsilonVel)) {
            setContentY(boundY);
            stopRebound();
            return;
        }

        setContentY(boundY + offset);
    }

    void handleMomentum(double stepY, quint64 eventTimestamp)
    {
        gestureActive_ = false;
        inMomentum_ = true;

        const double y = currentContentY();
        const double minY = minContentY();
        const double maxY = maxContentY();
        const bool aboveTop = (y < minY - kBoundEpsilon);
        const bool belowBottom = (y > maxY + kBoundEpsilon);

        if (inMomentumOvershoot_) {
            // If momentum is pushing back inward toward bounds, cancel the overshoot
            // suppression and scroll seamlessly back into the document.
            if ((aboveTop && stepY > 0.0) || (belowBottom && stepY < 0.0)) {
                inMomentumOvershoot_ = false;
                stopRebound();
                syncRawOverscrollFromCurrentY();
                recordVelocity(stepY, eventTimestamp);
                applyTrackpadDelta(stepY);
            }
            return;
        }

        if (stepY == 0.0)
            return;

        if (aboveTop) {
            if (stepY > 0.0) {
                stopRebound();
                syncRawOverscrollFromCurrentY();
                recordVelocity(stepY, eventTimestamp);
                applyTrackpadDelta(stepY);
            } else {
                recordVelocity(stepY, eventTimestamp);
                if (!isRebounding()) {
                    const double dim = rubberBandDim();
                    const double rawDist = inverseRubberBand(minY - y, dim);
                    const double visualVel = rubberBandSlope(rawDist, dim) * recentVelocityY_;
                    startRebound(true, y - minY, visualVel);
                }
                inMomentumOvershoot_ = true;
            }
            return;
        }

        if (belowBottom) {
            if (stepY < 0.0) {
                stopRebound();
                syncRawOverscrollFromCurrentY();
                recordVelocity(stepY, eventTimestamp);
                applyTrackpadDelta(stepY);
            } else {
                recordVelocity(stepY, eventTimestamp);
                if (!isRebounding()) {
                    const double dim = rubberBandDim();
                    const double rawDist = inverseRubberBand(y - maxY, dim);
                    const double visualVel = rubberBandSlope(rawDist, dim) * recentVelocityY_;
                    startRebound(false, y - maxY, visualVel);
                }
                inMomentumOvershoot_ = true;
            }
            return;
        }

        // In bounds during momentum scrolling.
        recordVelocity(stepY, eventTimestamp);
        const double candidate = y + stepY;
        if (candidate < minY) {
            const double dim = rubberBandDim();
            const double excess = minY - candidate;
            const double initialOffset = -rubberBand(excess, dim);
            const double impactVel = rubberBandSlope(excess, dim) * recentVelocityY_;
            setContentY(minY + initialOffset);
            rawOverscroll_ = 0.0;
            startRebound(true, initialOffset, impactVel);
            inMomentumOvershoot_ = true;
        } else if (candidate > maxY) {
            const double dim = rubberBandDim();
            const double excess = candidate - maxY;
            const double initialOffset = rubberBand(excess, dim);
            const double impactVel = rubberBandSlope(excess, dim) * recentVelocityY_;
            setContentY(maxY + initialOffset);
            rawOverscroll_ = 0.0;
            startRebound(false, initialOffset, impactVel);
            inMomentumOvershoot_ = true;
        } else {
            setContentY(candidate);
        }
    }

    void handleScrollEnd(quint64 eventTimestamp)
    {
        const bool wasGesture = gestureActive_;
        gestureActive_ = false;
        inMomentum_ = false;

        const double y = currentContentY();
        const double minY = minContentY();
        const double maxY = maxContentY();
        const bool aboveTop = (y < minY - kBoundEpsilon);
        const bool belowBottom = (y > maxY + kBoundEpsilon);

        if (aboveTop || belowBottom) {
            if (!isRebounding()) {
                const bool isTop = aboveTop;
                const double offset = isTop ? (y - minY) : (y - maxY);
                double launchVel = 0.0;
                if (wasGesture && !isVelocityStale(eventTimestamp)) {
                    const double dim = rubberBandDim();
                    const double rawDist = inverseRubberBand(std::abs(offset), dim);
                    launchVel = rubberBandSlope(rawDist, dim) * recentVelocityY_;
                    if ((isTop && launchVel > 0.0) || (!isTop && launchVel < 0.0))
                        launchVel = 0.0;
                }
                startRebound(isTop, offset, launchVel);
                if (wasGesture)
                    inMomentumOvershoot_ = true;
            } else {
                inMomentumOvershoot_ = false;
            }
        } else {
            inMomentumOvershoot_ = false;
            rawOverscroll_ = 0.0;
        }
    }

    QPointer<QQuickItem> flickable_;
    SpringReboundAnimation reboundAnim_;
    bool updatingContentY_ = false;
    bool stoppingRebound_ = false;
    bool hasLastWrittenContentY_ = false;
    double lastWrittenContentY_ = 0.0;
    bool gestureActive_ = false;
    // Saw this gesture's begin/update (see the ownership check in eventFilter).
    bool ownsGesture_ = false;
    quint64 lastOwnedEventMs_ = 0;
    bool inMomentum_ = false;
    bool inMomentumOvershoot_ = false;
    double rawOverscroll_ = 0.0;
    double recentVelocityY_ = 0.0;
    bool hasLastEventTimestamp_ = false;
    quint64 lastEventTimestamp_ = 0;
    QElapsedTimer lastMoveTimer_;
    bool reboundIsTop_ = true;
    double reboundX0_ = 0.0;
    double reboundV0_ = 0.0;
};

} // namespace

void installOverscrollFilter(const QVariant &item)
{
    auto *quickItem = qobject_cast<QQuickItem *>(item.value<QObject *>());
    if (!quickItem)
        return;

    for (auto *child : quickItem->children()) {
        if (dynamic_cast<ListOverscrollFilter *>(child))
            return;
    }
    new ListOverscrollFilter(quickItem);
}
