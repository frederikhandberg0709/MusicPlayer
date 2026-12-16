import UIKit

/// Root `UITabBarController` managing the 4 top-level tabs, ambient blurred backdrop,
/// docked glass `MiniPlayerBar`, and dismissible error banner.
final class RootTabBarController: UITabBarController {
    private let backdropView = AmbientBackdropView()
    private let miniPlayerBar = MiniPlayerBarView()
    private let errorBanner = ErrorBannerView()
    /// Held strongly: `transitioningDelegate` is weak.
    private let playerTransition = PlayerSheetTransition()
    private var observerToken: UUID?
    /// Tallest navigation bar height seen, i.e. the bar with its large title expanded.
    /// Used to scroll far enough past the top for the large title to expand again.
    private var expandedNavBarHeight: CGFloat = 0
    private var settleLink: CADisplayLink?

    override func viewDidLoad() {
        super.viewDidLoad()

        backdropView.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(backdropView, at: 0)
        NSLayoutConstraint.activate([
            backdropView.topAnchor.constraint(equalTo: view.topAnchor),
            backdropView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            backdropView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backdropView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        let libraryNav = makeNav(LibraryViewController(), title: "Library", icon: "music.note.house")
        let playlistsNav = makeNav(PlaylistsViewController(), title: "Playlists", icon: "music.note.list")
        let searchNav = makeNav(SearchViewController(), title: "Search", icon: "magnifyingglass")
        let settingsNav = makeNav(SettingsViewController(), title: "Settings", icon: "slider.horizontal.3")
        viewControllers = [libraryNav, playlistsNav, searchNav, settingsNav]
        delegate = self

        configureTabBarAppearance()
        installMiniPlayerBar()
        installErrorBanner()

        apply(state: PlayerStore.shared.state)
        observerToken = PlayerStore.shared.addObserver { [weak self] changes in
            if changes.intersects([.state, .track, .theme, .queue]) {
                self?.apply(state: PlayerStore.shared.state)
            }
        }
    }

    deinit {
        if let token = observerToken {
            PlayerStore.shared.removeObserver(token)
        }
    }

    private func makeNav(_ root: UIViewController, title: String, icon: String) -> UINavigationController {
        let nav = UINavigationController(rootViewController: root)
        nav.navigationBar.prefersLargeTitles = true
        nav.tabBarItem = UITabBarItem(title: title, image: UIImage(systemName: icon), tag: 0)
        return nav
    }

    private func configureTabBarAppearance() {
        let appearance = UITabBarAppearance()
        appearance.configureWithDefaultBackground()
        tabBar.standardAppearance = appearance
        tabBar.scrollEdgeAppearance = appearance
    }

    private func installMiniPlayerBar() {
        miniPlayerBar.translatesAutoresizingMaskIntoConstraints = false
        miniPlayerBar.isHidden = true
        miniPlayerBar.onExpand = { [weak self] in
            self?.presentPlayer(interactive: false)
        }
        miniPlayerBar.onExpandPan = { [weak self] pan in
            self?.handleExpandPan(pan)
        }
        miniPlayerBar.onTogglePlay = {
            PlayerStore.shared.togglePlayback()
        }
        miniPlayerBar.onNext = {
            PlayerStore.shared.nextTrack()
        }
        miniPlayerBar.onPrevious = {
            PlayerStore.shared.skipToPreviousTrack()
        }
        view.addSubview(miniPlayerBar)

        NSLayoutConstraint.activate([
            miniPlayerBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            miniPlayerBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            miniPlayerBar.bottomAnchor.constraint(equalTo: tabBar.topAnchor, constant: -8),
            miniPlayerBar.heightAnchor.constraint(equalToConstant: 60),
        ])
    }

    private func presentPlayer(interactive: Bool) {
        guard presentedViewController == nil else { return }
        let player = NowPlayingViewController()
        player.modalPresentationStyle = .custom
        player.transitioningDelegate = playerTransition
        player.sheetTransition = playerTransition
        playerTransition.sourceView = miniPlayerBar
        if interactive {
            playerTransition.beginInteractive()
        }
        present(player, animated: true)
    }

    /// Swipe up on the mini player: the sheet follows the finger out of the bar.
    private func handleExpandPan(_ pan: UIPanGestureRecognizer) {
        // Measured in the window: this view gets scaled back while the sheet opens.
        let space: UIView = view.window ?? view
        switch pan.state {
        case .began:
            presentPlayer(interactive: true)
            playerTransition.updateInteractive(translationY: pan.translation(in: space).y)
        case .changed:
            playerTransition.updateInteractive(translationY: pan.translation(in: space).y)
        case .ended:
            playerTransition.endInteractive(velocityY: pan.velocity(in: space).y)
        case .cancelled, .failed:
            // Zero velocity settles toward the nearer end.
            playerTransition.endInteractive(velocityY: 0)
        default:
            break
        }
    }

    private func installErrorBanner() {
        errorBanner.translatesAutoresizingMaskIntoConstraints = false
        errorBanner.isHidden = true
        errorBanner.onDismiss = {
            PlayerStore.shared.clearError()
        }
        view.addSubview(errorBanner)

        NSLayoutConstraint.activate([
            errorBanner.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            errorBanner.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            errorBanner.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
        ])
    }

    private func apply(state: AppState) {
        let palette = ThemePalette(state: state)
        backdropView.apply(state: state)
        tabBar.tintColor = palette.accent

        miniPlayerBar.isHidden = !state.hasTrack
        if state.hasTrack {
            miniPlayerBar.apply(state: state, queue: PlayerStore.shared.queue, palette: palette)
        }

        if state.errorMessage.isEmpty {
            errorBanner.isHidden = true
        } else {
            errorBanner.isHidden = false
            errorBanner.setMessage(state.errorMessage)
        }
    }
}

extension RootTabBarController: UITabBarControllerDelegate {
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        recordNavBarHeight(selectedViewController)
    }

    func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
        recordNavBarHeight(viewController)
    }

    /// Re-tapping the selected tab while its stack is at the root scrolls the list back to
    /// the top and expands the large title. Deeper in the stack, UIKit's default pop-to-root
    /// still applies, so a second tap then scrolls to top.
    func tabBarController(_ tabBarController: UITabBarController, shouldSelect viewController: UIViewController) -> Bool {
        recordNavBarHeight(viewController)
        guard viewController === selectedViewController,
              let nav = viewController as? UINavigationController,
              nav.viewControllers.count == 1,
              let root = nav.viewControllers.first,
              let scrollView = root.contentScrollView(for: .top) ?? (root as? UITableViewController)?.tableView
        else { return true }

        // `adjustedContentInset.top` only covers the bar's current (possibly collapsed) height.
        // Scrolling past it by the missing large-title height makes the bar grow back to its
        // expanded state, which in turn grows the inset to match, so the list rests at the top.
        let barHeight = nav.navigationBar.frame.height
        let largeTitleExtra: CGFloat
        if nav.navigationBar.prefersLargeTitles, root.navigationItem.largeTitleDisplayMode != .never {
            largeTitleExtra = expandedNavBarHeight > barHeight + 1 ? expandedNavBarHeight - barHeight : 0
        } else {
            largeTitleExtra = 0
        }

        let top = CGPoint(
            x: -scrollView.adjustedContentInset.left,
            y: -scrollView.adjustedContentInset.top - largeTitleExtra
        )
        if scrollView.contentOffset.y > top.y + 0.5 {
            scrollView.setContentOffset(top, animated: true)
            if largeTitleExtra > 0 {
                settleAfterScroll(scrollView)
            }
        }
        return true
    }

    /// The overshoot above expands the large title, but the bar's growing inset leaves the list
    /// resting below its real top. Once the scroll animation stops, ease it back to the top.
    private func settleAfterScroll(_ scrollView: UIScrollView) {
        settleLink?.invalidate()
        let start = CACurrentMediaTime()
        var lastOffset = scrollView.contentOffset.y
        var stillFrames = 0
        settleLink = DisplayLinkTarget.make { [weak self, weak scrollView] link in
            guard let scrollView, !scrollView.isTracking, CACurrentMediaTime() - start < 1.5 else {
                link.invalidate()
                self?.settleLink = nil
                return
            }
            let offset = scrollView.contentOffset.y
            stillFrames = abs(offset - lastOffset) < 0.01 ? stillFrames + 1 : 0
            lastOffset = offset
            guard stillFrames >= 2, CACurrentMediaTime() - start > 0.1 else { return }

            link.invalidate()
            self?.settleLink = nil
            let restingTop = -scrollView.adjustedContentInset.top
            if offset < restingTop - 0.5 {
                scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: restingTop), animated: true)
            }
        }
    }

    private func recordNavBarHeight(_ viewController: UIViewController?) {
        guard let nav = viewController as? UINavigationController else { return }
        expandedNavBarHeight = max(expandedNavBarHeight, nav.navigationBar.frame.height)
    }
}

/// Docked mini player. Swipe the track info left/right to move through the queue (the
/// neighbouring track slides in with your finger), swipe up or tap to open the full player.
private final class MiniPlayerBarView: UIView, UIGestureRecognizerDelegate {
    var onExpand: (() -> Void)?
    var onTogglePlay: (() -> Void)?
    var onNext: (() -> Void)?
    var onPrevious: (() -> Void)?
    /// Receives upward pans so the owner can drive the player sheet with them.
    var onExpandPan: ((UIPanGestureRecognizer) -> Void)?

    private enum PanMode { case none, horizontal, vertical }

    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    private let playButton = UIButton(type: .system)
    /// Clips the carousel so neighbouring tracks stay hidden until swiped into view.
    private let trackInfoView = UIView()
    private let previousCell = MiniPlayerTrackCell()
    private let currentCell = MiniPlayerTrackCell()
    private let nextCell = MiniPlayerTrackCell()
    private let swipeFeedback = UIImpactFeedbackGenerator(style: .light)
    private lazy var swipePan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))

    private var state: AppState?
    private var palette: ThemePalette?
    private var previousSong: Song?
    private var nextSong: Song?
    private var panMode: PanMode = .none
    /// While a track-change animation runs, store updates are held back so the cells don't
    /// jump; they're rendered once the incoming track has settled in the centre.
    private var isCommittingSwipe = false

    private var canGoNext: Bool { state?.canGoNext ?? false }
    private var canGoPrevious: Bool { state?.canGoPrevious ?? false }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 12
        layer.shadowOffset = CGSize(width: 0, height: 6)

        blurView.layer.cornerRadius = 16
        blurView.layer.cornerCurve = .continuous
        blurView.clipsToBounds = true
        blurView.layer.borderWidth = 1
        blurView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(blurView)

        playButton.tintColor = .white
        playButton.layer.cornerRadius = 18
        playButton.translatesAutoresizingMaskIntoConstraints = false
        playButton.addTarget(self, action: #selector(handleTogglePlay), for: .touchUpInside)

        trackInfoView.clipsToBounds = true
        trackInfoView.translatesAutoresizingMaskIntoConstraints = false
        for cell in [previousCell, nextCell, currentCell] {
            cell.translatesAutoresizingMaskIntoConstraints = false
            trackInfoView.addSubview(cell)
            NSLayoutConstraint.activate([
                cell.topAnchor.constraint(equalTo: trackInfoView.topAnchor),
                cell.bottomAnchor.constraint(equalTo: trackInfoView.bottomAnchor),
                cell.leadingAnchor.constraint(equalTo: trackInfoView.leadingAnchor),
                cell.trailingAnchor.constraint(equalTo: trackInfoView.trailingAnchor),
            ])
        }

        let content = blurView.contentView
        content.addSubview(trackInfoView)
        content.addSubview(playButton)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleExpand))
        content.addGestureRecognizer(tap)

        swipePan.delegate = self
        content.addGestureRecognizer(swipePan)

        NSLayoutConstraint.activate([
            blurView.topAnchor.constraint(equalTo: topAnchor),
            blurView.bottomAnchor.constraint(equalTo: bottomAnchor),
            blurView.leadingAnchor.constraint(equalTo: leadingAnchor),
            blurView.trailingAnchor.constraint(equalTo: trailingAnchor),

            trackInfoView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            trackInfoView.topAnchor.constraint(equalTo: content.topAnchor),
            trackInfoView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            trackInfoView.trailingAnchor.constraint(equalTo: playButton.leadingAnchor, constant: -8),

            playButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            playButton.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            playButton.widthAnchor.constraint(equalToConstant: 36),
            playButton.heightAnchor.constraint(equalToConstant: 36),
        ])

        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "Next Track") { [weak self] _ in
                guard let self, self.canGoNext else { return false }
                self.onNext?()
                return true
            },
            UIAccessibilityCustomAction(name: "Previous Track") { [weak self] _ in
                guard let self, self.canGoPrevious else { return false }
                self.onPrevious?()
                return true
            },
            UIAccessibilityCustomAction(name: "Open Player") { [weak self] _ in
                self?.onExpand?()
                return true
            },
        ]

        layoutCarousel(offset: 0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func apply(state: AppState, queue: QueueState, palette: ThemePalette) {
        self.state = state
        self.palette = palette
        previousSong = queue.previous
        nextSong = queue.upNext.first ?? queue.upcoming.first

        blurView.layer.borderColor = palette.borderGlass.cgColor
        playButton.backgroundColor = palette.accent
        let playSymbol = state.playing ? "pause.fill" : "play.fill"
        playButton.setImage(UIImage(systemName: playSymbol), for: .normal)

        if !isCommittingSwipe {
            renderCells()
        }
    }

    private func renderCells() {
        guard let state, let palette else { return }
        currentCell.configure(
            title: state.currentTitle, artist: state.currentArtist,
            artworkPath: state.currentArtworkPath, palette: palette
        )
        previousCell.configure(song: canGoPrevious ? previousSong : nil, palette: palette)
        nextCell.configure(song: canGoNext ? nextSong : nil, palette: palette)
    }

    @objc private func handleExpand() { onExpand?() }
    @objc private func handleTogglePlay() { onTogglePlay?() }

    // MARK: - Carousel layout

    /// Positions the three cells for a horizontal drag of `offset` points. The outgoing track
    /// fades as it leaves and the incoming one fades in as it arrives.
    private func layoutCarousel(offset: CGFloat) {
        let width = max(trackInfoView.bounds.width, 1)
        let progress = min(abs(offset) / width, 1)
        previousCell.transform = CGAffineTransform(translationX: offset - width, y: 0)
        currentCell.transform = CGAffineTransform(translationX: offset, y: 0)
        nextCell.transform = CGAffineTransform(translationX: offset + width, y: 0)
        currentCell.alpha = 1 - progress
        previousCell.alpha = offset > 0 ? progress : 0
        nextCell.alpha = offset < 0 ? progress : 0
    }

    // MARK: - Gestures

    /// Horizontal drags change track, upward drags open the player. Downward drags are left
    /// alone so they never fight the list scrolling behind the bar.
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === swipePan else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        guard !isCommittingSwipe else { return false }
        let velocity = swipePan.velocity(in: self)
        if abs(velocity.x) > abs(velocity.y) {
            panMode = .horizontal
            return true
        }
        if velocity.y < 0 {
            panMode = .vertical
            return true
        }
        return false
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        switch panMode {
        case .horizontal: handleHorizontalPan(pan)
        case .vertical: handleVerticalPan(pan)
        case .none: break
        }
        if pan.state == .ended || pan.state == .cancelled || pan.state == .failed {
            panMode = .none
        }
    }

    private func handleHorizontalPan(_ pan: UIPanGestureRecognizer) {
        let dx = pan.translation(in: self).x
        // Swiping left (dx < 0) advances; swiping right goes back.
        let allowed = dx < 0 ? canGoNext : canGoPrevious

        switch pan.state {
        case .began:
            swipeFeedback.prepare()
        case .changed:
            // Rubber-band when there's nothing to skip to in that direction.
            layoutCarousel(offset: allowed ? dx : dx * 0.2)
        case .ended:
            let velocityX = pan.velocity(in: self).x
            let flicked = abs(velocityX) > 500 && (velocityX < 0) == (dx < 0)
            if allowed, abs(dx) > trackInfoView.bounds.width * 0.3 || flicked {
                commitSwipe(forward: dx < 0, velocityX: velocityX)
            } else {
                settleCarousel(velocityX: velocityX)
            }
        case .cancelled, .failed:
            settleCarousel(velocityX: 0)
        default:
            break
        }
    }

    private func commitSwipe(forward: Bool, velocityX: CGFloat) {
        isCommittingSwipe = true
        swipeFeedback.impactOccurred()

        let width = trackInfoView.bounds.width
        let target = forward ? -width : width
        let hasIncomingPreview = forward ? nextSong != nil : previousSong != nil
        let remaining = target - currentCell.transform.tx
        let springVelocity = remaining == 0 ? 0 : min(abs(velocityX / remaining), 30)

        // Start the track change right away so playback doesn't wait on the animation.
        if forward { onNext?() } else { onPrevious?() }

        UIView.animate(
            withDuration: 0.4, delay: 0,
            usingSpringWithDamping: 0.9, initialSpringVelocity: springVelocity,
            options: [.beginFromCurrentState]
        ) {
            self.layoutCarousel(offset: target)
        } completion: { _ in
            // The incoming cell now sits where the current one belongs: swap content and
            // snap back to the resting layout, which looks identical.
            self.isCommittingSwipe = false
            self.renderCells()
            if hasIncomingPreview {
                self.layoutCarousel(offset: 0)
            } else {
                // No preview of the neighbour was available, so slide the new track in now.
                self.layoutCarousel(offset: -target * 0.5)
                self.currentCell.alpha = 0
                UIView.animate(
                    withDuration: 0.45, delay: 0,
                    usingSpringWithDamping: 0.85, initialSpringVelocity: 0,
                    options: [.allowUserInteraction]
                ) {
                    self.layoutCarousel(offset: 0)
                }
            }
        }
    }

    private func settleCarousel(velocityX: CGFloat) {
        let distance = currentCell.transform.tx
        let springVelocity = distance == 0 ? 0 : min(abs(velocityX / distance), 20)
        UIView.animate(
            withDuration: 0.4, delay: 0,
            usingSpringWithDamping: 0.8, initialSpringVelocity: springVelocity,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            self.layoutCarousel(offset: 0)
        }
    }

    private func handleVerticalPan(_ pan: UIPanGestureRecognizer) {
        onExpandPan?(pan)
    }
}

/// Artwork + title/artist, one slot of the mini player's carousel.
private final class MiniPlayerTrackCell: UIView {
    private let artworkView = ArtworkImageView()
    private let titleLabel = UILabel()
    private let artistLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        artworkView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail

        artistLabel.font = .systemFont(ofSize: 12, weight: .regular)
        artistLabel.lineBreakMode = .byTruncatingTail

        let textStack = UIStackView(arrangedSubviews: [titleLabel, artistLabel])
        textStack.axis = .vertical
        textStack.spacing = 1
        textStack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(artworkView)
        addSubview(textStack)

        NSLayoutConstraint.activate([
            artworkView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            artworkView.centerYAnchor.constraint(equalTo: centerYAnchor),
            artworkView.widthAnchor.constraint(equalToConstant: 42),
            artworkView.heightAnchor.constraint(equalToConstant: 42),

            textStack.leadingAnchor.constraint(equalTo: artworkView.trailingAnchor, constant: 10),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func configure(title: String, artist: String, artworkPath: String?, palette: ThemePalette) {
        isHidden = false
        artworkView.configure(path: artworkPath, cornerRadius: 8, accent: palette.accent)
        titleLabel.text = title
        titleLabel.textColor = palette.textPrimary
        artistLabel.text = artist
        artistLabel.textColor = palette.textSecondary
    }

    /// `nil` hides the slot (no neighbouring track in that direction).
    func configure(song: Song?, palette: ThemePalette) {
        guard let song else {
            isHidden = true
            return
        }
        configure(title: song.title, artist: song.artist, artworkPath: song.artworkPath, palette: palette)
    }
}

private final class ErrorBannerView: UIView {
    var onDismiss: (() -> Void)?

    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    private let label = UILabel()
    private let closeButton = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        blurView.layer.cornerRadius = 12
        blurView.layer.cornerCurve = .continuous
        blurView.clipsToBounds = true
        blurView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(blurView)

        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.numberOfLines = 2
        label.translatesAutoresizingMaskIntoConstraints = false

        closeButton.setImage(UIImage(systemName: "xmark"), for: .normal)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.addTarget(self, action: #selector(handleDismiss), for: .touchUpInside)

        let content = blurView.contentView
        content.addSubview(label)
        content.addSubview(closeButton)

        NSLayoutConstraint.activate([
            blurView.topAnchor.constraint(equalTo: topAnchor),
            blurView.bottomAnchor.constraint(equalTo: bottomAnchor),
            blurView.leadingAnchor.constraint(equalTo: leadingAnchor),
            blurView.trailingAnchor.constraint(equalTo: trailingAnchor),

            label.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
            label.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -8),

            closeButton.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            closeButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            closeButton.widthAnchor.constraint(equalToConstant: 28),
            closeButton.heightAnchor.constraint(equalToConstant: 28),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func setMessage(_ text: String) {
        label.text = text
    }

    @objc private func handleDismiss() { onDismiss?() }
}

/// Block-based `CADisplayLink` (the link retains its target, so the target holds the block).
private final class DisplayLinkTarget {
    private let tick: (CADisplayLink) -> Void

    private init(tick: @escaping (CADisplayLink) -> Void) {
        self.tick = tick
    }

    static func make(_ tick: @escaping (CADisplayLink) -> Void) -> CADisplayLink {
        let link = CADisplayLink(target: DisplayLinkTarget(tick: tick), selector: #selector(handleTick(_:)))
        link.add(to: .main, forMode: .common)
        return link
    }

    @objc private func handleTick(_ link: CADisplayLink) {
        tick(link)
    }
}
