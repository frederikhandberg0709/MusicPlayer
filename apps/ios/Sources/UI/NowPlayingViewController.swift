import UIKit

final class NowPlayingViewController: UIViewController {
    private let backdropView = AmbientBackdropView()
    private let artworkView = ArtworkImageView()
    private let titleLabel = UILabel()
    private let artistLabel = UILabel()
    private let albumLabel = UILabel()
    private let formatPill = UILabel()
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

    private func buildUI() {
        backdropView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(backdropView)
        NSLayoutConstraint.activate([
            backdropView.topAnchor.constraint(equalTo: view.topAnchor),
            backdropView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            backdropView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backdropView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        let grabber = UIView()
        grabber.backgroundColor = UIColor.white.withAlphaComponent(0.32)
        grabber.layer.cornerRadius = 2.5
        grabber.translatesAutoresizingMaskIntoConstraints = false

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

        let metaStack = UIStackView(arrangedSubviews: [titleLabel, artistLabel, albumLabel, formatPill])
        metaStack.axis = .vertical
        metaStack.alignment = .center
        metaStack.spacing = 5

        let mainStack = UIStackView(arrangedSubviews: [grabber, artworkView, metaStack, scrubberStack, transportRow, utilityRow])
        mainStack.axis = .vertical
        mainStack.alignment = .center
        mainStack.spacing = 22
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(mainStack)

        NSLayoutConstraint.activate([
            grabber.widthAnchor.constraint(equalToConstant: 40),
            grabber.heightAnchor.constraint(equalToConstant: 5),

            artworkView.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.72),
            artworkView.heightAnchor.constraint(equalTo: artworkView.widthAnchor),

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

        artworkView.configure(
            path: state.currentArtworkPath,
            cornerRadius: 20,
            accent: palette.accent,
            glowStrength: state.glowStrength
        )

        titleLabel.text = state.currentTitle
        titleLabel.textColor = palette.textPrimary

        artistLabel.text = state.currentArtist
        artistLabel.textColor = palette.textSecondary

        albumLabel.text = state.currentAlbum
        albumLabel.isHidden = state.currentAlbum.isEmpty
        albumLabel.textColor = palette.textMuted

        if state.currentFormat.isEmpty {
            formatPill.isHidden = true
        } else {
            formatPill.isHidden = false
            let khz = String(format: "%.1f kHz", Double(state.sampleRate) / 1000.0)
            formatPill.text = "   \(state.currentFormat.uppercased()) • \(khz)   "
            formatPill.textColor = palette.textSecondary
            formatPill.backgroundColor = palette.bgPanel
        }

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
