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

    private let shuffleButton = TransportButton(diameter: 44, pointSize: 18, weight: .medium)
    private let prevButton = TransportButton(diameter: 64, pointSize: 26)
    private let playButton = PlayPauseButton(diameter: 68)
    private let nextButton = TransportButton(diameter: 64, pointSize: 26)
    private let repeatButton = TransportButton(diameter: 44, pointSize: 18, weight: .medium)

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

            // The buttons' hit areas (and press highlights) are wider than their glyphs,
            // so the row reaches a little further out to keep the glyphs where they were.
            transportRow.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -40),

            utilityRow.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -48),

            mainStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            mainStack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            mainStack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    private func configureTransportButtons() {
        shuffleButton.accessibilityLabel = "Shuffle"
        shuffleButton.addAction(UIAction { _ in PlayerStore.shared.cycleShuffleMode() }, for: .touchUpInside)

        prevButton.accessibilityLabel = "Previous"
        prevButton.setSymbol("backward.fill", animated: false)
        prevButton.addAction(UIAction { _ in PlayerStore.shared.previousTrack() }, for: .touchUpInside)

        playButton.tintColor = .white
        playButton.addAction(UIAction { _ in PlayerStore.shared.togglePlayback() }, for: .touchUpInside)

        nextButton.accessibilityLabel = "Next"
        nextButton.setSymbol("forward.fill", animated: false)
        nextButton.addAction(UIAction { _ in PlayerStore.shared.nextTrack() }, for: .touchUpInside)

        repeatButton.accessibilityLabel = "Repeat"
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

        let pressHighlight = palette.textPrimary.withAlphaComponent(palette.mode == .light ? 0.08 : 0.12)
        for button in [shuffleButton, prevButton, nextButton, repeatButton] {
            button.highlightColor = pressHighlight
        }

        shuffleButton.setSymbol(state.shuffleMode == .smart ? "sparkles" : "shuffle")
        shuffleButton.setIconColor(state.shuffleMode == .off ? palette.textSecondary : palette.accent)
        shuffleButton.accessibilityValue = state.shuffleMode == .off ? "Off" : (state.shuffleMode == .smart ? "Smart" : "On")

        prevButton.setIconColor(palette.textPrimary)

        playButton.setPlaying(state.playing)
        playButton.accentColor = palette.accent

        nextButton.setIconColor(palette.textPrimary)
        nextButton.isEnabled = state.canGoNext

        repeatButton.setSymbol(state.repeatMode == .one ? "repeat.1" : "repeat")
        repeatButton.setIconColor(state.repeatMode == .off ? palette.textSecondary : palette.accent)
        repeatButton.accessibilityValue = state.repeatMode == .off ? "Off" : (state.repeatMode == .one ? "One" : "All")

        speedButton.configuration?.title = String(format: "%.2g×", state.playbackSpeed)
        eqButton.configuration?.title = state.eqBypassed ? "EQ Off" : state.activeEqPreset
        queueButton.configuration?.title = "Queue (\(state.queueCount))"
    }
}

// MARK: - Transport controls

/// Base for the transport controls: turns touch-down / touch-up into interruptible
/// spring animations. A release always plays out from wherever the press animation got to,
/// and even a very quick tap holds the pressed look long enough to be seen.
private class PressableControl: UIControl {
    private static let minimumPressDuration: CFTimeInterval = 0.1

    private var pressAnimators: [UIViewPropertyAnimator] = []
    private var pressStartedAt: CFTimeInterval = 0

    var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            updatePressState()
        }
    }

    private func updatePressState() {
        for animator in pressAnimators where animator.state == .active {
            // Freezes the views at their current on-screen values, so the next
            // animation continues from there instead of jumping.
            animator.stopAnimation(true)
        }

        let delay: TimeInterval
        if isHighlighted {
            pressStartedAt = CACurrentMediaTime()
            delay = 0
        } else {
            delay = max(0, Self.minimumPressDuration - (CACurrentMediaTime() - pressStartedAt))
        }

        pressAnimators = makePressAnimators(pressed: isHighlighted)
        for animator in pressAnimators {
            animator.isUserInteractionEnabled = true
            animator.startAnimation(afterDelay: delay)
        }
    }

    /// Subclasses return the (not yet started) animators for entering or leaving the pressed look.
    func makePressAnimators(pressed: Bool) -> [UIViewPropertyAnimator] { [] }
}

/// Shuffle / previous / next / repeat, in the style of Apple Music: pressing shrinks the
/// glyph while a soft round highlight blooms in behind it; letting go springs the glyph
/// back and the highlight swells slightly as it fades away.
private final class TransportButton: PressableControl {
    var highlightColor: UIColor = UIColor.white.withAlphaComponent(0.12) {
        didSet { highlightView.backgroundColor = highlightColor }
    }

    private let diameter: CGFloat
    private let symbolConfiguration: UIImage.SymbolConfiguration
    private let highlightView = UIView()
    private let iconView = UIImageView()
    private var symbolName: String?
    private var iconColor: UIColor?

    private static let highlightRestScale: CGFloat = 0.72

    init(diameter: CGFloat, pointSize: CGFloat, weight: UIImage.SymbolWeight = .regular) {
        self.diameter = diameter
        self.symbolConfiguration = UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        super.init(frame: .zero)

        highlightView.backgroundColor = highlightColor
        highlightView.layer.cornerRadius = diameter / 2
        highlightView.layer.cornerCurve = .circular
        highlightView.alpha = 0
        highlightView.transform = CGAffineTransform(scaleX: Self.highlightRestScale, y: Self.highlightRestScale)
        highlightView.isUserInteractionEnabled = false

        iconView.contentMode = .center
        iconView.preferredSymbolConfiguration = symbolConfiguration
        iconView.isUserInteractionEnabled = false

        for subview in [highlightView, iconView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            addSubview(subview)
        }
        NSLayoutConstraint.activate([
            highlightView.centerXAnchor.constraint(equalTo: centerXAnchor),
            highlightView.centerYAnchor.constraint(equalTo: centerYAnchor),
            highlightView.widthAnchor.constraint(equalToConstant: diameter),
            highlightView.heightAnchor.constraint(equalToConstant: diameter),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    override var intrinsicContentSize: CGSize { CGSize(width: diameter, height: diameter) }

    override var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.iconView.alpha = self.isEnabled ? 1 : 0.35
            }
        }
    }

    /// Swaps the glyph; once the button is on screen the old one morphs into the new one.
    func setSymbol(_ name: String, animated: Bool = true) {
        guard name != symbolName, let image = UIImage(systemName: name, withConfiguration: symbolConfiguration) else { return }
        let isFirst = symbolName == nil
        symbolName = name
        if animated, !isFirst, window != nil {
            iconView.setSymbolImage(image, contentTransition: .replace)
        } else {
            iconView.image = image
        }
    }

    /// Changes the glyph colour, cross-fading when it actually changes (e.g. shuffle on/off).
    func setIconColor(_ color: UIColor) {
        guard color != iconColor else { return }
        let isFirst = iconColor == nil
        iconColor = color
        guard !isFirst, window != nil else {
            iconView.tintColor = color
            return
        }
        UIView.transition(with: iconView, duration: 0.25, options: [.transitionCrossDissolve, .allowUserInteraction]) {
            self.iconView.tintColor = color
        }
    }

    override func makePressAnimators(pressed: Bool) -> [UIViewPropertyAnimator] {
        if pressed {
            // The highlight grows out of the glyph's centre each time a press starts afresh.
            if highlightView.alpha < 0.01 {
                highlightView.transform = CGAffineTransform(scaleX: Self.highlightRestScale, y: Self.highlightRestScale)
            }
            let iconScale: CGFloat = reduceMotion ? 1 : 0.8
            return [
                UIViewPropertyAnimator(duration: 0.32, dampingRatio: 0.78) {
                    self.iconView.transform = CGAffineTransform(scaleX: iconScale, y: iconScale)
                    self.highlightView.transform = .identity
                    self.highlightView.alpha = 1
                },
            ]
        }

        // A touch of overshoot on the way back makes the glyph feel springy rather than linear.
        let iconRelease = UIViewPropertyAnimator(duration: 0.55, dampingRatio: 0.55) {
            self.iconView.transform = .identity
        }
        let highlightRelease = UIViewPropertyAnimator(duration: 0.42, curve: .easeOut) {
            self.highlightView.alpha = 0
            if !self.reduceMotion {
                self.highlightView.transform = CGAffineTransform(scaleX: 1.06, y: 1.06)
            }
        }
        return [iconRelease, highlightRelease]
    }
}

/// The big accent-coloured play / pause disc. Pressing sinks the whole disc a little and
/// brightens its glow; releasing springs it back while the extra glow fades out.
private final class PlayPauseButton: PressableControl {
    var accentColor: UIColor = ThemePalette.defaultAccent {
        didSet {
            guard accentColor != oldValue else { return }
            discView.backgroundColor = accentColor
            discView.layer.shadowColor = accentColor.cgColor
            glowView.layer.shadowColor = accentColor.cgColor
        }
    }

    private let diameter: CGFloat
    private let contentView = UIView()
    /// Extra halo that only shows while pressed. Shadow-only (no fill), drawn from a path.
    private let glowView = UIView()
    private let discView = UIView()
    private let iconView = UIImageView()
    private var isPlaying: Bool?

    private let symbolConfiguration = UIImage.SymbolConfiguration(pointSize: 26, weight: .bold)

    init(diameter: CGFloat) {
        self.diameter = diameter
        super.init(frame: .zero)
        accessibilityLabel = "Play"

        let circle = UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: diameter, height: diameter)).cgPath

        discView.backgroundColor = accentColor
        discView.layer.cornerRadius = diameter / 2
        discView.layer.cornerCurve = .circular
        discView.layer.shadowColor = accentColor.cgColor
        discView.layer.shadowPath = circle
        discView.layer.shadowOpacity = 0.45
        discView.layer.shadowRadius = 16
        discView.layer.shadowOffset = CGSize(width: 0, height: 6)

        glowView.backgroundColor = .clear
        glowView.layer.shadowColor = accentColor.cgColor
        glowView.layer.shadowPath = circle
        glowView.layer.shadowOpacity = 0.75
        glowView.layer.shadowRadius = 26
        glowView.layer.shadowOffset = CGSize(width: 0, height: 4)
        glowView.alpha = 0

        iconView.contentMode = .center
        iconView.preferredSymbolConfiguration = symbolConfiguration
        iconView.tintColor = .white

        contentView.isUserInteractionEnabled = false
        contentView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentView)
        NSLayoutConstraint.activate([
            contentView.topAnchor.constraint(equalTo: topAnchor),
            contentView.bottomAnchor.constraint(equalTo: bottomAnchor),
            contentView.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])

        for subview in [glowView, discView, iconView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            glowView.topAnchor.constraint(equalTo: contentView.topAnchor),
            glowView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            glowView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            glowView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            discView.topAnchor.constraint(equalTo: contentView.topAnchor),
            discView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            discView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            discView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            iconView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }

    override var intrinsicContentSize: CGSize { CGSize(width: diameter, height: diameter) }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        iconView.tintColor = tintColor
    }

    /// Morphs between the play and pause glyphs.
    func setPlaying(_ playing: Bool) {
        guard playing != isPlaying,
              let image = UIImage(systemName: playing ? "pause.fill" : "play.fill", withConfiguration: symbolConfiguration)
        else { return }
        let isFirst = isPlaying == nil
        isPlaying = playing
        accessibilityLabel = playing ? "Pause" : "Play"
        if !isFirst, window != nil {
            iconView.setSymbolImage(image, contentTransition: .replace)
        } else {
            iconView.image = image
        }
    }

    override func makePressAnimators(pressed: Bool) -> [UIViewPropertyAnimator] {
        if pressed {
            let scale: CGFloat = reduceMotion ? 1 : 0.9
            return [
                UIViewPropertyAnimator(duration: 0.3, dampingRatio: 0.8) {
                    self.contentView.transform = CGAffineTransform(scaleX: scale, y: scale)
                },
                UIViewPropertyAnimator(duration: 0.25, curve: .easeOut) {
                    self.glowView.alpha = 1
                },
            ]
        }
        return [
            UIViewPropertyAnimator(duration: 0.6, dampingRatio: 0.5) {
                self.contentView.transform = .identity
            },
            UIViewPropertyAnimator(duration: 0.5, curve: .easeInOut) {
                self.glowView.alpha = 0
            },
        ]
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
