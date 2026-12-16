import UIKit
import UniformTypeIdentifiers

final class LibraryViewController: UIViewController {
    private enum Segment: Int {
        case songs = 0
        case albums = 1
        case artists = 2
    }

    private let segmentedControl = UISegmentedControl(items: ["Songs", "Albums", "Artists"])
    /// Pinned bar under the navigation bar holding the segment control and scan banner.
    private let headerBar = UIView()
    private let headerStack = UIStackView()
    private var headerEdgeInteraction: UIInteraction?
    private let scanBanner = UIStackView()
    private let scanSpinner = UIActivityIndicatorView(style: .medium)
    private let scanLabel = UILabel()

    private let songsTableView = UITableView(frame: .zero, style: .plain)
    private let artistsTableView = UITableView(frame: .zero, style: .plain)
    private lazy var albumsCollectionView = UICollectionView(frame: .zero, collectionViewLayout: makeAlbumsLayout())
    private let emptyView = UIStackView()

    private var pickingFolder = true
    private var observerToken: UUID?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Library"
        view.backgroundColor = .clear

        configureNavigationBar()
        configureLayout()
        configureDataViews()

        observerToken = PlayerStore.shared.addObserver { [weak self] changes in
            guard let self else { return }
            if changes.contains(.library) || changes.contains(.theme) {
                self.reloadActiveView()
            } else if changes.contains(.track) {
                self.songsTableView.reloadData()
            }
            if changes.contains(.state) || changes.contains(.library) {
                self.updateScanAndEmptyState()
            }
        }

        reloadActiveView()
        updateScanAndEmptyState()
    }

    deinit {
        if let token = observerToken {
            PlayerStore.shared.removeObserver(token)
        }
    }

    private func configureNavigationBar() {
        let addFolder = UIAction(title: "Add Music Folder", image: UIImage(systemName: "folder.badge.plus")) { [weak self] _ in
            self?.presentPicker(folder: true)
        }
        let openFile = UIAction(title: "Open Audio File", image: UIImage(systemName: "doc.badge.plus")) { [weak self] _ in
            self?.presentPicker(folder: false)
        }
        let rescan = UIAction(title: "Rescan Library", image: UIImage(systemName: "arrow.clockwise")) { _ in
            PlayerStore.shared.rescanLibrary()
        }
        let menu = UIMenu(children: [addFolder, openFile, rescan])
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "plus.circle.fill"),
            menu: menu
        )
    }

    private func configureLayout() {
        segmentedControl.selectedSegmentIndex = 0
        segmentedControl.addTarget(self, action: #selector(segmentChanged), for: .valueChanged)

        scanLabel.font = .preferredFont(forTextStyle: .caption1)
        scanBanner.axis = .horizontal
        scanBanner.spacing = 8
        scanBanner.alignment = .center
        scanBanner.addArrangedSubview(scanSpinner)
        scanBanner.addArrangedSubview(scanLabel)
        scanBanner.isHidden = true

        // Lists run edge-to-edge (under the navigation bar) so the large title collapses to
        // the inline title as they scroll, exactly like a stock UITableViewController.
        for subview in [songsTableView, albumsCollectionView, artistsTableView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            subview.backgroundColor = .clear
            subview.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: 84, right: 0)
            view.addSubview(subview)
            NSLayoutConstraint.activate([
                subview.topAnchor.constraint(equalTo: view.topAnchor),
                subview.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                subview.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                subview.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
        }

        configureEmptyState()

        // The header bar sits directly below the navigation bar and follows it as the title
        // collapses. Its height is fed back as additional safe area so content scrolls under it.
        headerStack.axis = .vertical
        headerStack.spacing = 8
        headerStack.addArrangedSubview(segmentedControl)
        headerStack.addArrangedSubview(scanBanner)
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        headerBar.addSubview(headerStack)
        headerBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerBar)

        if #available(iOS 26.0, *) {
            // Extends the navigation bar's scroll-edge blur down behind the segment control.
            let interaction = UIScrollEdgeElementContainerInteraction()
            interaction.edge = .top
            headerBar.addInteraction(interaction)
            headerEdgeInteraction = interaction
        } else {
            let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
            blur.translatesAutoresizingMaskIntoConstraints = false
            headerBar.insertSubview(blur, at: 0)
            NSLayoutConstraint.activate([
                blur.topAnchor.constraint(equalTo: view.topAnchor),
                blur.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor),
                blur.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor),
                blur.bottomAnchor.constraint(equalTo: headerBar.bottomAnchor),
            ])
        }

        NSLayoutConstraint.activate([
            headerBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            headerBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            headerStack.topAnchor.constraint(equalTo: headerBar.topAnchor, constant: 6),
            headerStack.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 16),
            headerStack.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -16),
            headerStack.bottomAnchor.constraint(equalTo: headerBar.bottomAnchor, constant: -8),
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let height = headerStack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).height + 14
        if abs(additionalSafeAreaInsets.top - height) > 0.5 {
            additionalSafeAreaInsets.top = height
        }
    }

    /// Tells the navigation bar (and the header's edge effect) which list drives the
    /// large-title collapse; only one of the three lists is visible at a time.
    private func updateContentScrollView(_ scrollView: UIScrollView) {
        setContentScrollView(scrollView, for: .top)
        if #available(iOS 26.0, *), let interaction = headerEdgeInteraction as? UIScrollEdgeElementContainerInteraction {
            interaction.scrollView = scrollView
        }
        updateHeaderStretch(for: scrollView)
    }

    private var activeScrollView: UIScrollView {
        switch Segment(rawValue: segmentedControl.selectedSegmentIndex) ?? .songs {
        case .songs: return songsTableView
        case .albums: return albumsCollectionView
        case .artists: return artistsTableView
        }
    }

    /// When the list is pulled down past its top, the navigation bar keeps its height and only
    /// drags the large title along with the content, so the safe area (and the pinned header)
    /// stays put. Shift the header by the same overscroll so the title never slides over it.
    private func updateHeaderStretch(for scrollView: UIScrollView) {
        let overscroll = max(0, -(scrollView.contentOffset.y + scrollView.adjustedContentInset.top))
        headerStack.transform = overscroll > 0 ? CGAffineTransform(translationX: 0, y: overscroll) : .identity
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === activeScrollView else { return }
        updateHeaderStretch(for: scrollView)
    }

    private func configureEmptyState() {
        let icon = UIImageView(image: UIImage(systemName: "music.note"))
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 44, weight: .light)
        icon.tintColor = .secondaryLabel

        let heading = UILabel()
        heading.text = "No Music Yet"
        heading.font = .systemFont(ofSize: 22, weight: .bold)

        let body = UILabel()
        body.text = "Add a local music folder from Files or open an audio track to start listening offline."
        body.font = .preferredFont(forTextStyle: .subheadline)
        body.textColor = .secondaryLabel
        body.textAlignment = .center
        body.numberOfLines = 0

        var folderConfig = UIButton.Configuration.filled()
        folderConfig.title = "Add Folder"
        let folderBtn = UIButton(configuration: folderConfig, primaryAction: UIAction { [weak self] _ in
            self?.presentPicker(folder: true)
        })

        var fileConfig = UIButton.Configuration.tinted()
        fileConfig.title = "Open File"
        let fileBtn = UIButton(configuration: fileConfig, primaryAction: UIAction { [weak self] _ in
            self?.presentPicker(folder: false)
        })

        let buttons = UIStackView(arrangedSubviews: [folderBtn, fileBtn])
        buttons.axis = .horizontal
        buttons.spacing = 12

        emptyView.axis = .vertical
        emptyView.alignment = .center
        emptyView.spacing = 12
        emptyView.translatesAutoresizingMaskIntoConstraints = false
        emptyView.addArrangedSubview(icon)
        emptyView.addArrangedSubview(heading)
        emptyView.addArrangedSubview(body)
        emptyView.addArrangedSubview(buttons)
        view.addSubview(emptyView)

        NSLayoutConstraint.activate([
            emptyView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            emptyView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
            emptyView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),
        ])
    }

    private func configureDataViews() {
        songsTableView.dataSource = self
        songsTableView.delegate = self
        songsTableView.separatorStyle = .none
        songsTableView.register(SongCell.self, forCellReuseIdentifier: SongCell.reuseId)

        artistsTableView.dataSource = self
        artistsTableView.delegate = self
        artistsTableView.separatorStyle = .none
        artistsTableView.register(UITableViewCell.self, forCellReuseIdentifier: "ArtistCell")

        albumsCollectionView.dataSource = self
        albumsCollectionView.delegate = self
        albumsCollectionView.register(AlbumGridCell.self, forCellWithReuseIdentifier: AlbumGridCell.reuseId)
    }

    private func makeAlbumsLayout() -> UICollectionViewLayout {
        let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(0.5), heightDimension: .estimated(215))
        let item = NSCollectionLayoutItem(layoutSize: itemSize)
        let groupSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .estimated(215))
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, repeatingSubitem: item, count: 2)
        group.interItemSpacing = .fixed(14)
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = 16
        section.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 16, bottom: 20, trailing: 16)
        return UICollectionViewCompositionalLayout(section: section)
    }

    @objc private func segmentChanged() {
        reloadActiveView()
        updateScanAndEmptyState()
    }

    private func reloadActiveView() {
        let segment = Segment(rawValue: segmentedControl.selectedSegmentIndex) ?? .songs
        songsTableView.isHidden = segment != .songs
        albumsCollectionView.isHidden = segment != .albums
        artistsTableView.isHidden = segment != .artists

        switch segment {
        case .songs:
            songsTableView.reloadData()
            updateContentScrollView(songsTableView)
        case .albums:
            albumsCollectionView.reloadData()
            updateContentScrollView(albumsCollectionView)
        case .artists:
            artistsTableView.reloadData()
            updateContentScrollView(artistsTableView)
        }
    }

    private func updateScanAndEmptyState() {
        let state = PlayerStore.shared.state
        if state.libraryScanning {
            scanBanner.isHidden = false
            scanSpinner.startAnimating()
            scanLabel.text = state.libraryScanTotal > 0
                ? "Scanning \(state.libraryScanProcessed) / \(state.libraryScanTotal)…"
                : "Scanning library…"
            scanLabel.textColor = ThemePalette(state: state).textSecondary
        } else {
            scanBanner.isHidden = true
            scanSpinner.stopAnimating()
        }

        let isEmpty = PlayerStore.shared.songs.isEmpty && !state.libraryScanning
        emptyView.isHidden = !isEmpty
        if isEmpty {
            songsTableView.isHidden = true
            albumsCollectionView.isHidden = true
            artistsTableView.isHidden = true
        } else {
            let segment = Segment(rawValue: segmentedControl.selectedSegmentIndex) ?? .songs
            songsTableView.isHidden = segment != .songs
            albumsCollectionView.isHidden = segment != .albums
            artistsTableView.isHidden = segment != .artists
        }
    }

    private func presentPicker(folder: Bool) {
        pickingFolder = folder
        let types: [UTType] = folder ? [.folder] : [.audio]
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = self
        present(picker, animated: true)
    }

    fileprivate func presentAddToPlaylistAlert(for song: Song) {
        let playlists = PlayerStore.shared.playlists
        let sheet = UIAlertController(title: "Add \"\(song.title)\"", message: playlists.isEmpty ? "Create a playlist in the Playlists tab first." : nil, preferredStyle: .actionSheet)
        for playlist in playlists {
            sheet.addAction(UIAlertAction(title: playlist.name, style: .default) { _ in
                PlayerStore.shared.addTrack(song.id, toPlaylist: playlist.id)
            })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(sheet, animated: true)
    }
}

extension LibraryViewController: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let path = BookmarkManager.shared.retainAccess(to: url, persistBookmark: pickingFolder)
        if pickingFolder {
            PlayerStore.shared.addMusicFolder(path)
        } else {
            PlayerStore.shared.openFile(path)
        }
    }
}

extension LibraryViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        tableView === songsTableView ? PlayerStore.shared.songs.count : PlayerStore.shared.artists.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let palette = ThemePalette(state: PlayerStore.shared.state)
        if tableView === songsTableView {
            let cell = tableView.dequeueReusableCell(withIdentifier: SongCell.reuseId, for: indexPath) as! SongCell
            let song = PlayerStore.shared.songs[indexPath.row]
            cell.configure(song: song, isCurrent: song.id == PlayerStore.shared.state.currentTrackId, palette: palette)
            return cell
        }

        let cell = tableView.dequeueReusableCell(withIdentifier: "ArtistCell", for: indexPath)
        let artist = PlayerStore.shared.artists[indexPath.row]
        var config = cell.defaultContentConfiguration()
        config.text = artist.artist
        config.secondaryText = "\(artist.albumCount) albums • \(artist.trackCount) songs"
        config.textProperties.color = palette.textPrimary
        config.secondaryTextProperties.color = palette.textSecondary
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        cell.backgroundColor = .clear
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if tableView === songsTableView {
            let ids = PlayerStore.shared.songs.map(\.id)
            PlayerStore.shared.playTrackList(ids, startIndex: indexPath.row)
        } else {
            let artist = PlayerStore.shared.artists[indexPath.row]
            navigationController?.pushViewController(TrackListDetailViewController(title: artist.artist, artistFilter: artist.artist, albumFilter: ""), animated: true)
        }
    }

    func tableView(
        _ tableView: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard tableView === songsTableView else { return nil }
        let song = PlayerStore.shared.songs[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            let playNext = UIAction(title: "Play Next", image: UIImage(systemName: "text.insert")) { _ in
                PlayerStore.shared.playNext(song.id)
            }
            let addToQueue = UIAction(title: "Add to Queue", image: UIImage(systemName: "text.append")) { _ in
                PlayerStore.shared.addToQueue(song.id)
            }
            let addToPlaylist = UIAction(title: "Add to Playlist…", image: UIImage(systemName: "music.note.list")) { _ in
                self?.presentAddToPlaylistAlert(for: song)
            }
            let getInfo = UIAction(title: "Get Info", image: UIImage(systemName: "info.circle")) { _ in
                self?.presentSongInfo(SongInfo(song: song))
            }
            return UIMenu(title: song.title, children: [
                UIMenu(options: .displayInline, children: [playNext, addToQueue, addToPlaylist]),
                getInfo,
                UIAction.showInFiles(SongInfo(song: song), from: self),
            ])
        }
    }
}

extension LibraryViewController: UICollectionViewDataSource, UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        PlayerStore.shared.albums.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: AlbumGridCell.reuseId, for: indexPath) as! AlbumGridCell
        let album = PlayerStore.shared.albums[indexPath.item]
        cell.configure(album: album, palette: ThemePalette(state: PlayerStore.shared.state))
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let album = PlayerStore.shared.albums[indexPath.item]
        navigationController?.pushViewController(
            TrackListDetailViewController(title: album.album, artistFilter: album.artist, albumFilter: album.album),
            animated: true
        )
    }
}

private final class AlbumGridCell: UICollectionViewCell {
    static let reuseId = "AlbumGridCell"

    private let artworkView = ArtworkImageView()
    private let titleLabel = UILabel()
    private let artistLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        artworkView.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        artistLabel.font = .systemFont(ofSize: 12)
        artistLabel.lineBreakMode = .byTruncatingTail
        artistLabel.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(artworkView)
        contentView.addSubview(titleLabel)
        contentView.addSubview(artistLabel)

        NSLayoutConstraint.activate([
            artworkView.topAnchor.constraint(equalTo: contentView.topAnchor),
            artworkView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            artworkView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            artworkView.heightAnchor.constraint(equalTo: artworkView.widthAnchor),

            titleLabel.topAnchor.constraint(equalTo: artworkView.bottomAnchor, constant: 6),
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

            artistLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            artistLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            artistLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            artistLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func configure(album: Album, palette: ThemePalette) {
        artworkView.configure(path: album.artworkPath, cornerRadius: 14, accent: palette.accent)
        titleLabel.text = album.album
        titleLabel.textColor = palette.textPrimary
        artistLabel.text = album.artist
        artistLabel.textColor = palette.textSecondary
    }
}

final class TrackListDetailViewController: UITableViewController {
    private let artistFilter: String
    private let albumFilter: String
    private var tracks: [Song] = []
    private var observerToken: UUID?

    init(title: String, artistFilter: String, albumFilter: String) {
        self.artistFilter = artistFilter
        self.albumFilter = albumFilter
        super.init(style: .plain)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: 84, right: 0)
        tableView.register(SongCell.self, forCellReuseIdentifier: SongCell.reuseId)

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "play.fill"),
            primaryAction: UIAction { [weak self] _ in
                guard let self, !self.tracks.isEmpty else { return }
                PlayerStore.shared.playTrackList(self.tracks.map(\.id), startIndex: 0)
            }
        )

        reloadTracks()
        observerToken = PlayerStore.shared.addObserver { [weak self] changes in
            if changes.intersects([.library, .track, .theme]) {
                self?.reloadTracks()
            }
        }
    }

    deinit {
        if let token = observerToken {
            PlayerStore.shared.removeObserver(token)
        }
    }

    private func reloadTracks() {
        tracks = PlayerStore.shared.songs(artist: artistFilter, album: albumFilter)
        tableView.reloadData()
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        tracks.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: SongCell.reuseId, for: indexPath) as! SongCell
        let song = tracks[indexPath.row]
        cell.configure(song: song, isCurrent: song.id == PlayerStore.shared.state.currentTrackId, palette: ThemePalette(state: PlayerStore.shared.state))
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        PlayerStore.shared.playTrackList(tracks.map(\.id), startIndex: indexPath.row)
    }

    override func tableView(
        _ tableView: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        let song = tracks[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(title: song.title, children: [
                UIMenu(options: .displayInline, children: [
                    UIAction(title: "Play Next", image: UIImage(systemName: "text.insert")) { _ in
                        PlayerStore.shared.playNext(song.id)
                    },
                    UIAction(title: "Add to Queue", image: UIImage(systemName: "text.append")) { _ in
                        PlayerStore.shared.addToQueue(song.id)
                    },
                ]),
                UIAction(title: "Get Info", image: UIImage(systemName: "info.circle")) { _ in
                    self?.presentSongInfo(SongInfo(song: song))
                },
                UIAction.showInFiles(SongInfo(song: song), from: self),
            ])
        }
    }
}
