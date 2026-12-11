import UIKit

/// Visual design tokens matching `docs/DESIGN.md` — Dark, Light, and OLED Black themes
/// with dynamic album-art accents, frosted glass surfaces, blur, and glow.
struct ThemePalette {
    let mode: ThemeMode
    let accent: UIColor
    let accentAlt: UIColor

    static let defaultAccent = UIColor(red: 0x8B / 255.0, green: 0x5C / 255.0, blue: 0xF6 / 255.0, alpha: 1)
    static let defaultAccentAlt = UIColor(red: 0xEC / 255.0, green: 0x48 / 255.0, blue: 0x99 / 255.0, alpha: 1)

    init(state: AppState) {
        self.mode = state.themeMode
        self.accent = UIColor(hex: state.artworkAccent) ?? Self.defaultAccent
        self.accentAlt = UIColor(hex: state.artworkAccentAlt) ?? Self.defaultAccentAlt
    }

    var userInterfaceStyle: UIUserInterfaceStyle {
        mode == .light ? .light : .dark
    }

    var bgWindow: UIColor {
        switch mode {
        case .dark: return UIColor(red: 0.055, green: 0.058, blue: 0.082, alpha: 1)
        case .oledBlack: return .black
        case .light: return UIColor(red: 0.96, green: 0.965, blue: 0.98, alpha: 1)
        }
    }

    var bgPanel: UIColor {
        switch mode {
        case .dark: return UIColor.white.withAlphaComponent(0.07)
        case .oledBlack: return UIColor.white.withAlphaComponent(0.06)
        case .light: return UIColor.white.withAlphaComponent(0.78)
        }
    }

    var borderGlass: UIColor {
        switch mode {
        case .dark, .oledBlack: return UIColor.white.withAlphaComponent(0.11)
        case .light: return UIColor.black.withAlphaComponent(0.08)
        }
    }

    var textPrimary: UIColor {
        mode == .light
            ? UIColor(red: 0.08, green: 0.09, blue: 0.14, alpha: 1)
            : UIColor.white.withAlphaComponent(0.96)
    }

    var textSecondary: UIColor {
        mode == .light
            ? UIColor.black.withAlphaComponent(0.62)
            : UIColor.white.withAlphaComponent(0.68)
    }

    var textMuted: UIColor {
        mode == .light
            ? UIColor.black.withAlphaComponent(0.42)
            : UIColor.white.withAlphaComponent(0.45)
    }

    var backdropOpacity: CGFloat {
        switch mode {
        case .dark: return 0.40
        case .oledBlack: return 0.20
        case .light: return 0.26
        }
    }
}

extension UIColor {
    convenience init?(hex: String) {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return nil }
        self.init(
            red: CGFloat((value >> 16) & 0xFF) / 255.0,
            green: CGFloat((value >> 8) & 0xFF) / 255.0,
            blue: CGFloat(value & 0xFF) / 255.0,
            alpha: 1.0
        )
    }
}

/// Thread-safe `NSCache` for local artwork bitmaps so fast `UITableView` / `UICollectionView`
/// scrolling never blocks on disk I/O.
final class ArtworkImageCache {
    static let shared = ArtworkImageCache()
    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 300
    }

    func image(forPath path: String?) -> UIImage? {
        guard let path, !path.isEmpty else { return nil }
        let key = path as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let loaded = UIImage(contentsOfFile: path) else { return nil }
        cache.setObject(loaded, forKey: key)
        return loaded
    }
}

/// Rounded artwork container with placeholder icon and optional soft colored glow layer.
final class ArtworkImageView: UIView {
    private let glowView = UIImageView()
    private let imageView = UIImageView()
    private let placeholderView = UIView()
    private let noteIcon = UIImageView()

    var cornerRadius: CGFloat = 10 {
        didSet {
            imageView.layer.cornerRadius = cornerRadius
            placeholderView.layer.cornerRadius = cornerRadius
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = false

        glowView.contentMode = .scaleAspectFill
        glowView.clipsToBounds = false
        glowView.alpha = 0
        addSubview(glowView)

        placeholderView.clipsToBounds = true
        placeholderView.layer.cornerCurve = .continuous
        addSubview(placeholderView)

        noteIcon.image = UIImage(systemName: "music.note")
        noteIcon.tintColor = UIColor.white.withAlphaComponent(0.65)
        noteIcon.contentMode = .scaleAspectFit
        placeholderView.addSubview(noteIcon)

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.layer.cornerCurve = .continuous
        addSubview(imageView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds
        placeholderView.frame = bounds
        glowView.frame = bounds.insetBy(dx: -4, dy: -4)

        let iconSide = max(14, bounds.width * 0.36)
        noteIcon.frame = CGRect(
            x: (bounds.width - iconSide) * 0.5,
            y: (bounds.height - iconSide) * 0.5,
            width: iconSide,
            height: iconSide
        )
    }

    func configure(path: String?, cornerRadius: CGFloat, accent: UIColor, glowStrength: Double = 0) {
        self.cornerRadius = cornerRadius
        placeholderView.backgroundColor = accent.withAlphaComponent(0.24)

        let image = ArtworkImageCache.shared.image(forPath: path)
        imageView.image = image
        imageView.isHidden = (image == nil)
        placeholderView.isHidden = (image != nil)

        if glowStrength > 0.01 {
            layer.shadowColor = accent.cgColor
            layer.shadowOpacity = Float(0.55 * glowStrength)
            layer.shadowRadius = CGFloat(24 * glowStrength)
            layer.shadowOffset = CGSize(width: 0, height: 8)
        } else {
            layer.shadowOpacity = 0
        }
    }
}

/// Full-bleed blurred album-art backdrop rendered with a single `UIVisualEffectView`.
final class AmbientBackdropView: UIView {
    private let imageView = UIImageView()
    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterialDark))
    private let scrimView = UIView()
    private var lastArtworkPath: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        addSubview(imageView)
        addSubview(blurView)
        addSubview(scrimView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds
        blurView.frame = bounds
        scrimView.frame = bounds
    }

    func apply(state: AppState) {
        let palette = ThemePalette(state: state)
        backgroundColor = palette.bgWindow
        blurView.effect = UIBlurEffect(style: state.themeMode == .light ? .systemUltraThinMaterialLight : .systemChromeMaterialDark)

        let strength = CGFloat(state.blurStrength)
        let enabled = strength > 0.01
        imageView.isHidden = !enabled
        blurView.isHidden = !enabled

        if state.currentArtworkPath != lastArtworkPath {
            lastArtworkPath = state.currentArtworkPath
            let nextImage = ArtworkImageCache.shared.image(forPath: state.currentArtworkPath)
            UIView.transition(with: imageView, duration: 0.45, options: .transitionCrossDissolve) {
                self.imageView.image = nextImage
            }
        }

        imageView.alpha = palette.backdropOpacity * strength
        scrimView.backgroundColor = palette.bgWindow.withAlphaComponent(enabled ? (1.0 - palette.backdropOpacity * strength * 0.7) : 1.0)
    }
}

/// High-performance CoreGraphics interactive waveform scrubber.
final class WaveformScrubberView: UIControl {
    var peaks: [Float] = [] {
        didSet { setNeedsDisplay() }
    }
    var positionSecs: Double = 0 {
        didSet {
            if !isScrubbing { setNeedsDisplay() }
        }
    }
    var durationSecs: Double = 0 {
        didSet { setNeedsDisplay() }
    }
    var accentColor: UIColor = ThemePalette.defaultAccent {
        didSet { setNeedsDisplay() }
    }
    var inactiveColor: UIColor = UIColor.white.withAlphaComponent(0.28) {
        didSet { setNeedsDisplay() }
    }
    var onSeek: ((Double) -> Void)?

    private var isScrubbing = false
    private var scrubFraction: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private var activeFraction: CGFloat {
        if isScrubbing { return scrubFraction }
        guard durationSecs > 0 else { return 0 }
        return CGFloat(min(max(positionSecs / durationSecs, 0), 1))
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), rect.width > 0, rect.height > 0 else { return }
        let bars = peaks.isEmpty ? Array(repeating: Float(0.24), count: 64) : peaks
        let count = bars.count
        guard count > 0 else { return }

        let step = rect.width / CGFloat(count)
        let barWidth = max(1.5, step * 0.62)
        let fraction = activeFraction

        for (i, rawPeak) in bars.enumerated() {
            let norm = CGFloat(i) / CGFloat(max(count - 1, 1))
            let peak = CGFloat(min(max(rawPeak, 0.08), 1.0))
            let barHeight = max(4, peak * (rect.height - 4))
            let x = CGFloat(i) * step + (step - barWidth) * 0.5
            let y = (rect.height - barHeight) * 0.5
            let barRect = CGRect(x: x, y: y, width: barWidth, height: barHeight)
            let path = UIBezierPath(roundedRect: barRect, cornerRadius: barWidth * 0.5)
            (norm <= fraction ? accentColor : inactiveColor).setFill()
            ctx.addPath(path.cgPath)
            ctx.fillPath()
        }
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        isScrubbing = true
        updateScrub(for: touch)
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        updateScrub(for: touch)
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        if let touch { updateScrub(for: touch) }
        isScrubbing = false
        if durationSecs > 0 {
            onSeek?(Double(scrubFraction) * durationSecs)
        }
        setNeedsDisplay()
    }

    override func cancelTracking(with event: UIEvent?) {
        isScrubbing = false
        setNeedsDisplay()
    }

    private func updateScrub(for touch: UITouch) {
        let x = touch.location(in: self).x
        scrubFraction = min(max(x / max(bounds.width, 1), 0), 1)
        setNeedsDisplay()
    }
}
