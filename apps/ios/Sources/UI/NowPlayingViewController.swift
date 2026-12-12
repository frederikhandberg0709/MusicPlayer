import UIKit

final class NowPlayingViewController: UIViewController, UIGestureRecognizerDelegate {
    /// Drives swipe-down-to-dismiss when the player was presented as the custom sheet.
    weak var sheetTransition: PlayerSheetTransition?

    private let backdropView = AmbientBackdropView()
    private let grabber = UIView()
    private lazy var grabberWidth = grabber.widthAnchor.constraint(equalToConstant: Self.grabberRestWidth)
    private let trackCarousel = NowPlayingTrackCarousel()
    private let waveformView = WaveformScrubberView()
    private let elapsedLabel = UILabel()
    private let durationLabel = UILabel()

    private let shuffleButton = UIButton(type: .system)
    private let prevButton = UIButton(type: .system)
    private let playButton = UIButton(type: .system)
    private let nextButton = UIButton(type: .system)
    private let repeatButton = UIButton(type: .system)

    private let speedButton = UIButton(type: .system)
    private let eqButton = UIButton(type: .system)
    private let queueButton = UIButton(type: .system)

    private var observerToken: UUID?

    override func viewDidLoad() {
        super.viewDidLoad()
        buildUI()
        apply(state: PlayerStore.shared.state, waveformChanged: true)

        let dismissPan = UIPanGestureRecognizer(target: self, action: #selector(handleDismissPan(_:)))
        dismissPan.delegate = self
        view.addGestureRecognizer(dismissPan)

        observerToken = PlayerStore.shared.addObserver { [weak self] changes in
            guard let self else { return }
            self.apply(state: PlayerStore.shared.state, waveformChanged: changes.contains(.waveform))
        }
    }

    deinit {
        if let token = observerToken {
            PlayerStore.shared.removeObserver(token)
        }
    }

    // MARK: - Swipe down to dismiss

    /// Only downward drags; horizontal ones stay with the waveform scrubber.
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer, sheetTransition != nil else { return false }
        let velocity = pan.velocity(in: view)
        return velocity.y > 0 && velocity.y > abs(velocity.x)
    }

    @objc private func handleDismissPan(_ pan: UIPanGestureRecognizer) {
        guard let sheetTransition else { return }
        // Measured in the container: the sheet itself moves with the finger.
        let space = view.superview ?? view
        let dy = pan.translation(in: space).y
        switch pan.state {
        case .began:
            sheetTransition.beginInteractive()
            dismiss(animated: true)
            sheetTransition.updateInteractive(translationY: dy)
            setGrabber(dragDistance: dy, animated: true)
        case .changed:
            sheetTransition.updateInteractive(translationY: dy)
            setGrabber(dragDistance: dy, animated: false)
        case .ended:
            sheetTransition.endInteractive(velocityY: pan.velocity(in: space).y)
            setGrabber(dragDistance: nil, animated: true)
        case .cancelled, .failed:
            sheetTransition.endInteractive(velocityY: 0)
            setGrabber(dragDistance: nil, animated: true)
        default:
            break
        }
    }

    // MARK: - Grabber

    private static let grabberRestWidth: CGFloat = 40
    private static let grabberRestAlpha: CGFloat = 0.32

    /// Widens and brightens the grabber while the sheet is being dragged, growing a little
    /// more the further it's pulled. `nil` returns it to rest.
    private func setGrabber(dragDistance: CGFloat?, animated: Bool) {
        let width: CGFloat
        let alpha: CGFloat
        if let dragDistance {
            let pull = min(max(dragDistance, 0) / 160, 1)
            width = 56 + 16 * pull
            alpha = 0.6 + 0.3 * pull
        } else {
            width = Self.grabberRestWidth
            alpha = Self.grabberRestAlpha
        }

        let changes = {
            self.grabberWidth.constant = width
            self.grabber.backgroundColor = UIColor.white.withAlphaComponent(alpha)
            self.grabber.superview?.layoutIfNeeded()
        }
        if animated {
            UIView.animate(
                withDuration: 0.35, delay: 0,
                usingSpringWithDamping: 0.7, initialSpringVelocity: 0,
                options: [.allowUserInteraction, .beginFromCurrentState],
                animations: changes
            )
        } else {
            changes()
        }
    }

    override func accessibilityPerformEscape() -> Bool {
        dismiss(animated: true)
        return true
    }

    private func buildUI() {
        backdropView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(backdropView)
        NSLayoutConstraint.activate([
            backdropView.topAnchor.constraint(equalTo: view.topAnchor),
            backdropView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            backdropView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backdropView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        grabber.backgroundColor = UIColor.white.withAlphaComponent(Self.grabberRestAlpha)
        grabber.layer.cornerRadius = 2.5
        grabber.translatesAutoresizingMaskIntoConstraints = false

        trackCarousel.translatesAutoresizingMaskIntoConstraints = false
        trackCarousel.onNext = { PlayerStore.shared.nextTrack() }
        trackCarousel.onPrevious = { PlayerStore.shared.skipToPreviousTrack() }

        waveformView.translatesAutoresizingMaskIntoConstraints = false
        waveformView.onSeek = { secs in
            PlayerStore.shared.seekTo(secs)
        }

        elapsedLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        durationLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)

        let timesRow = UIStackView(arrangedSubviews: [elapsedLabel, UIView(), durationLabel])
        timesRow.axis = .horizontal

        let scrubberStack = UIStackView(arrangedSubviews: [waveformView, timesRow])
        scrubberStack.axis = .vertical
        scrubberStack.spacing = 6

        configureTransportButtons()
        let transportRow = UIStackView(arrangedSubviews: [shuffleButton, prevButton, playButton, nextButton, repeatButton])
        transportRow.axis = .horizontal
        transportRow.alignment = .center
        transportRow.distribution = .equalSpacing

        configureUtilityButtons()
        let utilityRow = UIStackView(arrangedSubviews: [speedButton, eqButton, queueButton])
        utilityRow.axis = .horizontal
        utilityRow.spacing = 12
        utilityRow.distribution = .fillEqually

        let mainStack = UIStackView(arrangedSubviews: [grabber, trackCarousel, scrubberStack, transportRow, utilityRow])
        mainStack.axis = .vertical
        mainStack.alignment = .center
        mainStack.spacing = 22
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(mainStack)

        NSLayoutConstraint.activate([
            grabberWidth,
            grabber.heightAnchor.constraint(equalToConstant: 5),

            trackCarousel.widthAnchor.constraint(equalTo: view.widthAnchor),

            scrubberStack.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -48),
            waveformView.heightAnchor.constraint(equalToConstant: 46),

            transportRow.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -64),
            playButton.widthAnchor.constraint(equalToConstant: 68),
            playButton.heightAnchor.constraint(equalToConstant: 68),

            utilityRow.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -48),

            mainStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            mainStack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            mainStack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    private func configureTransportButtons() {
        shuffleButton.addAction(UIAction { _ in PlayerStore.shared.cycleShuffleMode() }, for: .touchUpInside)

        prevButton.setImage(UIImage(systemName: "backward.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 24)), for: .normal)
        prevButton.addAction(UIAction { _ in PlayerStore.shared.previousTrack() }, for: .touchUpInside)

        playButton.tintColor = .white
        playButton.layer.cornerRadius = 34
        playButton.addAction(UIAction { _ in PlayerStore.shared.togglePlayback() }, for: .touchUpInside)

        nextButton.setImage(UIImage(systemName: "forward.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 24)), for: .normal)
        nextButton.addAction(UIAction { _ in PlayerStore.shared.nextTrack() }, for: .touchUpInside)

        repeatButton.addAction(UIAction { _ in PlayerStore.shared.cycleRepeatMode() }, for: .touchUpInside)
    }

    private func configureUtilityButtons() {
        let speedActions = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0].map { speed in
            UIAction(title: String(format: "%.2g×", speed)) { _ in
                PlayerStore.shared.applyPlaybackSpeed(speed)
            }
        }
        speedButton.menu = UIMenu(title: "Playback Speed", children: speedActions)
        speedButton.showsMenuAsPrimaryAction = true

        eqButton.addAction(UIAction { [weak self] _ in
            let nav = UINavigationController(rootViewController: EqualizerViewController(showsDoneButton: true))
            self?.present(nav, animated: true)
        }, for: .touchUpInside)

        queueButton.addAction(UIAction { [weak self] _ in
            let nav = UINavigationController(rootViewController: QueueViewController())
            self?.present(nav, animated: true)
        }, for: .touchUpInside)

        for btn in [speedButton, eqButton, queueButton] {
            var cfg = UIButton.Configuration.tinted()
            cfg.cornerStyle = .capsule
            btn.configuration = cfg
        }
    }

    private func apply(state: AppState, waveformChanged: Bool) {
        let palette = ThemePalette(state: state)
        backdropView.apply(state: state)

        trackCarousel.apply(state: state, queue: PlayerStore.shared.queue, palette: palette)

        if waveformChanged {
            waveformView.peaks = PlayerStore.shared.waveformPeaks
        }
        waveformView.positionSecs = state.positionSecs
        waveformView.durationSecs = state.durationSecs
        waveformView.accentColor = palette.accent
        waveformView.inactiveColor = palette.textMuted.withAlphaComponent(0.35)
        waveformView.alpha = state.waveformLoading ? 0.55 : 1.0

        elapsedLabel.text = formatDuration(state.positionSecs)
        elapsedLabel.textColor = palette.textMuted
        durationLabel.text = formatDuration(state.durationSecs)
        durationLabel.textColor = palette.textMuted

        let shuffleSymbol = state.shuffleMode == .smart ? "sparkles" : "shuffle"
        shuffleButton.setImage(UIImage(systemName: shuffleSymbol), for: .normal)
        shuffleButton.tintColor = state.shuffleMode == .off ? palette.textSecondary : palette.accent

        prevButton.tintColor = palette.textPrimary

        let playSymbol = state.playing ? "pause.fill" : "play.fill"
        playButton.setImage(UIImage(systemName: playSymbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 26, weight: .bold)), for: .normal)
        playButton.backgroundColor = palette.accent
        playButton.layer.shadowColor = palette.accent.cgColor
        playButton.layer.shadowOpacity = 0.45
        playButton.layer.shadowRadius = 16
        playButton.layer.shadowOffset = CGSize(width: 0, height: 6)

        nextButton.tintColor = palette.textPrimary
        nextButton.isEnabled = state.canGoNext
        nextButton.alpha = state.canGoNext ? 1.0 : 0.35

        let repeatSymbol = state.repeatMode == .one ? "repeat.1" : "repeat"
        repeatButton.setImage(UIImage(systemName: repeatSymbol), for: .normal)
        repeatButton.tintColor = state.repeatMode == .off ? palette.textSecondary : palette.accent

        speedButton.configuration?.title = String(format: "%.2g×", state.playbackSpeed)
        eqButton.configuration?.title = state.eqBypassed ? "EQ Off" : state.activeEqPreset
        queueButton.configuration?.title = "Queue (\(state.queueCount))"
    }
}

/// Artwork + track info of the full player, laid out as previous / current / next slots.
/// Swipe left for the next track in the queue, right for the previous one; the neighbouring
/// track slides in with your finger.
private final class NowPlayingTrackCarousel: UIView, UIGestureRecognizerDelegate {
    var onNext: (() -> Void)?
    var onPrevious: (() -> Void)?

    private let previousCell = NowPlayingTrackCell()
    private let currentCell = NowPlayingTrackCell()
    private let nextCell = NowPlayingTrackCell()
    private let swipeFeedback = UIImpactFeedbackGenerator(style: .light)
    private lazy var swipePan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))

    private var state: AppState?
    private var palette: ThemePalette?
    private var previousSong: Song?
    private var nextSong: Song?
    /// While a track-change animation runs, store updates are held back so the cells don't
    /// jump; they're rendered once the incoming track has settled in the centre.
    private var isCommittingSwipe = false

    private var canGoNext: Bool { state?.canGoNext ?? false }
    private var canGoPrevious: Bool { state?.canGoPrevious ?? false }

    override init(frame: CGRect) {
        super.init(frame: frame)
        // The artwork glow and the sliding neighbours must not be cut off.
        clipsToBounds = false

        for cell in [previousCell, nextCell, currentCell] {
            cell.translatesAutoresizingMaskIntoConstraints = false
            addSubview(cell)
            NSLayoutConstraint.activate([
                cell.topAnchor.constraint(equalTo: topAnchor),
                cell.leadingAnchor.constraint(equalTo: leadingAnchor),
                cell.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
        }
        // The current track decides the carousel's height.
        currentCell.bottomAnchor.constraint(equalTo: bottomAnchor).isActive = true

        // UIKit asks a view's `gestureRecognizerShouldBegin` only about recognizers on its
        // ancestors, never its own, so the horizontal-only check must go through the delegate.
        swipePan.delegate = self
        addGestureRecognizer(swipePan)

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

        layoutCarousel(offset: 0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func apply(state: AppState, queue: QueueState, palette: ThemePalette) {
        self.state = state
        self.palette = palette
        previousSong = queue.previous
        nextSong = queue.upNext.first ?? queue.upcoming.first

        if !isCommittingSwipe {
            renderCells()
        }
    }

    private func renderCells() {
        guard let state, let palette else { return }
        var format = state.currentFormat.uppercased()
        if !format.isEmpty {
            format += String(format: " • %.1f kHz", Double(state.sampleRate) / 1000.0)
        }
        currentCell.configure(
            title: state.currentTitle, artist: state.currentArtist, album: state.currentAlbum,
            format: format, artworkPath: state.currentArtworkPath,
            palette: palette, glowStrength: state.glowStrength
        )
        previousCell.configure(song: canGoPrevious ? previousSong : nil, palette: palette, glowStrength: state.glowStrength)
        nextCell.configure(song: canGoNext ? nextSong : nil, palette: palette, glowStrength: state.glowStrength)
    }

    // MARK: - Carousel layout

    /// Positions the three cells for a horizontal drag of `offset` points. Neighbours sit one
    /// full width away, so at rest they are off-screen.
    private func layoutCarousel(offset: CGFloat) {
        let width = max(bounds.width, 1)
        let progress = min(abs(offset) / width, 1)
        previousCell.transform = CGAffineTransform(translationX: offset - width, y: 0)
        currentCell.transform = CGAffineTransform(translationX: offset, y: 0)
        nextCell.transform = CGAffineTransform(translationX: offset + width, y: 0)
        currentCell.alpha = 1 - progress * 0.6
        previousCell.alpha = offset > 0 ? 0.4 + progress * 0.6 : 0
        nextCell.alpha = offset < 0 ? 0.4 + progress * 0.6 : 0
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if !isCommittingSwipe, currentCell.transform.tx == 0 {
            layoutCarousel(offset: 0)
        }
    }

    // MARK: - Gestures

    /// Only claim mostly-horizontal drags, so the sheet's swipe-down-to-dismiss keeps working.
    /// This is both the delegate method for our own pan and UIView's hook for recognizers on
    /// ancestors (such as the dismiss pan), which must be left alone.
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === swipePan else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        guard !isCommittingSwipe else { return false }
        let velocity = swipePan.velocity(in: self)
        let translation = swipePan.translation(in: self)
        return abs(velocity.x) > abs(velocity.y) && abs(translation.x) >= abs(translation.y)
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
            layoutCarousel(offset: allowed ? dx : dx * 0.2)
        case .ended:
            let velocityX = pan.velocity(in: self).x
            let flicked = abs(velocityX) > 500 && (velocityX < 0) == (dx < 0)
            if allowed, abs(dx) > bounds.width * 0.3 || flicked {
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

        let width = bounds.width
        let target = forward ? -width : width
        let hasIncomingPreview = forward ? nextSong != nil : previousSong != nil
        let remaining = target - currentCell.transform.tx
        let springVelocity = remaining == 0 ? 0 : min(abs(velocityX / remaining), 30)

        // Start the track change right away so playback doesn't wait on the animation.
        if forward { onNext?() } else { onPrevious?() }

        UIView.animate(
            withDuration: 0.45, delay: 0,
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
                self.layoutCarousel(offset: -target * 0.3)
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
}

/// Large artwork with title, artist, album and format underneath; one slot of the carousel.
private final class NowPlayingTrackCell: UIView {
    private let artworkView = ArtworkImageView()
    private let titleLabel = UILabel()
    private let artistLabel = UILabel()
    private let albumLabel = UILabel()
    private let formatPill = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        artworkView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 22, weight: .bold)
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 2

        artistLabel.font = .systemFont(ofSize: 17, weight: .medium)
        artistLabel.textAlignment = .center
        artistLabel.lineBreakMode = .byTruncatingTail

        albumLabel.font = .systemFont(ofSize: 14, weight: .regular)
        albumLabel.textAlignment = .center
        albumLabel.lineBreakMode = .byTruncatingTail

        formatPill.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        formatPill.textAlignment = .center
        formatPill.layer.cornerRadius = 10
        formatPill.clipsToBounds = true

        let metaStack = UIStackView(arrangedSubviews: [titleLabel, artistLabel, albumLabel, formatPill])
        metaStack.axis = .vertical
        metaStack.alignment = .center
        metaStack.spacing = 5

        let stack = UIStackView(arrangedSubviews: [artworkView, metaStack])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 22
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),

            artworkView.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.72),
            artworkView.heightAnchor.constraint(equalTo: artworkView.widthAnchor),

            metaStack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -40),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func configure(
        title: String, artist: String, album: String, format: String,
        artworkPath: String?, palette: ThemePalette, glowStrength: Double
    ) {
        isHidden = false
        artworkView.configure(path: artworkPath, cornerRadius: 20, accent: palette.accent, glowStrength: glowStrength)

        titleLabel.text = title
        titleLabel.textColor = palette.textPrimary

        artistLabel.text = artist
        artistLabel.textColor = palette.textSecondary

        albumLabel.text = album
        albumLabel.isHidden = album.isEmpty
        albumLabel.textColor = palette.textMuted

        formatPill.isHidden = format.isEmpty
        formatPill.text = "   \(format)   "
        formatPill.textColor = palette.textSecondary
        formatPill.backgroundColor = palette.bgPanel
    }

    /// `nil` hides the slot (no neighbouring track in that direction).
    func configure(song: Song?, palette: ThemePalette, glowStrength: Double) {
        guard let song else {
            isHidden = true
            return
        }
        // The sample rate is only known once a track is loaded, so neighbours show the codec alone.
        configure(
            title: song.title, artist: song.artist, album: song.album,
            format: song.format.uppercased(), artworkPath: song.artworkPath,
            palette: palette, glowStrength: glowStrength
        )
    }
}
