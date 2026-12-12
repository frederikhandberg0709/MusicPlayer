import UIKit

/// Root `UITabBarController` managing the 4 top-level tabs, ambient blurred backdrop,
/// docked glass `MiniPlayerBar`, and dismissible error banner.
final class RootTabBarController: UITabBarController {
    private let backdropView = AmbientBackdropView()
    private let miniPlayerBar = MiniPlayerBarView()
    private let errorBanner = ErrorBannerView()
    private var observerToken: UUID?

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

        configureTabBarAppearance()
        installMiniPlayerBar()
        installErrorBanner()

        apply(state: PlayerStore.shared.state)
        observerToken = PlayerStore.shared.addObserver { [weak self] changes in
            if changes.intersects([.state, .track, .theme]) {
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
            let vc = NowPlayingViewController()
            vc.modalPresentationStyle = .pageSheet
            self?.present(vc, animated: true)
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
            miniPlayerBar.apply(state: state, palette: palette)
        }

        if state.errorMessage.isEmpty {
            errorBanner.isHidden = true
        } else {
            errorBanner.isHidden = false
            errorBanner.setMessage(state.errorMessage)
        }
    }
}

/// Docked mini player. Swipe the track info left for the next track in the queue,
/// right for the previous one; tap anywhere else to expand the full player.
private final class MiniPlayerBarView: UIView, UIGestureRecognizerDelegate {
    var onExpand: (() -> Void)?
    var onTogglePlay: (() -> Void)?
    var onNext: (() -> Void)?
    var onPrevious: (() -> Void)?

    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    private let artworkView = ArtworkImageView()
    private let titleLabel = UILabel()
    private let artistLabel = UILabel()
    private let playButton = UIButton(type: .system)
    /// Artwork + labels; this is what slides with the finger during a swipe.
    private let trackInfoView = UIView()
    private let swipeFeedback = UIImpactFeedbackGenerator(style: .light)
    private var canGoNext = false
    private var canGoPrevious = false
    private var isCommittingSwipe = false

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

        artworkView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail

        artistLabel.font = .systemFont(ofSize: 12, weight: .regular)
        artistLabel.lineBreakMode = .byTruncatingTail

        let textStack = UIStackView(arrangedSubviews: [titleLabel, artistLabel])
        textStack.axis = .vertical
        textStack.spacing = 1
        textStack.translatesAutoresizingMaskIntoConstraints = false

        playButton.tintColor = .white
        playButton.layer.cornerRadius = 18
        playButton.translatesAutoresizingMaskIntoConstraints = false
        playButton.addTarget(self, action: #selector(handleTogglePlay), for: .touchUpInside)

        trackInfoView.clipsToBounds = true
        trackInfoView.translatesAutoresizingMaskIntoConstraints = false
        trackInfoView.addSubview(artworkView)
        trackInfoView.addSubview(textStack)

        let content = blurView.contentView
        content.addSubview(trackInfoView)
        content.addSubview(playButton)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleExpand))
        content.addGestureRecognizer(tap)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        content.addGestureRecognizer(pan)

        NSLayoutConstraint.activate([
            blurView.topAnchor.constraint(equalTo: topAnchor),
            blurView.bottomAnchor.constraint(equalTo: bottomAnchor),
            blurView.leadingAnchor.constraint(equalTo: leadingAnchor),
            blurView.trailingAnchor.constraint(equalTo: trailingAnchor),

            trackInfoView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            trackInfoView.topAnchor.constraint(equalTo: content.topAnchor),
            trackInfoView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            trackInfoView.trailingAnchor.constraint(equalTo: playButton.leadingAnchor, constant: -8),

            artworkView.leadingAnchor.constraint(equalTo: trackInfoView.leadingAnchor, constant: 10),
            artworkView.centerYAnchor.constraint(equalTo: trackInfoView.centerYAnchor),
            artworkView.widthAnchor.constraint(equalToConstant: 42),
            artworkView.heightAnchor.constraint(equalToConstant: 42),

            textStack.leadingAnchor.constraint(equalTo: artworkView.trailingAnchor, constant: 10),
            textStack.centerYAnchor.constraint(equalTo: trackInfoView.centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: trackInfoView.trailingAnchor),

            playButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            playButton.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            playButton.widthAnchor.constraint(equalToConstant: 36),
            playButton.heightAnchor.constraint(equalToConstant: 36),
        ])

        isAccessibilityElement = false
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
        ]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func apply(state: AppState, palette: ThemePalette) {
        blurView.layer.borderColor = palette.borderGlass.cgColor
        artworkView.configure(path: state.currentArtworkPath, cornerRadius: 8, accent: palette.accent)
        titleLabel.text = state.currentTitle
        titleLabel.textColor = palette.textPrimary
        artistLabel.text = state.currentArtist
        artistLabel.textColor = palette.textSecondary

        playButton.backgroundColor = palette.accent
        let playSymbol = state.playing ? "pause.fill" : "play.fill"
        playButton.setImage(UIImage(systemName: playSymbol), for: .normal)

        canGoNext = state.canGoNext
        canGoPrevious = state.canGoPrevious
    }

    @objc private func handleExpand() { onExpand?() }
    @objc private func handleTogglePlay() { onTogglePlay?() }

    // MARK: - Swipe to change track

    /// Only start the pan for mostly-horizontal drags so taps and vertical scrolls pass through.
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        guard !isCommittingSwipe else { return false }
        let velocity = pan.velocity(in: self)
        return abs(velocity.x) > abs(velocity.y)
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        let dx = pan.translation(in: self).x
        // Swiping left (dx < 0) advances; swiping right goes back.
        let allowed = dx < 0 ? canGoNext : canGoPrevious

        switch pan.state {
        case .began:
            swipeFeedback.prepare()
        case .changed:
            // Rubber-band when there's nothing to skip to in that direction.
            let offset = allowed ? dx : dx * 0.2
            trackInfoView.transform = CGAffineTransform(translationX: offset, y: 0)
            trackInfoView.alpha = allowed ? 1 - min(abs(dx) / bounds.width, 0.6) : 1
        case .ended:
            let velocityX = pan.velocity(in: self).x
            let threshold = bounds.width * 0.25
            let flicked = abs(velocityX) > 500 && (velocityX < 0) == (dx < 0)
            if allowed, abs(dx) > threshold || flicked {
                commitSwipe(forward: dx < 0, velocityX: velocityX)
            } else {
                resetTrackInfo(velocityX: velocityX)
            }
        case .cancelled, .failed:
            resetTrackInfo(velocityX: 0)
        default:
            break
        }
    }

    private func commitSwipe(forward: Bool, velocityX: CGFloat) {
        isCommittingSwipe = true
        swipeFeedback.impactOccurred()
        let width = trackInfoView.bounds.width
        let exitX = forward ? -width : width

        UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseIn, .beginFromCurrentState]) {
            self.trackInfoView.transform = CGAffineTransform(translationX: exitX, y: 0)
            self.trackInfoView.alpha = 0
        } completion: { _ in
            if forward { self.onNext?() } else { self.onPrevious?() }
            // The new track's info enters from the opposite side.
            self.trackInfoView.transform = CGAffineTransform(translationX: -exitX * 0.5, y: 0)
            UIView.animate(
                withDuration: 0.45, delay: 0,
                usingSpringWithDamping: 0.85, initialSpringVelocity: 0,
                options: [.allowUserInteraction]
            ) {
                self.trackInfoView.transform = .identity
                self.trackInfoView.alpha = 1
            } completion: { _ in
                self.isCommittingSwipe = false
            }
        }
    }

    private func resetTrackInfo(velocityX: CGFloat) {
        let distance = trackInfoView.transform.tx
        let springVelocity = distance == 0 ? 0 : abs(velocityX / distance)
        UIView.animate(
            withDuration: 0.4, delay: 0,
            usingSpringWithDamping: 0.75, initialSpringVelocity: min(springVelocity, 20),
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            self.trackInfoView.transform = .identity
            self.trackInfoView.alpha = 1
        }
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
