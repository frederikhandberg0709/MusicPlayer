import UIKit

final class QueueViewController: UITableViewController {
    private var observerToken: UUID?

    init() {
        super.init(style: .insetGrouped)
        title = "Queue"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(SongCell.self, forCellReuseIdentifier: SongCell.reuseId)

        let clearItem = UIBarButtonItem(title: "Clear", style: .plain, target: self, action: #selector(clearQueue))
        navigationItem.leftBarButtonItems = [editButtonItem, clearItem]
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(dismissSelf))

        observerToken = PlayerStore.shared.addObserver { [weak self] changes in
            if changes.intersects([.queue, .track, .theme]) {
                self?.tableView.reloadData()
            }
        }
    }

    deinit {
        if let token = observerToken {
            PlayerStore.shared.removeObserver(token)
        }
    }

    @objc private func clearQueue() {
        PlayerStore.shared.clearQueue()
    }

    @objc private func dismissSelf() {
        dismiss(animated: true)
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 3 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        let q = PlayerStore.shared.queue
        switch section {
        case 0: return q.current != nil ? "Now Playing" : nil
        case 1: return q.upNext.isEmpty ? nil : "Up Next"
        case 2: return q.upcoming.isEmpty ? nil : "Upcoming"
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        let q = PlayerStore.shared.queue
        switch section {
        case 0: return q.current != nil ? 1 : 0
        case 1: return q.upNext.count
        case 2: return q.upcoming.count
        default: return 0
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: SongCell.reuseId, for: indexPath) as! SongCell
        let palette = ThemePalette(state: PlayerStore.shared.state)
        let q = PlayerStore.shared.queue

        switch indexPath.section {
        case 0:
            if let current = q.current {
                cell.configure(song: current, isCurrent: true, palette: palette)
            }
        case 1:
            cell.configure(song: q.upNext[indexPath.row], isCurrent: false, palette: palette)
        default:
            cell.configure(song: q.upcoming[indexPath.row], isCurrent: false, palette: palette)
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 1 {
            PlayerStore.shared.playQueueIndex(indexPath.row)
        }
    }

    override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        indexPath.section == 1
    }

    override func tableView(
        _ tableView: UITableView,
        commit editingStyle: UITableViewCell.EditingStyle,
        forRowAt indexPath: IndexPath
    ) {
        if indexPath.section == 1 && editingStyle == .delete {
            PlayerStore.shared.removeFromQueue(index: indexPath.row)
        }
    }

    override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
        indexPath.section == 1
    }

    override func tableView(
        _ tableView: UITableView,
        targetIndexPathForMoveFromRowAt sourceIndexPath: IndexPath,
        toProposedIndexPath proposedDestinationIndexPath: IndexPath
    ) -> IndexPath {
        if proposedDestinationIndexPath.section != 1 {
            return sourceIndexPath
        }
        return proposedDestinationIndexPath
    }

    override func tableView(_ tableView: UITableView, moveRowAt sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
        guard sourceIndexPath.section == 1 && destinationIndexPath.section == 1 else { return }
        PlayerStore.shared.reorderQueue(from: sourceIndexPath.row, to: destinationIndexPath.row)
    }
}
