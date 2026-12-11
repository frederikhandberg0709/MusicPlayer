import UIKit
import UniformTypeIdentifiers

final class SettingsViewController: UITableViewController, UIDocumentPickerDelegate {
    private enum Section: Int, CaseIterable {
        case library
        case folders
        case audio
        case appearance
    }

    private var observerToken: UUID?

    init() {
        super.init(style: .insetGrouped)
        title = "Settings"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = .clear
        tableView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: 84, right: 0)
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "Cell")
        tableView.register(SliderCell.self, forCellReuseIdentifier: SliderCell.reuseId)

        observerToken = PlayerStore.shared.addObserver { [weak self] changes in
            if changes.intersects([.library, .eq, .theme]) {
                self?.tableView.reloadData()
            }
        }
    }

    deinit {
        if let token = observerToken {
            PlayerStore.shared.removeObserver(token)
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section)! {
        case .library: return "Library & Files"
        case .folders: return PlayerStore.shared.watchedFolders.isEmpty ? nil : "Watched Folders"
        case .audio: return "Audio DSP"
        case .appearance: return "Appearance"
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section)! {
        case .library: return 5
        case .folders: return PlayerStore.shared.watchedFolders.count
        case .audio: return 1
        case .appearance: return 3
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let state = PlayerStore.shared.state
        switch Section(rawValue: indexPath.section)! {
        case .library:
            let cell = tableView.dequeueReusableCell(withIdentifier: "Cell", for: indexPath)
            var cfg = cell.defaultContentConfiguration()
            cell.accessoryType = .none
            switch indexPath.row {
            case 0:
                cfg.text = "Tracks"
                cfg.secondaryText = "\(state.libraryTrackCount)"
            case 1:
                cfg.text = "Albums"
                cfg.secondaryText = "\(state.libraryAlbumCount)"
            case 2:
                cfg.text = "Artists"
                cfg.secondaryText = "\(state.libraryArtistCount)"
            case 3:
                cfg.text = "Add Music Folder"
                cfg.image = UIImage(systemName: "folder.badge.plus")
            default:
                cfg.text = state.libraryScanning ? "Scanning…" : "Rescan Library"
                cfg.image = UIImage(systemName: "arrow.clockwise")
            }
            cell.contentConfiguration = cfg
            return cell

        case .folders:
            let cell = tableView.dequeueReusableCell(withIdentifier: "Cell", for: indexPath)
            var cfg = cell.defaultContentConfiguration()
            let folder = PlayerStore.shared.watchedFolders[indexPath.row]
            cfg.text = (folder as NSString).lastPathComponent
            cfg.image = UIImage(systemName: "folder")
            cell.contentConfiguration = cfg
            cell.accessoryType = .none
            return cell

        case .audio:
            let cell = tableView.dequeueReusableCell(withIdentifier: "Cell", for: indexPath)
            var cfg = cell.defaultContentConfiguration()
            cfg.text = "10-Band Equalizer"
            cfg.secondaryText = state.eqBypassed ? "Off" : state.activeEqPreset
            cfg.image = UIImage(systemName: "slider.vertical.3")
            cell.contentConfiguration = cfg
            cell.accessoryType = .disclosureIndicator
            return cell

        case .appearance:
            if indexPath.row == 0 {
                let cell = tableView.dequeueReusableCell(withIdentifier: "Cell", for: indexPath)
                var cfg = cell.defaultContentConfiguration()
                cfg.text = "Theme"
                cfg.secondaryText = themeLabel(state.themeMode)
                cfg.image = UIImage(systemName: "paintbrush")
                cell.contentConfiguration = cfg
                cell.accessoryType = .disclosureIndicator
                return cell
            } else if indexPath.row == 1 {
                let cell = tableView.dequeueReusableCell(withIdentifier: SliderCell.reuseId, for: indexPath) as! SliderCell
                cell.configure(title: "Background Blur", value: Float(state.blurStrength)) { val in
                    PlayerStore.shared.applyBlurStrength(Double(val))
                }
                return cell
            } else {
                let cell = tableView.dequeueReusableCell(withIdentifier: SliderCell.reuseId, for: indexPath) as! SliderCell
                cell.configure(title: "Artwork Glow", value: Float(state.glowStrength)) { val in
                    PlayerStore.shared.applyGlowStrength(Double(val))
                }
                return cell
            }
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section)! {
        case .library:
            if indexPath.row == 3 {
                let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
                picker.delegate = self
                present(picker, animated: true)
            } else if indexPath.row == 4 {
                PlayerStore.shared.rescanLibrary()
            }
        case .audio:
            navigationController?.pushViewController(EqualizerViewController(), animated: true)
        case .appearance:
            if indexPath.row == 0 {
                presentThemePicker()
            }
        case .folders:
            break
        }
    }

    override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        Section(rawValue: indexPath.section) == .folders
    }

    override func tableView(
        _ tableView: UITableView,
        commit editingStyle: UITableViewCell.EditingStyle,
        forRowAt indexPath: IndexPath
    ) {
        if Section(rawValue: indexPath.section) == .folders && editingStyle == .delete {
            PlayerStore.shared.removeMusicFolder(PlayerStore.shared.watchedFolders[indexPath.row])
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let path = BookmarkManager.shared.retainAccess(to: url, persistBookmark: true)
        PlayerStore.shared.addMusicFolder(path)
    }

    private func presentThemePicker() {
        let sheet = UIAlertController(title: "Theme", message: nil, preferredStyle: .actionSheet)
        for mode in [ThemeMode.dark, .light, .oledBlack] {
            sheet.addAction(UIAlertAction(title: themeLabel(mode), style: .default) { _ in
                PlayerStore.shared.applyThemeMode(mode)
            })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(sheet, animated: true)
    }

    private func themeLabel(_ mode: ThemeMode) -> String {
        switch mode {
        case .dark: return "Dark"
        case .light: return "Light"
        case .oledBlack: return "OLED Black"
        }
    }
}

private final class SliderCell: UITableViewCell {
    static let reuseId = "SliderCell"

    private let titleLabel = UILabel()
    private let valueLabel = UILabel()
    private let slider = UISlider()
    private var onChanged: ((Float) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none

        titleLabel.font = .preferredFont(forTextStyle: .body)
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        valueLabel.textColor = .secondaryLabel

        slider.minimumValue = 0
        slider.maximumValue = 1
        slider.addTarget(self, action: #selector(handleValueChanged), for: .valueChanged)

        let header = UIStackView(arrangedSubviews: [titleLabel, UIView(), valueLabel])
        let stack = UIStackView(arrangedSubviews: [header, slider])
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func configure(title: String, value: Float, onChanged: @escaping (Float) -> Void) {
        self.onChanged = onChanged
        titleLabel.text = title
        valueLabel.text = "\(Int((value * 100).rounded()))%"
        if !slider.isTracking {
            slider.value = value
        }
    }

    @objc private func handleValueChanged() {
        valueLabel.text = "\(Int((slider.value * 100).rounded()))%"
        onChanged?(slider.value)
    }
}
