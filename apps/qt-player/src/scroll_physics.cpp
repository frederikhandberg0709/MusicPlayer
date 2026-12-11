#include "scroll_physics.h"

#include <QAbstractAnimation>
#include <QElapsedTimer>
#include <QMetaObject>
#include <QPointer>
#include <QQuickItem>
#include <QQuickWindow>
#include <QTimer>
#include <QWheelEvent>
#include <algorithm>
#include <cmath>
#include <deque>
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

    explicit ListOverscrollFilter(QQuickItem *flickable)
        : QObject(flickable)
        , flickable_(flickable)
        , reboundAnim_(this, [this](int elapsedMs) { stepRebound(elapsedMs); })
    {
        flickable_->installEventFilter(this);

        QObject::connect(flickable_, &QQuickItem::visibleChanged, this, [this]() {
            if (!flickable_ || flickable_->isVisible())
                return;
            stopRebound();
            inMomentum_ = false;
            inMomentumOvershoot_ = false;
            gestureActive_ = false;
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
        if (watched != flickable_ || !flickable_ || event->type() != QEvent::Wheel)
            return false;
        if (!flickable_->isVisible() || !flickable_->isEnabled())
            return false;

        auto *wheel = static_cast<QWheelEvent *>(event);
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
#if defined(Q_OS_IOS) || defined(Q_OS_ANDROID)
// Provides authentic iOS UIScrollView kinetic momentum (exponential deceleration
// d = 0.998/ms) and critically-damped rubber-band bounce on touch Flickables
// (ListView, GridView, Flickable) when Qt Quick's built-in touch flick fails to
// preserve release velocity on mobile.
class IosTouchMomentumFilter final : public QObject {
public:
    // Apple UIScrollViewDecelerationRateNormal: 0.998 per millisecond -> lambda = -ln(0.998)*1000
    static constexpr double kDecelLambda = 2.00200267;
    static constexpr double kMinLaunchVelocity = 75.0;      // px/s
    static constexpr double kMaxLaunchVelocity = 6500.0;    // px/s
    static constexpr double kStopVelocity = 18.0;           // px/s
    static constexpr double kStaleMoveMs = 80.0;            // user paused before lifting finger
    static constexpr double kVelocityWindowMs = 85.0;       // trailing window for velocity fit
    static constexpr double kMinSampleSpanMs = 10.0;        // avoid division by near-zero dt
    static constexpr double kStackWindowMs = 380.0;         // consecutive flick momentum boost
    static constexpr double kRubberBandCoefficient = 0.55;
    static constexpr double kSpringOmega = 12.0;            // rad/s
    static constexpr double kBoundEpsilon = 0.5;
    static constexpr double kSettleEpsilonPx = 0.30;
    static constexpr double kSettleEpsilonVel = 8.0;
    static constexpr double kMaxReboundSeconds = 1.4;

    explicit IosTouchMomentumFilter(QQuickItem *flickable)
        : QObject(flickable)
        , flickable_(flickable)
        , anim_(this, [this](int elapsedMs) { stepAnimation(elapsedMs); })
    {
        clock_.start();

        // Keep drag start instantaneous on touch.
        flickable_->setProperty("pressDelay", 0);
        flickable_->installEventFilter(this);

        QObject::connect(flickable_, &QQuickItem::visibleChanged, this, [this]() {
            if (!flickable_ || flickable_->isVisible())
                return;
            stopAnimation(false);
            dragActive_ = false;
            samples_.clear();
        });

        if (auto *contentItem = flickable_->property("contentItem").value<QQuickItem *>()) {
            QObject::connect(contentItem, &QQuickItem::yChanged, this, [this]() {
                onContentMoved();
            });
            QObject::connect(contentItem, &QQuickItem::xChanged, this, [this]() {
                onContentMoved();
            });
        }
    }

    ~IosTouchMomentumFilter() override
    {
        detachWindowFilter();
    }

protected:
    bool eventFilter(QObject *watched, QEvent *event) override
    {
        if (!flickable_)
            return false;

        const QEvent::Type type = event->type();

        // Window-level filter (attached only while actively dragging or gliding):
        // 1. While gliding, tapping anywhere immediately stops momentum under the finger.
        // 2. While dragging, catches TouchEnd / MouseButtonRelease even when QQuickFlickable
        //    handled the gesture via childMouseEventFilter() on a delegate MouseArea.
        if (watched == windowFilterTarget_) {
            if (type == QEvent::TouchBegin || type == QEvent::MouseButtonPress) {
                stopAnimation(true);
            } else if ((type == QEvent::TouchEnd || type == QEvent::MouseButtonRelease)
                       && (dragActive_ || isDragging())) {
                finishDragAndScheduleMomentum();
            } else if (type == QEvent::TouchCancel && dragActive_) {
                dragActive_ = false;
                samples_.clear();
                stopAnimation(false);
            }
            return false;
        }

        if (watched != flickable_)
            return false;

        switch (type) {
        case QEvent::TouchBegin:
        case QEvent::MouseButtonPress:
            stopAnimation(true);
            dragActive_ = false;
            samples_.clear();
            break;

        case QEvent::TouchUpdate:
        case QEvent::MouseMove:
            if (isDragging()) {
                recordDragSample();
            }
            break;

        case QEvent::TouchEnd:
        case QEvent::MouseButtonRelease:
            if (dragActive_ || isDragging()) {
                finishDragAndScheduleMomentum();
            }
            break;

        case QEvent::TouchCancel:
            dragActive_ = false;
            samples_.clear();
            stopAnimation(false);
            break;

        default:
            break;
        }

        return false;
    }

private:
    void finishDragAndScheduleMomentum()
    {
        recordDragSample();
        double vx = 0.0;
        double vy = 0.0;
        computeReleaseVelocity(vx, vy);
        dragActive_ = false;
        samples_.clear();
        if (phase_ == Phase::Idle)
            detachWindowFilter();

        if (std::abs(vx) >= kMinLaunchVelocity || std::abs(vy) >= kMinLaunchVelocity) {
            const quint64 token = ++launchToken_;
            QPointer<IosTouchMomentumFilter> guard(this);
            QTimer::singleShot(0, this, [guard, token, vx, vy]() {
                if (guard && guard->launchToken_ == token)
                    guard->launchMomentum(vx, vy);
            });
        }
    }
    struct Sample {
        qint64 timeNs;
        double x;
        double y;
    };

    enum class Phase {
        Idle,
        Gliding,
        Rebounding,
    };

    bool isDragging() const
    {
        return flickable_ && flickable_->property("dragging").toBool();
    }

    double currentContentX() const
    {
        return flickable_ ? flickable_->property("contentX").toDouble() : 0.0;
    }

    double currentContentY() const
    {
        return flickable_ ? flickable_->property("contentY").toDouble() : 0.0;
    }

    double minContentX() const
    {
        if (!flickable_) return 0.0;
        return flickable_->property("originX").toDouble()
            - flickable_->property("leftMargin").toDouble();
    }

    double maxContentX() const
    {
        if (!flickable_) return 0.0;
        const double originX = flickable_->property("originX").toDouble();
        const double leftMargin = flickable_->property("leftMargin").toDouble();
        const double rightMargin = flickable_->property("rightMargin").toDouble();
        const double contentW = flickable_->property("contentWidth").toDouble();
        const double viewW = flickable_->width();
        return std::max(originX - leftMargin, originX + contentW + rightMargin - viewW);
    }

    double minContentY() const
    {
        if (!flickable_) return 0.0;
        return flickable_->property("originY").toDouble()
            - flickable_->property("topMargin").toDouble();
    }

    double maxContentY() const
    {
        if (!flickable_) return 0.0;
        const double originY = flickable_->property("originY").toDouble();
        const double topMargin = flickable_->property("topMargin").toDouble();
        const double bottomMargin = flickable_->property("bottomMargin").toDouble();
        const double contentH = flickable_->property("contentHeight").toDouble();
        const double viewH = flickable_->height();
        return std::max(originY - topMargin, originY + contentH + bottomMargin - viewH);
    }

    void attachWindowFilter()
    {
        if (!flickable_)
            return;
        QQuickWindow *win = flickable_->window();
        if (win && windowFilterTarget_ != win) {
            detachWindowFilter();
            windowFilterTarget_ = win;
            win->installEventFilter(this);
        }
    }

    void detachWindowFilter()
    {
        if (windowFilterTarget_) {
            windowFilterTarget_->removeEventFilter(this);
            windowFilterTarget_ = nullptr;
        }
    }

    void stopAnimation(bool recordForStacking)
    {
        ++launchToken_;
        if (anim_.state() == QAbstractAnimation::Running) {
            if (recordForStacking && phase_ == Phase::Gliding) {
                prevStoppedVel_ = currentGlideVel_;
                prevStoppedAxisVertical_ = verticalAxis_;
                prevStoppedTimeNs_ = clock_.nsecsElapsed();
            }
            stopping_ = true;
            anim_.stop();
            stopping_ = false;
        }
        phase_ = Phase::Idle;
        currentGlideVel_ = 0.0;
        detachWindowFilter();
    }

    void onContentMoved()
    {
        if (updatingContent_ || !flickable_)
            return;

        if (isDragging()) {
            if (phase_ != Phase::Idle)
                stopAnimation(true);
            recordDragSample();
        } else if (phase_ != Phase::Idle) {
            // Content moved externally (e.g. programmatic scroll or model reset).
            const double cur = verticalAxis_ ? currentContentY() : currentContentX();
            if (std::abs(cur - lastWrittenPos_) > 1.5) {
                stopAnimation(false);
            }
        }
    }

    void recordDragSample()
    {
        const qint64 now = clock_.nsecsElapsed();
        const double x = currentContentX();
        const double y = currentContentY();

        if (!dragActive_) {
            dragActive_ = true;
            samples_.clear();
            attachWindowFilter();
        }

        if (!samples_.empty()
            && std::abs(samples_.back().x - x) < 0.01
            && std::abs(samples_.back().y - y) < 0.01) {
            return;
        }

        samples_.push_back(Sample{now, x, y});
        while (samples_.size() > 16)
            samples_.pop_front();
    }

    void computeReleaseVelocity(double &outVx, double &outVy) const
    {
        outVx = 0.0;
        outVy = 0.0;
        if (samples_.size() < 2)
            return;

        const qint64 now = clock_.nsecsElapsed();
        const Sample &latest = samples_.back();
        const double idleMs = static_cast<double>(now - latest.timeNs) / 1e6;
        if (idleMs > kStaleMoveMs)
            return;

        // Find the oldest sample inside the trailing velocity window that gives a clean dt.
        const Sample *anchor = &samples_.front();
        for (auto it = samples_.rbegin(); it != samples_.rend(); ++it) {
            const double ageMs = static_cast<double>(latest.timeNs - it->timeNs) / 1e6;
            if (ageMs >= kMinSampleSpanMs) {
                anchor = &(*it);
                if (ageMs >= kVelocityWindowMs)
                    break;
            }
        }

        const double dtSec = static_cast<double>(latest.timeNs - anchor->timeNs) / 1e9;
        if (dtSec < 0.004)
            return;

        outVx = (latest.x - anchor->x) / dtSec;
        outVy = (latest.y - anchor->y) / dtSec;
    }

    void launchMomentum(double vx, double vy)
    {
        if (!flickable_ || !flickable_->isVisible() || !flickable_->isEnabled() || isDragging())
            return;

        const double minY = minContentY();
        const double maxY = maxContentY();
        const double minX = minContentX();
        const double maxX = maxContentX();
        const bool canScrollY = (maxY > minY + kBoundEpsilon);
        const bool canScrollX = (maxX > minX + kBoundEpsilon);

        bool useVertical = false;
        double vel = 0.0;
        if (canScrollY && (!canScrollX || std::abs(vy) >= std::abs(vx))) {
            useVertical = true;
            vel = vy;
        } else if (canScrollX) {
            useVertical = false;
            vel = vx;
        } else {
            return;
        }

        if (std::abs(vel) < kMinLaunchVelocity)
            return;

        const double curPos = useVertical ? currentContentY() : currentContentX();
        const double minB = useVertical ? minY : minX;
        const double maxB = useVertical ? maxY : maxX;

        // If already dragged past bounds, let Qt's native rebound transition settle it.
        if (curPos < minB - kBoundEpsilon || curPos > maxB + kBoundEpsilon)
            return;

        // Consecutive flick boost in the same direction (like iOS UIScrollView).
        if (prevStoppedAxisVertical_ == useVertical && prevStoppedTimeNs_ > 0) {
            const double sinceStopMs = static_cast<double>(clock_.nsecsElapsed() - prevStoppedTimeNs_) / 1e6;
            if (sinceStopMs <= kStackWindowMs && (vel * prevStoppedVel_ > 0.0)) {
                vel += 0.5 * prevStoppedVel_;
            }
        }
        prevStoppedVel_ = 0.0;
        prevStoppedTimeNs_ = 0;

        vel = std::clamp(vel, -kMaxLaunchVelocity, kMaxLaunchVelocity);

        // Cancel Qt's linear flick so only our exponential curve drives contentY/X.
        QMetaObject::invokeMethod(flickable_, "cancelFlick", Qt::DirectConnection);

        verticalAxis_ = useVertical;
        glideStartPos_ = curPos;
        glideV0_ = vel;
        currentGlideVel_ = vel;
        lastWrittenPos_ = curPos;
        phase_ = Phase::Gliding;

        attachWindowFilter();
        anim_.start();
    }

    void writePosition(double pos)
    {
        if (!flickable_)
            return;
        updatingContent_ = true;
        flickable_->setProperty(verticalAxis_ ? "contentY" : "contentX", pos);
        lastWrittenPos_ = verticalAxis_ ? currentContentY() : currentContentX();
        updatingContent_ = false;
    }

    void beginBoundaryRebound(bool isMinBound, double impactVel)
    {
        const double dim = std::clamp(
            verticalAxis_ ? flickable_->height() : flickable_->width(), 80.0, 640.0);
        const double maxPeak = std::min(140.0, dim * 0.28);
        const double maxOutwardVel = maxPeak * std::exp(1.0) * kSpringOmega;

        double v0 = kRubberBandCoefficient * impactVel;
        if (isMinBound) {
            v0 = std::clamp(v0, -maxOutwardVel, 0.0);
        } else {
            v0 = std::clamp(v0, 0.0, maxOutwardVel);
        }

        const double bound = isMinBound
            ? (verticalAxis_ ? minContentY() : minContentX())
            : (verticalAxis_ ? maxContentY() : maxContentX());

        if (std::abs(v0) < kSettleEpsilonVel) {
            writePosition(bound);
            stopAnimation(false);
            return;
        }

        reboundIsMin_ = isMinBound;
        reboundV0_ = v0;
        reboundStartMs_ = -1;
        phase_ = Phase::Rebounding;
        writePosition(bound);
    }

    void stepAnimation(int elapsedMs)
    {
        if (stopping_ || !flickable_ || isDragging()) {
            if (!stopping_)
                stopAnimation(false);
            return;
        }

        if (phase_ == Phase::Gliding) {
            const double t = static_cast<double>(elapsedMs) / 1000.0;
            const double decay = std::exp(-kDecelLambda * t);
            const double vel = glideV0_ * decay;
            const double pos = glideStartPos_ + (glideV0_ / kDecelLambda) * (1.0 - decay);
            currentGlideVel_ = vel;

            const double minB = verticalAxis_ ? minContentY() : minContentX();
            const double maxB = verticalAxis_ ? maxContentY() : maxContentX();

            if (pos < minB) {
                beginBoundaryRebound(true, vel);
                return;
            }
            if (pos > maxB) {
                beginBoundaryRebound(false, vel);
                return;
            }

            writePosition(pos);
            if (std::abs(vel) < kStopVelocity) {
                stopAnimation(false);
            }
            return;
        }

        if (phase_ == Phase::Rebounding) {
            if (reboundStartMs_ < 0)
                reboundStartMs_ = elapsedMs;
            const double t = static_cast<double>(elapsedMs - reboundStartMs_) / 1000.0;
            const double bound = reboundIsMin_
                ? (verticalAxis_ ? minContentY() : minContentX())
                : (verticalAxis_ ? maxContentY() : maxContentX());

            const double decay = std::exp(-kSpringOmega * t);
            const double offset = (reboundV0_ * t) * decay;
            const double vel = reboundV0_ * (1.0 - kSpringOmega * t) * decay;

            if (t >= kMaxReboundSeconds
                || (t > 0.05 && std::abs(offset) < kSettleEpsilonPx && std::abs(vel) < kSettleEpsilonVel)) {
                writePosition(bound);
                stopAnimation(false);
                return;
            }
            writePosition(bound + offset);
        }
    }

    QPointer<QQuickItem> flickable_;
    QPointer<QObject> windowFilterTarget_;
    SpringReboundAnimation anim_;
    QElapsedTimer clock_;
    std::deque<Sample> samples_;

    bool dragActive_ = false;
    bool updatingContent_ = false;
    bool stopping_ = false;
    bool verticalAxis_ = true;
    Phase phase_ = Phase::Idle;
    quint64 launchToken_ = 0;

    double glideStartPos_ = 0.0;
    double glideV0_ = 0.0;
    double currentGlideVel_ = 0.0;
    double lastWrittenPos_ = 0.0;

    bool prevStoppedAxisVertical_ = true;
    double prevStoppedVel_ = 0.0;
    qint64 prevStoppedTimeNs_ = 0;

    bool reboundIsMin_ = true;
    double reboundV0_ = 0.0;
    int reboundStartMs_ = -1;
};
#endif

} // namespace

void installOverscrollFilter(const QVariant &item)
{
    auto *quickItem = qobject_cast<QQuickItem *>(item.value<QObject *>());
    if (!quickItem)
        return;

#if defined(Q_OS_IOS) || defined(Q_OS_ANDROID)
    for (auto *child : quickItem->children()) {
        if (dynamic_cast<IosTouchMomentumFilter *>(child))
            return;
    }
    new IosTouchMomentumFilter(quickItem);
    return;
#endif

    for (auto *child : quickItem->children()) {
        if (dynamic_cast<ListOverscrollFilter *>(child))
            return;
    }
    new ListOverscrollFilter(quickItem);
}
