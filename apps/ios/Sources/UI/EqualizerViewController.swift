import UIKit

final class EqualizerViewController: UIViewController {
    private let showsDoneButton: Bool
    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()

    private let enableSwitch = UISwitch()
    private let presetsStack = UIStackView()
    private let curveView = EqCurveView()
    private let preampSlider = UISlider()
    private let preampValueLabel = UILabel()
    private var bandSliders: [UISlider] = []
    private var bandValueLabels: [UILabel] = []
    private let deletePresetButton = UIButton(type: .system)

    private var observerToken: UUID?

    init(showsDoneButton: Bool = false) {
        self.showsDoneButton = showsDoneButton
        super.init(nibName: nil, bundle: nil)
        title = "Equalizer"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = ThemePalette(state: PlayerStore.shared.state).bgWindow

        if showsDoneButton {
            navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(dismissSelf))
        }

        buildLayout()
        applyEqState()

        observerToken = PlayerStore.shared.addObserver { [weak self] changes in
            if changes.intersects([.eq, .theme]) {
                self?.applyEqState()
            }
        }
    }

    deinit {
        if let token = observerToken {
            PlayerStore.shared.removeObserver(token)
        }
    }

    @objc private func dismissSelf() {
        dismiss(animated: true)
    }

    private func buildLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: 96, right: 0)
        view.addSubview(scrollView)

        contentStack.axis = .vertical
        contentStack.spacing = 16
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            contentStack.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 16),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -16),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -16),
            contentStack.widthAnchor.constraint(equalTo: scrollView.widthAnchor, constant: -32),
        ])

        // Enable switch row
        let enableLabel = UILabel()
        enableLabel.text = "10-Band Equalizer"
        enableLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        enableSwitch.addTarget(self, action: #selector(toggleEqEnabled), for: .valueChanged)
        let enableRow = UIStackView(arrangedSubviews: [enableLabel, UIView(), enableSwitch])
        enableRow.axis = .horizontal
        enableRow.alignment = .center
        contentStack.addArrangedSubview(enableRow)

        // Horizontal preset chips
        let presetsScroll = UIScrollView()
        presetsScroll.showsHorizontalScrollIndicator = false
        presetsStack.axis = .horizontal
        presetsStack.spacing = 8
        presetsStack.translatesAutoresizingMaskIntoConstraints = false
        presetsScroll.addSubview(presetsStack)
        NSLayoutConstraint.activate([
            presetsScroll.heightAnchor.constraint(equalToConstant: 36),
            presetsStack.topAnchor.constraint(equalTo: presetsScroll.topAnchor),
            presetsStack.bottomAnchor.constraint(equalTo: presetsScroll.bottomAnchor),
            presetsStack.leadingAnchor.constraint(equalTo: presetsScroll.leadingAnchor),
            presetsStack.trailingAnchor.constraint(equalTo: presetsScroll.trailingAnchor),
            presetsStack.heightAnchor.constraint(equalTo: presetsScroll.heightAnchor),
        ])
        contentStack.addArrangedSubview(presetsScroll)

        // Frequency response curve
        curveView.layer.cornerRadius = 14
        curveView.layer.cornerCurve = .continuous
        curveView.clipsToBounds = true
        curveView.heightAnchor.constraint(equalToConstant: 110).isActive = true
        contentStack.addArrangedSubview(curveView)

        // Preamp slider
        let preampTitle = UILabel()
        preampTitle.text = "Preamp"
        preampTitle.font = .systemFont(ofSize: 14, weight: .semibold)
        preampValueLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let preampHeader = UIStackView(arrangedSubviews: [preampTitle, UIView(), preampValueLabel])
        preampSlider.minimumValue = -12
        preampSlider.maximumValue = 12
        preampSlider.addTarget(self, action: #selector(preampChanged), for: .valueChanged)
        let preampBox = UIStackView(arrangedSubviews: [preampHeader, preampSlider])
        preampBox.axis = .vertical
        preampBox.spacing = 4
        contentStack.addArrangedSubview(preampBox)

        // 10 frequency band sliders
        let eq = PlayerStore.shared.eqState
        let bandContainer = UIStackView()
        bandContainer.axis = .vertical
        bandContainer.spacing = 10

        for idx in 0..<min(eq.frequencies.count, eq.gains.count) {
            let hz = eq.frequencies[idx]
            let freqLabel = UILabel()
            freqLabel.text = hz >= 1000 ? String(format: "%.0fk", hz / 1000) : String(format: "%.0fHz", hz)
            freqLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            freqLabel.widthAnchor.constraint(equalToConstant: 46).isActive = true

            let slider = UISlider()
            slider.minimumValue = -12
            slider.maximumValue = 12
            slider.tag = idx
            slider.addTarget(self, action: #selector(bandSliderChanged(_:)), for: .valueChanged)

            let valueLabel = UILabel()
            valueLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            valueLabel.textAlignment = .right
            valueLabel.widthAnchor.constraint(equalToConstant: 44).isActive = true

            bandSliders.append(slider)
            bandValueLabels.append(valueLabel)

            let row = UIStackView(arrangedSubviews: [freqLabel, slider, valueLabel])
            row.axis = .horizontal
            row.spacing = 10
            row.alignment = .center
            bandContainer.addArrangedSubview(row)
        }
        contentStack.addArrangedSubview(bandContainer)

        // Action buttons
        var resetCfg = UIButton.Configuration.tinted()
        resetCfg.title = "Reset"
        let resetBtn = UIButton(configuration: resetCfg, primaryAction: UIAction { _ in
            PlayerStore.shared.resetEqToActive()
        })

        var saveCfg = UIButton.Configuration.filled()
        saveCfg.title = "Save Preset"
        let saveBtn = UIButton(configuration: saveCfg, primaryAction: UIAction { [weak self] _ in
            self?.promptSaveCustomPreset()
        })

        var delCfg = UIButton.Configuration.tinted()
        delCfg.title = "Delete"
        delCfg.baseForegroundColor = .systemRed
        deletePresetButton.configuration = delCfg
        deletePresetButton.addAction(UIAction { _ in
            PlayerStore.shared.deleteCustomEqProfile(name: PlayerStore.shared.eqState.activeName)
        }, for: .touchUpInside)

        let actionsRow = UIStackView(arrangedSubviews: [resetBtn, saveBtn, deletePresetButton])
        actionsRow.axis = .horizontal
        actionsRow.spacing = 10
        actionsRow.distribution = .fillEqually
        contentStack.addArrangedSubview(actionsRow)
    }

    private func applyEqState() {
        let eq = PlayerStore.shared.eqState
        let palette = ThemePalette(state: PlayerStore.shared.state)
        view.backgroundColor = palette.bgWindow

        enableSwitch.isOn = !eq.bypassed
        preampSlider.isEnabled = !eq.bypassed
        if !preampSlider.isTracking {
            preampSlider.value = eq.preampDb
        }
        preampValueLabel.text = String(format: "%+.1f dB", eq.preampDb)
        preampValueLabel.textColor = palette.textSecondary

        for idx in 0..<min(bandSliders.count, eq.gains.count) {
            let slider = bandSliders[idx]
            slider.isEnabled = !eq.bypassed
            if !slider.isTracking {
                slider.value = eq.gains[idx]
            }
            bandValueLabels[idx].text = String(format: "%+.1f", eq.gains[idx])
            bandValueLabels[idx].textColor = palette.textMuted
        }

        curveView.backgroundColor = palette.bgPanel
        curveView.accentColor = palette.accent
        curveView.gridColor = palette.borderGlass
        curveView.curveDb = eq.curveDb
        curveView.alpha = eq.bypassed ? 0.4 : 1.0

        deletePresetButton.isHidden = eq.builtIn

        presetsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for profile in PlayerStore.shared.eqProfiles {
            let selected = profile.name == eq.activeName
            var cfg = selected ? UIButton.Configuration.filled() : UIButton.Configuration.tinted()
            cfg.title = profile.name
            cfg.cornerStyle = .capsule
            cfg.buttonSize = .small
            let btn = UIButton(configuration: cfg, primaryAction: UIAction { _ in
                PlayerStore.shared.selectEqPreset(profile.name)
            })
            presetsStack.addArrangedSubview(btn)
        }
    }

    @objc private func toggleEqEnabled() {
        PlayerStore.shared.setEqBypass(!enableSwitch.isOn)
    }

    @objc private func preampChanged() {
        let snapped = (preampSlider.value * 2).rounded() / 2
        PlayerStore.shared.setEqPreamp(Double(snapped))
    }

    @objc private func bandSliderChanged(_ slider: UISlider) {
        let snapped = (slider.value * 2).rounded() / 2
        PlayerStore.shared.setEqBandGain(index: slider.tag, db: Double(snapped))
    }

    private func promptSaveCustomPreset() {
        let alert = UIAlertController(title: "Save Custom Preset", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "Preset name" }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Save", style: .default) { _ in
            let name = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !name.isEmpty {
                PlayerStore.shared.createCustomEqProfile(name: name)
            }
        })
        present(alert, animated: true)
    }
}

private final class EqCurveView: UIView {
    var curveDb: [Float] = [] { didSet { setNeedsDisplay() } }
    var accentColor: UIColor = ThemePalette.defaultAccent { didSet { setNeedsDisplay() } }
    var gridColor: UIColor = UIColor.white.withAlphaComponent(0.12) { didSet { setNeedsDisplay() } }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), rect.width > 0, rect.height > 0 else { return }
        let midY = rect.height * 0.5

        ctx.setStrokeColor(gridColor.cgColor)
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: 0, y: midY))
        ctx.addLine(to: CGPoint(x: rect.width, y: midY))
        ctx.strokePath()

        guard curveDb.count > 1 else { return }
        let path = UIBezierPath()
        for (i, db) in curveDb.enumerated() {
            let x = rect.width * CGFloat(i) / CGFloat(curveDb.count - 1)
            let clamped = max(-15, min(15, CGFloat(db)))
            let y = midY - (clamped / 15.0) * (rect.height * 0.44)
            if i == 0 {
                path.move(to: CGPoint(x: x, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        accentColor.setStroke()
        path.lineWidth = 2.5
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
    }
}
