import UIKit

/// Reusable, allocation-light `UITableViewCell` for songs across Library, Albums, Artists, Search, and Queue.
final class SongCell: UITableViewCell {
    static let reuseId = "SongCell"

    private let artworkView = ArtworkImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let badgeLabel = UILabel()
    private let durationLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        artworkView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(artworkView)

        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        subtitleLabel.font = .preferredFont(forTextStyle: .caption1)
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        badgeLabel.font = .systemFont(ofSize: 10, weight: .semibold)
        badgeLabel.textAlignment = .center
        badgeLabel.layer.cornerRadius = 6
        badgeLabel.clipsToBounds = true
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        badgeLabel.setContentHuggingPriority(.required, for: .horizontal)

        durationLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        durationLabel.translatesAutoresizingMaskIntoConstraints = false
        durationLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        durationLabel.setContentHuggingPriority(.required, for: .horizontal)

        let subtitleStack = UIStackView(arrangedSubviews: [subtitleLabel, badgeLabel])
        subtitleStack.axis = .horizontal
        subtitleStack.spacing = 6
        subtitleStack.alignment = .center

        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleStack])
        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(textStack)
        contentView.addSubview(durationLabel)

        NSLayoutConstraint.activate([
            artworkView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            artworkView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            artworkView.widthAnchor.constraint(equalToConstant: 46),
            artworkView.heightAnchor.constraint(equalToConstant: 46),

            textStack.leadingAnchor.constraint(equalTo: artworkView.trailingAnchor, constant: 12),
            textStack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: durationLabel.leadingAnchor, constant: -10),

            durationLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            durationLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

            contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 62),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func configure(song: Song, isCurrent: Bool, palette: ThemePalette) {
        artworkView.configure(path: song.artworkPath, cornerRadius: 8, accent: palette.accent)
        titleLabel.text = song.title
        titleLabel.font = isCurrent ? .systemFont(ofSize: 16, weight: .semibold) : .systemFont(ofSize: 16, weight: .regular)
        titleLabel.textColor = isCurrent ? palette.accent : palette.textPrimary

        subtitleLabel.text = song.artist
        subtitleLabel.textColor = palette.textSecondary

        if song.lossless {
            badgeLabel.isHidden = false
            badgeLabel.text = "  \(song.format)  "
            badgeLabel.textColor = palette.accent
            badgeLabel.backgroundColor = palette.accent.withAlphaComponent(0.18)
        } else {
            badgeLabel.isHidden = true
        }

        durationLabel.text = formatDuration(Double(song.durationSecs))
        durationLabel.textColor = palette.textMuted
    }

    func configure(playlistTrack track: PlaylistTrack, isCurrent: Bool, palette: ThemePalette) {
        artworkView.configure(path: track.artworkPath, cornerRadius: 8, accent: palette.accent)
        titleLabel.text = track.title
        titleLabel.font = isCurrent ? .systemFont(ofSize: 16, weight: .semibold) : .systemFont(ofSize: 16, weight: .regular)
        titleLabel.textColor = track.missing ? palette.textMuted : (isCurrent ? palette.accent : palette.textPrimary)

        subtitleLabel.text = track.artist
        subtitleLabel.textColor = palette.textSecondary

        if track.missing {
            badgeLabel.isHidden = false
            badgeLabel.text = "  MISSING  "
            badgeLabel.textColor = .systemOrange
            badgeLabel.backgroundColor = UIColor.systemOrange.withAlphaComponent(0.18)
        } else if track.lossless {
            badgeLabel.isHidden = false
            badgeLabel.text = "  \(track.format)  "
            badgeLabel.textColor = palette.accent
            badgeLabel.backgroundColor = palette.accent.withAlphaComponent(0.18)
        } else {
            badgeLabel.isHidden = true
        }

        durationLabel.text = formatDuration(Double(track.durationSecs))
        durationLabel.textColor = palette.textMuted
    }
}
