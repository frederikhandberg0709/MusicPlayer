import UIKit

final class PlaylistsViewController: UITableViewController {
    private var observerToken: UUID?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Playlists"
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: 84, right: 0)
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "PlaylistCell")

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "plus.circle.fill"),
            primaryAction: UIAction { [weak self] _ in self?.promptCreatePlaylist() }
        )

        observerToken = PlayerStore.shared.addObserver { [weak self] changes in
            if changes.intersects([.playlists, .theme]) {
                self?.tableView.reloadData()
            }
        }
    }

    deinit {
        if let token = observerToken {
            PlayerStore.shared.removeObserver(token)
        }
    }

    private func promptCreatePlaylist() {
        let alert = UIAlertController(title: "New Playlist", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "Playlist name" }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Create", style: .default) { _ in
            let name = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !name.isEmpty {
                _ = PlayerStore.shared.createPlaylist(name: name)
            }
        })
        present(alert, animated: true)
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        PlayerStore.shared.playlists.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "PlaylistCell", for: indexPath)
        let playlist = PlayerStore.shared.playlists[indexPath.row]
        let palette = ThemePalette(state: PlayerStore.shared.state)

        var config = cell.defaultContentConfiguration()
        config.text = playlist.name
        config.secondaryText = "\(playlist.trackCount) songs • \(formatDuration(Double(playlist.totalDurationSecs)))"
        config.image = UIImage(systemName: "music.note.list")
        config.imageProperties.tintColor = palette.accent
        config.textProperties.color = palette.textPrimary
        config.secondaryTextProperties.color = palette.textSecondary
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        cell.backgroundColor = .clear
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let playlist = PlayerStore.shared.playlists[indexPath.row]
        navigationController?.pushViewController(PlaylistDetailViewController(playlist: playlist), animated: true)
    }

    override func tableView(
        _ tableView: UITableView,
        commit editingStyle: UITableViewCell.EditingStyle,
        forRowAt indexPath: IndexPath
    ) {
        if editingStyle == .delete {
            let playlist = PlayerStore.shared.playlists[indexPath.row]
            PlayerStore.shared.deletePlaylist(id: playlist.id)
        }
    }
}

final class PlaylistDetailViewController: UITableViewController {
    private let playlist: PlaylistSummary
    private var tracks: [PlaylistTrack] = []
    private var observerToken: UUID?

    init(playlist: PlaylistSummary) {
        self.playlist = playlist
        super.init(style: .plain)
        self.title = playlist.name
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: 84, right: 0)
        tableView.register(SongCell.self, forCellReuseIdentifier: SongCell.reuseId)

        let playItem = UIBarButtonItem(image: UIImage(systemName: "play.fill"), primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            PlayerStore.shared.playPlaylist(self.playlist.id, startIndex: 0, shuffled: false)
        })
        let shuffleItem = UIBarButtonItem(image: UIImage(systemName: "shuffle"), primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            PlayerStore.shared.playPlaylist(self.playlist.id, startIndex: nil, shuffled: true)
        })
        navigationItem.rightBarButtonItems = [editButtonItem, shuffleItem, playItem]

        reloadTracks()
        observerToken = PlayerStore.shared.addObserver { [weak self] changes in
            if changes.intersects([.playlists, .library, .track, .theme]) {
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
        tracks = PlayerStore.shared.playlistTracks(playlist.id)
        tableView.reloadData()
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        tracks.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: SongCell.reuseId, for: indexPath) as! SongCell
        let track = tracks[indexPath.row]
        cell.configure(
            playlistTrack: track,
            isCurrent: !track.id.isEmpty && track.id == PlayerStore.shared.state.currentTrackId,
            palette: ThemePalette(state: PlayerStore.shared.state)
        )
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let track = tracks[indexPath.row]
        guard !track.missing else { return }
        PlayerStore.shared.playPlaylist(playlist.id, startIndex: Int(track.index), shuffled: false)
    }

    override func tableView(
        _ tableView: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard !tableView.isEditing else { return nil }
        let track = tracks[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            var children: [UIMenuElement] = []
            if !track.missing, !track.id.isEmpty {
                children.append(UIMenu(options: .displayInline, children: [
                    UIAction(title: "Play Next", image: UIImage(systemName: "text.insert")) { _ in
                        PlayerStore.shared.playNext(track.id)
                    },
                    UIAction(title: "Add to Queue", image: UIImage(systemName: "text.append")) { _ in
                        PlayerStore.shared.addToQueue(track.id)
                    },
                ]))
            }
            children.append(UIAction(title: "Get Info", image: UIImage(systemName: "info.circle")) { _ in
                self?.presentSongInfo(SongInfo(playlistTrack: track))
            })
            children.append(UIAction.showInFiles(SongInfo(playlistTrack: track), from: self))
            return UIMenu(title: track.title, children: children)
        }
    }

    override func tableView(
        _ tableView: UITableView,
        commit editingStyle: UITableViewCell.EditingStyle,
        forRowAt indexPath: IndexPath
    ) {
        if editingStyle == .delete {
            PlayerStore.shared.removeTrackFromPlaylist(playlistId: playlist.id, index: indexPath.row)
        }
    }

    override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
        true
    }

    override func tableView(_ tableView: UITableView, moveRowAt sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
        PlayerStore.shared.reorderPlaylistTrack(
            playlistId: playlist.id,
            from: sourceIndexPath.row,
            to: destinationIndexPath.row
        )
    }
}
