import UIKit

final class SearchViewController: UITableViewController, UISearchResultsUpdating {
    private let searchController = UISearchController(searchResultsController: nil)
    private var losslessOnly = false
    private var result = SearchResponse(elapsedMs: 0, totalSongs: 0, songs: [], playlists: [], artists: [], albums: [])
    private var observerToken: UUID?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Search"
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: 84, right: 0)
        tableView.register(SongCell.self, forCellReuseIdentifier: SongCell.reuseId)
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "MetaCell")

        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = "Songs, albums, artists, playlists"
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false

        updateFilterButton()
        runSearch()

        observerToken = PlayerStore.shared.addObserver { [weak self] changes in
            if changes.intersects([.library, .playlists, .track, .theme]) {
                self?.runSearch()
            }
        }
    }

    deinit {
        if let token = observerToken {
            PlayerStore.shared.removeObserver(token)
        }
    }

    private func updateFilterButton() {
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: losslessOnly ? "Lossless ✓" : "Lossless",
            style: losslessOnly ? .done : .plain,
            target: self,
            action: #selector(toggleLossless)
        )
    }

    @objc private func toggleLossless() {
        losslessOnly.toggle()
        updateFilterButton()
        runSearch()
    }

    func updateSearchResults(for searchController: UISearchController) {
        runSearch()
    }

    private func runSearch() {
        let query = searchController.searchBar.text ?? ""
        result = PlayerStore.shared.search(query: query, losslessOnly: losslessOnly)
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 4 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 0: return result.songs.isEmpty ? nil : "Songs (\(result.totalSongs))"
        case 1: return result.albums.isEmpty ? nil : "Albums"
        case 2: return result.artists.isEmpty ? nil : "Artists"
        case 3: return result.playlists.isEmpty ? nil : "Playlists"
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: return result.songs.count
        case 1: return result.albums.count
        case 2: return result.artists.count
        case 3: return result.playlists.count
        default: return 0
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let palette = ThemePalette(state: PlayerStore.shared.state)
        if indexPath.section == 0 {
            let cell = tableView.dequeueReusableCell(withIdentifier: SongCell.reuseId, for: indexPath) as! SongCell
            let song = result.songs[indexPath.row]
            cell.configure(song: song, isCurrent: song.id == PlayerStore.shared.state.currentTrackId, palette: palette)
            return cell
        }

        let cell = tableView.dequeueReusableCell(withIdentifier: "MetaCell", for: indexPath)
        var config = cell.defaultContentConfiguration()
        switch indexPath.section {
        case 1:
            let album = result.albums[indexPath.row]
            config.text = album.album
            config.secondaryText = album.artist
            config.image = UIImage(systemName: "square.stack")
        case 2:
            let artist = result.artists[indexPath.row]
            config.text = artist.artist
            config.secondaryText = "\(artist.trackCount) songs"
            config.image = UIImage(systemName: "person.wave.2")
        default:
            let pl = result.playlists[indexPath.row]
            config.text = pl.name
            config.secondaryText = "\(pl.trackCount) songs"
            config.image = UIImage(systemName: "music.note.list")
        }
        config.imageProperties.tintColor = palette.accent
        config.textProperties.color = palette.textPrimary
        config.secondaryTextProperties.color = palette.textSecondary
        cell.contentConfiguration = config
        cell.backgroundColor = .clear
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch indexPath.section {
        case 0:
            PlayerStore.shared.playTrackList(result.songs.map(\.id), startIndex: indexPath.row)
        case 1:
            let album = result.albums[indexPath.row]
            navigationController?.pushViewController(
                TrackListDetailViewController(title: album.album, artistFilter: album.artist, albumFilter: album.album),
                animated: true
            )
        case 2:
            let artist = result.artists[indexPath.row]
            navigationController?.pushViewController(
                TrackListDetailViewController(title: artist.artist, artistFilter: artist.artist, albumFilter: ""),
                animated: true
            )
        case 3:
            let pl = result.playlists[indexPath.row]
            PlayerStore.shared.playPlaylist(pl.id, startIndex: 0, shuffled: false)
        default:
            break
        }
    }

    override func tableView(
        _ tableView: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard indexPath.section == 0 else { return nil }
        let song = result.songs[indexPath.row]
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
