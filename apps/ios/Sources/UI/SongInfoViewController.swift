import AVFoundation
import UIKit

/// Everything the "Get Info" sheet can show, built from either a library `Song` or a `PlaylistTrack`.
struct SongInfo {
    let title: String
    let artist: String
    let album: String
    let durationSecs: UInt64
    let format: String
    let lossless: Bool
    let path: String
    let artworkPath: String?
    let trackNumber: UInt32?
    let year: UInt32?
    let missing: Bool

    init(song: Song) {
        title = song.title
        artist = song.artist
        album = song.album
        durationSecs = song.durationSecs
        format = song.format
        lossless = song.lossless
        path = song.absolutePath
        artworkPath = song.artworkPath
        trackNumber = song.trackNumber
        year = song.year
        missing = false
    }

    init(playlistTrack track: PlaylistTrack) {
        title = track.title
        artist = track.artist
        album = track.album
        durationSecs = track.durationSecs
        format = track.format
        lossless = track.lossless
        path = track.absolutePath
        artworkPath = track.artworkPath
        trackNumber = nil
        year = nil
        missing = track.missing
    }
}

extension UIViewController {
    /// Presents the "Get Info" sheet for a song. The file's audio properties are read first
    /// (a quick local read) so the sheet opens complete and never reloads mid-animation.
    func presentSongInfo(_ info: SongInfo) {
        Task { @MainActor [weak self] in
            let audio = info.missing ? nil : await AudioFileProperties.load(path: info.path)
            guard let self, self.presentedViewController == nil else { return }
            let nav = UINavigationController(rootViewController: SongInfoViewController(info: info, audio: audio))
            if let sheet = nav.sheetPresentationController {
                sheet.detents = [.medium(), .large()]
                sheet.prefersGrabberVisible = true
            }
            self.present(nav, animated: true)
        }
    }

    /// Opens the Files app at the folder containing `path`.
    func showInFiles(path: String) {
        let folder = URL(fileURLWithPath: path).deletingLastPathComponent()
        // The Files app handles `shareddocuments://<path>`; reuse the file URL's
        // percent-encoding by swapping the scheme.
        let encoded = folder.absoluteString
        guard encoded.hasPrefix("file://"),
              let url = URL(string: "shareddocuments://" + encoded.dropFirst("file://".count))
        else { return }
        UIApplication.shared.open(url) { [weak self] opened in
            guard !opened, let self else { return }
            let alert = UIAlertController(
                title: "Couldn't Open Files",
                message: "The Files app couldn't show the folder for this song.",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            self.present(alert, animated: true)
        }
    }
}

extension UIAction {
    /// "Show in Files" song menu action — the iOS counterpart of the desktop app's
    /// "Reveal in Finder". Disabled when the file is missing.
    static func showInFiles(_ info: SongInfo, from presenter: UIViewController?) -> UIAction {
        let action = UIAction(title: "Show in Files", image: UIImage(systemName: "folder")) { [weak presenter] _ in
            presenter?.showInFiles(path: info.path)
        }
        if info.missing || info.path.isEmpty {
            action.attributes = .disabled
        }
        return action
    }
}

/// Read-only sheet listing a song's tags and file / audio properties.
///
/// Built as a static scroll view rather than a table: the content is short and fixed, and a
/// self-sizing table re-measures and moves rows inside the sheet's present / detent animations,
/// which made rows slide in from wrong positions or show up blank.
final class SongInfoViewController: UIViewController {
    private struct Row {
        let label: String
        let value: String
        var multiline = false
    }

    private struct Section {
        let title: String
        var rows: [Row]
    }

    private let info: SongInfo
    private let sections: [Section]
    private let palette = ThemePalette(state: PlayerStore.shared.state)
    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()

    init(info: SongInfo, audio: AudioFileProperties?) {
        self.info = info
        self.sections = Self.makeSections(info: info, audio: audio)
        super.init(nibName: nil, bundle: nil)
        title = "Info"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = palette.userInterfaceStyle
        navigationController?.overrideUserInterfaceStyle = palette.userInterfaceStyle
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .done,
            primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
        )
        view.backgroundColor = .systemGroupedBackground

        scrollView.alwaysBounceVertical = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        contentStack.axis = .vertical
        contentStack.spacing = 0
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 8),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -16),
        ])

        contentStack.addArrangedSubview(makeHeader(palette: palette))
        contentStack.setCustomSpacing(20, after: contentStack.arrangedSubviews.last!)
        for section in sections {
            let title = makeSectionTitle(section.title)
            contentStack.addArrangedSubview(title)
            contentStack.setCustomSpacing(6, after: title)
            let card = makeCard(rows: section.rows)
            contentStack.addArrangedSubview(card)
            contentStack.setCustomSpacing(24, after: card)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // Settle the final layout before the presentation animation starts, so nothing
        // inside the sheet animates from a zero frame.
        UIView.performWithoutAnimation { view.layoutIfNeeded() }
    }

    // MARK: Content

    private static func makeSections(info: SongInfo, audio: AudioFileProperties?) -> [Section] {
        var details: [Row] = [
            Row(label: "Title", value: info.title),
            Row(label: "Artist", value: info.artist),
            Row(label: "Album", value: info.album),
        ]
        if let track = info.trackNumber, track > 0 { details.append(Row(label: "Track", value: "\(track)")) }
        if let year = info.year, year > 0 { details.append(Row(label: "Year", value: "\(year)")) }
        details.append(Row(label: "Duration", value: formatDuration(Double(info.durationSecs))))

        var file: [Row] = [
            Row(label: "Format", value: info.format.isEmpty ? "Unknown" : info.format),
            Row(label: "Quality", value: info.lossless ? "Lossless" : "Lossy"),
        ]
        if let audio {
            if let rate = audio.sampleRate { file.append(Row(label: "Sample Rate", value: formatSampleRate(rate))) }
            if let bits = audio.bitDepth { file.append(Row(label: "Bit Depth", value: "\(bits)-bit")) }
            if let channels = audio.channels { file.append(Row(label: "Channels", value: formatChannels(channels))) }
            if let bitrate = audio.bitrate(durationSecs: info.durationSecs) {
                file.append(Row(label: "Bitrate", value: "\(Int((bitrate / 1000).rounded())) kbps"))
            }
            if let size = audio.fileSize {
                file.append(Row(label: "File Size", value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file)))
            }
        }
        if info.missing { file.append(Row(label: "Status", value: "File missing")) }
        file.append(Row(label: "Location", value: info.path, multiline: true))

        return [Section(title: "Details", rows: details), Section(title: "File", rows: file)]
    }

    private func makeHeader(palette: ThemePalette) -> UIView {
        let artwork = ArtworkImageView()
        artwork.configure(path: info.artworkPath, cornerRadius: 12, accent: palette.accent)
        artwork.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            artwork.widthAnchor.constraint(equalToConstant: 120),
            artwork.heightAnchor.constraint(equalToConstant: 120),
        ])

        let titleLabel = UILabel()
        titleLabel.text = info.title
        titleLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        titleLabel.textColor = palette.textPrimary
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 2

        let artistLabel = UILabel()
        artistLabel.text = info.artist
        artistLabel.font = .preferredFont(forTextStyle: .subheadline)
        artistLabel.textColor = palette.textSecondary
        artistLabel.textAlignment = .center

        let stack = UIStackView(arrangedSubviews: [artwork, titleLabel, artistLabel])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 6
        stack.setCustomSpacing(14, after: artwork)
        return stack
    }

    private func makeSectionTitle(_ text: String) -> UIView {
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = palette.textSecondary
        let container = UIView()
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: container.topAnchor),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
        ])
        return container
    }

    /// Inset-grouped style card: rounded background, rows separated by inset hairlines.
    private func makeCard(rows: [Row]) -> UIView {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.backgroundColor = .secondarySystemGroupedBackground
        stack.layer.cornerRadius = 12
        stack.layer.cornerCurve = .continuous
        stack.clipsToBounds = true

        for (index, row) in rows.enumerated() {
            if index > 0 {
                let separator = UIView()
                separator.backgroundColor = .separator
                separator.translatesAutoresizingMaskIntoConstraints = false
                let holder = UIView()
                holder.addSubview(separator)
                NSLayoutConstraint.activate([
                    holder.heightAnchor.constraint(equalToConstant: 1 / max(traitCollection.displayScale, 1)),
                    separator.topAnchor.constraint(equalTo: holder.topAnchor),
                    separator.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
                    separator.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 16),
                    separator.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
                ])
                stack.addArrangedSubview(holder)
            }
            stack.addArrangedSubview(InfoRowView(label: row.label, value: row.value, multiline: row.multiline, palette: palette))
        }
        return stack
    }

    private static func formatSampleRate(_ hz: Double) -> String {
        let khz = hz / 1000
        return khz.rounded() == khz ? "\(Int(khz)) kHz" : String(format: "%.1f kHz", khz)
    }

    private static func formatChannels(_ count: Int) -> String {
        switch count {
        case 1: return "Mono"
        case 2: return "Stereo"
        default: return "\(count) channels"
        }
    }
}

/// One "label … value" row; long-press offers Copy for the value.
///
/// Text uses the app palette's fixed colors rather than `.label` / `.secondaryLabel`: on the
/// glass sheet the system colors are re-resolved as the sheet moves between its glass
/// (medium) and opaque (large) states, which made grey text visibly change intensity.
private final class InfoRowView: UIView, UIContextMenuInteractionDelegate {
    private let value: String

    init(label: String, value: String, multiline: Bool, palette: ThemePalette) {
        self.value = value
        super.init(frame: .zero)

        let titleLabel = UILabel()
        titleLabel.text = label
        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.textColor = palette.textPrimary
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let valueLabel = UILabel()
        valueLabel.text = value
        valueLabel.font = .preferredFont(forTextStyle: .body)
        valueLabel.textColor = palette.textSecondary

        let stack = UIStackView(arrangedSubviews: [titleLabel, valueLabel])
        if multiline {
            // Paths are long: label on top, full value wrapped underneath.
            stack.axis = .vertical
            stack.alignment = .leading
            stack.spacing = 4
            valueLabel.font = .preferredFont(forTextStyle: .subheadline)
            valueLabel.numberOfLines = 0
            valueLabel.lineBreakMode = .byCharWrapping
        } else {
            stack.axis = .horizontal
            stack.alignment = .firstBaseline
            stack.spacing = 16
            valueLabel.textAlignment = .right
            valueLabel.lineBreakMode = .byTruncatingTail
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 11),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -11),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])

        addInteraction(UIContextMenuInteraction(delegate: self))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        let value = value
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(children: [
                UIAction(title: "Copy", image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = value
                },
            ])
        }
    }
}

/// Technical properties read straight from the audio file with AVFoundation.
struct AudioFileProperties {
    var sampleRate: Double?
    var bitDepth: Int?
    var channels: Int?
    var estimatedDataRate: Float?
    var fileSize: Int64?

    /// Container-reported bitrate, falling back to the file's average (size / duration).
    func bitrate(durationSecs: UInt64) -> Double? {
        if let rate = estimatedDataRate, rate > 0 { return Double(rate) }
        if let size = fileSize, durationSecs > 0 { return Double(size) * 8 / Double(durationSecs) }
        return nil
    }

    static func load(path: String) async -> AudioFileProperties {
        var props = AudioFileProperties()
        let url = URL(fileURLWithPath: path)
        if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
           let size = attrs[.size] as? NSNumber {
            props.fileSize = size.int64Value
        }

        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let loaded = try? await track.load(.formatDescriptions, .estimatedDataRate)
        else { return props }

        props.estimatedDataRate = loaded.1
        if let desc = loaded.0.first,
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
            if asbd.mSampleRate > 0 { props.sampleRate = asbd.mSampleRate }
            if asbd.mChannelsPerFrame > 0 { props.channels = Int(asbd.mChannelsPerFrame) }
            props.bitDepth = bitDepth(from: asbd)
        }
        return props
    }

    private static func bitDepth(from asbd: AudioStreamBasicDescription) -> Int? {
        if asbd.mBitsPerChannel > 0 { return Int(asbd.mBitsPerChannel) }
        // FLAC and ALAC report source bit depth through their format flags instead.
        guard asbd.mFormatID == kAudioFormatFLAC || asbd.mFormatID == kAudioFormatAppleLossless else { return nil }
        switch asbd.mFormatFlags {
        case kAppleLosslessFormatFlag_16BitSourceData: return 16
        case kAppleLosslessFormatFlag_20BitSourceData: return 20
        case kAppleLosslessFormatFlag_24BitSourceData: return 24
        case kAppleLosslessFormatFlag_32BitSourceData: return 32
        default: return nil
        }
    }
}
