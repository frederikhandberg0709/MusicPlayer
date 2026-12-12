import UIKit

/// Presents the full-screen player as a custom sheet that looks like the system page sheet
/// (rounded top corners, grabber, the screen behind pushed back and dimmed) but can be
/// driven by the finger in both directions: swiping up on the mini player pulls the sheet
/// out of it, swiping down on the sheet pushes it back in. Releasing settles with a spring
/// that carries the finger's velocity.
///
/// Set as the presented controller's `transitioningDelegate` (with `.custom` presentation);
/// it must be kept alive by its owner since that property is weak.
final class PlayerSheetTransition: NSObject,
    UIViewControllerTransitioningDelegate,
    UIViewControllerAnimatedTransitioning,
    UIViewControllerInteractiveTransitioning
{
    /// The mini player. The sheet grows out of it and shrinks back into it.
    weak var sourceView: UIView?

    private var isPresenting = true
    private var isInteractive = false
    private var context: UIViewControllerContextTransitioning?
    private weak var sheet: PlayerSheetPresentationController?
    /// 0 = collapsed into the mini player, 1 = fully open.
    private var progress: CGFloat = 0
    /// Gesture input that arrived before UIKit started the transition.
    private var pendingTranslation: CGFloat?
    private var pendingEndVelocity: CGFloat?

    // MARK: - Driving from a pan gesture

    /// Call right before `present`/`dismiss` when a pan gesture will drive the transition.
    func beginInteractive() {
        isInteractive = true
        pendingTranslation = nil
        pendingEndVelocity = nil
    }

    /// `translationY` is the pan's total vertical translation since it began.
    func updateInteractive(translationY: CGFloat) {
        guard isInteractive else { return }
        guard context != nil else {
            pendingTranslation = translationY
            return
        }
        setProgress(progress(forTranslationY: translationY))
    }

    /// Settles open or closed depending on position and the release velocity (points/s).
    func endInteractive(velocityY: CGFloat) {
        guard isInteractive else { return }
        guard context != nil else {
            pendingEndVelocity = velocityY
            return
        }
        settle(velocityY: velocityY)
    }

    private var travelDistance: CGFloat {
        guard let sheet else { return 1 }
        return max(sheet.collapsedY - sheet.expandedY, 1)
    }

    /// Maps finger travel 1:1 onto the sheet's top edge.
    private func progress(forTranslationY ty: CGFloat) -> CGFloat {
        let raw = isPresenting ? -ty / travelDistance : 1 - ty / travelDistance
        return min(max(raw, 0), 1)
    }

    private func setProgress(_ value: CGFloat) {
        progress = value
        sheet?.apply(progress: value)
        context?.updateInteractiveTransition(isPresenting ? value : 1 - value)
    }

    private func settle(velocityY: CGFloat) {
        guard let context else { return }
        // Project where a flick would carry the sheet, so a quick swipe completes even
        // from a short drag and a quick swipe back cancels.
        let projected = progress - (velocityY / travelDistance) * 0.2
        let opens = projected > 0.5
        if opens == isPresenting {
            context.finishInteractiveTransition()
        } else {
            context.cancelInteractiveTransition()
        }
        animate(to: opens ? 1 : 0, velocityY: velocityY)
    }

    // MARK: - UIViewControllerTransitioningDelegate

    func presentationController(
        forPresented presented: UIViewController,
        presenting: UIViewController?,
        source: UIViewController
    ) -> UIPresentationController? {
        let controller = PlayerSheetPresentationController(presentedViewController: presented, presenting: presenting)
        controller.sourceView = sourceView
        return controller
    }

    func animationController(
        forPresented presented: UIViewController,
        presenting: UIViewController,
        source: UIViewController
    ) -> UIViewControllerAnimatedTransitioning? {
        isPresenting = true
        return self
    }

    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        isPresenting = false
        return self
    }

    func interactionControllerForPresentation(
        using animator: UIViewControllerAnimatedTransitioning
    ) -> UIViewControllerInteractiveTransitioning? {
        isInteractive ? self : nil
    }

    func interactionControllerForDismissal(
        using animator: UIViewControllerAnimatedTransitioning
    ) -> UIViewControllerInteractiveTransitioning? {
        isInteractive ? self : nil
    }

    // MARK: - UIViewControllerAnimatedTransitioning

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        0.5
    }

    /// Tap to open, or a programmatic dismiss.
    func animateTransition(using transitionContext: UIViewControllerContextTransitioning) {
        guard prepare(transitionContext) else { return }
        animate(to: isPresenting ? 1 : 0, velocityY: 0)
    }

    // MARK: - UIViewControllerInteractiveTransitioning

    func startInteractiveTransition(_ transitionContext: UIViewControllerContextTransitioning) {
        guard prepare(transitionContext) else { return }
        if let translation = pendingTranslation {
            setProgress(progress(forTranslationY: translation))
        }
        if let velocity = pendingEndVelocity {
            settle(velocityY: velocity)
        }
    }

    // MARK: - Animation

    private func prepare(_ transitionContext: UIViewControllerContextTransitioning) -> Bool {
        let key: UITransitionContextViewControllerKey = isPresenting ? .to : .from
        guard
            let controller = transitionContext.viewController(forKey: key),
            let sheet = controller.presentationController as? PlayerSheetPresentationController
        else {
            transitionContext.completeTransition(false)
            isInteractive = false
            return false
        }
        context = transitionContext
        self.sheet = sheet
        if isPresenting {
            transitionContext.containerView.addSubview(controller.view)
        }
        sheet.updateGeometry()
        progress = isPresenting ? 0 : 1
        sheet.apply(progress: progress)
        return true
    }

    private func animate(to target: CGFloat, velocityY: CGFloat) {
        guard let context, let sheet else { return }
        // UIKit's spring velocity is relative to the distance left to travel.
        let remainingY = (progress - target) * travelDistance
        let relativeVelocity = remainingY == 0 ? 0 : min(max(velocityY / remainingY, 0), 30)
        let presenting = isPresenting

        UIView.animate(
            withDuration: 0.55,
            delay: 0,
            usingSpringWithDamping: 0.88,
            initialSpringVelocity: relativeVelocity,
            options: [.beginFromCurrentState]
        ) {
            sheet.apply(progress: target)
        } completion: { _ in
            self.progress = target
            let completed = !context.transitionWasCancelled
            if presenting && !completed {
                sheet.presentedViewController.view.removeFromSuperview()
            }
            self.context = nil
            self.isInteractive = false
            self.pendingTranslation = nil
            self.pendingEndVelocity = nil
            context.completeTransition(completed)
        }
    }
}

/// Lays out the player sheet and the pushed-back screen behind it for any point of the
/// transition (`apply(progress:)`), so the same code serves animations and finger tracking.
final class PlayerSheetPresentationController: UIPresentationController {
    /// Matches the system page sheet on current iPhones.
    static let cornerRadius: CGFloat = 34
    /// Gap between the top of the pushed-back screen and the top of the sheet.
    private static let backgroundPeek: CGFloat = 10

    weak var sourceView: UIView?
    private let dimmingView = UIView()

    /// Sheet top when fully open.
    private(set) var expandedY: CGFloat = 0
    /// Sheet top when collapsed into the mini player.
    private(set) var collapsedY: CGFloat = 0

    override var shouldRemovePresentersView: Bool { false }

    override var frameOfPresentedViewInContainerView: CGRect {
        guard let containerView else { return .zero }
        let bounds = containerView.bounds
        return CGRect(x: 0, y: expandedY, width: bounds.width, height: bounds.height - expandedY)
    }

    override func presentationTransitionWillBegin() {
        super.presentationTransitionWillBegin()
        guard let containerView else { return }

        dimmingView.backgroundColor = UIColor.black.withAlphaComponent(0.4)
        dimmingView.alpha = 0
        dimmingView.frame = containerView.bounds
        dimmingView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        containerView.insertSubview(dimmingView, at: 0)

        let sheetView = presentedViewController.view!
        sheetView.layer.cornerRadius = Self.cornerRadius
        sheetView.layer.cornerCurve = .continuous
        sheetView.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        sheetView.clipsToBounds = true

        // Rounded while pushed back. Near the start of the transition the display's own
        // corners are larger, so the rounding never shows as a sudden change.
        let presenter = presentingViewController.view!
        presenter.layer.cornerRadius = Self.cornerRadius
        presenter.layer.cornerCurve = .continuous
        presenter.clipsToBounds = true
    }

    override func presentationTransitionDidEnd(_ completed: Bool) {
        super.presentationTransitionDidEnd(completed)
        if !completed { restorePresenter() }
    }

    override func dismissalTransitionDidEnd(_ completed: Bool) {
        super.dismissalTransitionDidEnd(completed)
        if completed { restorePresenter() }
    }

    override func containerViewWillLayoutSubviews() {
        super.containerViewWillLayoutSubviews()
        guard !presentedViewController.isBeingPresented, !presentedViewController.isBeingDismissed else { return }
        updateGeometry()
        apply(progress: 1)
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        // The window resizes the presenting view on rotation, which needs an identity transform.
        presentingViewController.view.transform = .identity
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: { _ in
            self.updateGeometry()
            self.apply(progress: 1)
        })
    }

    func updateGeometry() {
        guard let containerView else { return }
        let safeTop = containerView.window?.safeAreaInsets.top ?? containerView.safeAreaInsets.top
        expandedY = max(safeTop, 20) + Self.backgroundPeek

        if let source = sourceView, source.window != nil, !source.isHidden {
            // In the presenting view's own coordinates, so its transform doesn't matter.
            collapsedY = source.convert(source.bounds, to: presentingViewController.view).minY
        } else {
            collapsedY = containerView.bounds.height
        }
    }

    func apply(progress: CGFloat) {
        guard let containerView else { return }
        let bounds = containerView.bounds

        let sheetView = presentedViewController.view!
        let sheetTop = collapsedY + (expandedY - collapsedY) * progress
        sheetView.frame = CGRect(x: 0, y: sheetTop, width: bounds.width, height: bounds.height - expandedY)

        // Cross-fade with the mini player while the sheet is still on top of it.
        let reveal = min(max(progress / 0.15, 0), 1)
        sheetView.alpha = reveal
        sourceView?.alpha = 1 - reveal
        dimmingView.alpha = progress

        // Push the screen behind back, like the system page sheet does.
        let fullScale = (bounds.width - 32) / max(bounds.width, 1)
        let scale = 1 - (1 - fullScale) * progress
        let cardTop = (expandedY - Self.backgroundPeek) * progress
        let translateY = cardTop - bounds.height * (1 - scale) / 2
        presentingViewController.view.transform = CGAffineTransform(translationX: 0, y: translateY)
            .scaledBy(x: scale, y: scale)
    }

    private func restorePresenter() {
        dimmingView.removeFromSuperview()
        let presenter = presentingViewController.view!
        presenter.transform = .identity
        presenter.layer.cornerRadius = 0
        presenter.clipsToBounds = false
        sourceView?.alpha = 1
    }
}
