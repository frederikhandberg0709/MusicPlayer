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

private final class MiniPlayerBarView: UIView {
    var onExpand: (() -> Void)?
    var onTogglePlay: (() -> Void)?
    var onNext: (() -> Void)?

    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    private let artworkView = ArtworkImageView()
    private let titleLabel = UILabel()
    private let artistLabel = UILabel()
    private let playButton = UIButton(type: .system)
    private let nextButton = UIButton(type: .system)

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

        nextButton.setImage(UIImage(systemName: "forward.fill"), for: .normal)
        nextButton.translatesAutoresizingMaskIntoConstraints = false
        nextButton.addTarget(self, action: #selector(handleNext), for: .touchUpInside)

        let content = blurView.contentView
        content.addSubview(artworkView)
        content.addSubview(textStack)
        content.addSubview(playButton)
        content.addSubview(nextButton)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleExpand))
        content.addGestureRecognizer(tap)

        NSLayoutConstraint.activate([
            blurView.topAnchor.constraint(equalTo: topAnchor),
            blurView.bottomAnchor.constraint(equalTo: bottomAnchor),
            blurView.leadingAnchor.constraint(equalTo: leadingAnchor),
            blurView.trailingAnchor.constraint(equalTo: trailingAnchor),

            artworkView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            artworkView.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            artworkView.widthAnchor.constraint(equalToConstant: 42),
            artworkView.heightAnchor.constraint(equalToConstant: 42),

            textStack.leadingAnchor.constraint(equalTo: artworkView.trailingAnchor, constant: 10),
            textStack.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: playButton.leadingAnchor, constant: -8),

            playButton.trailingAnchor.constraint(equalTo: nextButton.leadingAnchor, constant: -6),
            playButton.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            playButton.widthAnchor.constraint(equalToConstant: 36),
            playButton.heightAnchor.constraint(equalToConstant: 36),

            nextButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            nextButton.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            nextButton.widthAnchor.constraint(equalToConstant: 32),
            nextButton.heightAnchor.constraint(equalToConstant: 32),
        ])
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

        nextButton.tintColor = palette.textPrimary
        nextButton.isEnabled = state.canGoNext
        nextButton.alpha = state.canGoNext ? 1.0 : 0.35
    }

    @objc private func handleExpand() { onExpand?() }
    @objc private func handleTogglePlay() { onTogglePlay?() }
    @objc private func handleNext() { onNext?() }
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
