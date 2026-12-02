import UIKit

/// Image loading for the UIKit cells: memory cache, then disk, then network
/// (decoded off the main thread); stale results are dropped.
@MainActor
/// Loading's breathing: every placeholder (`FixedFocusPlaceholder`, its
/// bars) between full and `low` opacity, slowly, all in step — the page
/// breathes as one. Still under Reduce Motion.
class FixedFocusPulsing: UIView {
    private static let half: CFTimeInterval = 1.2
    private static let low: Float = 0.55
    /// The layer that breathes (a sublayer: the view's own alpha stays free
    /// to fade).
    var pulseLayer: CALayer { layer }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        let layer = pulseLayer
        layer.removeAnimation(forKey: "pulse")
        guard window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = Self.low
        pulse.duration = Self.half
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        // In step with every other: from the last whole cycle on the clock.
        let now = CACurrentMediaTime()
        pulse.beginTime = layer.convertTime(now - fmod(now, 2 * Self.half), from: nil)
        pulse.fillMode = .backwards
        layer.add(pulse, forKey: "pulse")
    }
}

/// A card whose content is still loading (`FixedFocusRows.placeholderRows`,
/// `FolderPosterGrid.placeholderItems`) — or whose picture is (`follow`):
/// only a soft fill over the page, lighter at the top, at the card's
/// corners, as the Apple TV app's — no edge (that belongs to a picture),
/// nothing in it, no text to come. It breathes (`FixedFocusPulsing`).
final class FixedFocusPlaceholder: FixedFocusPulsing {
    private let fill = CAGradientLayer()
    override var pulseLayer: CALayer { fill }

    /// Over a picture on its way (`FixedFocusImages.load`'s `waiting`):
    /// shown while it waits; once it's in, it fades away over it.
    func follow(waiting: Bool) {
        if waiting {
            layer.removeAllAnimations()
            alpha = 1
            isHidden = false
        } else if !isHidden, window != nil, !unseen {
            UIView.animate(withDuration: Motion.fadeDuration, delay: 0,
                           options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.alpha = 0
            } completion: { finished in
                guard finished, self.alpha == 0 else { return }
                self.isHidden = true
                self.alpha = 1
            }
        } else {
            isHidden = true
        }
    }

    /// Nothing of it on screen (a card or the box transparent or hidden):
    /// it goes at once. (Fading off a box that came in meanwhile, the
    /// picture showed lighter for a moment.)
    private var unseen: Bool {
        var view: UIView? = self
        while let v = view {
            if v.isHidden || v.alpha == 0 { return true }
            view = v.superview
        }
        return false
    }

    static func isPlaceholder(_ item: MetaItem?) -> Bool { item?.id.hasPrefix("placeholder-") == true }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        layer.cornerRadius = Spotlight.cornerRadius
        layer.cornerCurve = .continuous
        // Over the page itself (no dark base: it hid the card on the page).
        applyAppearance()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: FixedFocusPlaceholder, _) in
            view.applyAppearance()
        }
        layer.addSublayer(fill)
    }

    private func applyAppearance() {
        let light = traitCollection.userInterfaceStyle == .light
        fill.colors = light
            ? [UIColor.black.withAlphaComponent(0.08).cgColor, UIColor.black.withAlphaComponent(0.05).cgColor]
            : [UIColor(white: 1, alpha: 0.09).cgColor, UIColor(white: 1, alpha: 0.07).cgColor]
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.frame = bounds
        CATransaction.commit()
    }
}

/// The shade under a card's logo: the picture's lower half darkening to
/// its foot. A view, not a bare layer: it moves and resizes with its
/// picture in the moves' animations (a bare layer took Core Animation's
/// own 0.25 s — behind the growing or closing card, the picture showed
/// undimmed for a moment) and shows or hides at once.
final class FixedFocusShade: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        // A bottom fade under the words (the box's, a tall card's), Apple
        // TV's: the picture undimmed down to its middle, then eased dark
        // into the foot (from the upper third, half dark by the middle,
        // dimmed the whole card).
        let gradient = layer as! CAGradientLayer
        gradient.colors = [0, 0.3, 0.65, 0.85].map { UIColor.black.withAlphaComponent($0).cgColor }
        gradient.locations = [0.45, 0.65, 0.85, 1]
        gradient.startPoint = CGPoint(x: 0.5, y: 0)
        gradient.endPoint = CGPoint(x: 0.5, y: 1)
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// A card's logo, as the billboard's: trimmed of its empty edges (many
/// come wide and transparent — fitted into the room they sat centred, too
/// far right), sized by area (`areaShare` of the room, within it) and
/// standing at the room's bottom left.
final class FixedFocusLogo: UIImageView {
    var areaShare: CGFloat = 0.4
    var room: CGRect = .zero { didSet { if room != oldValue { place() } } }
    /// A dark logo (made for a bright poster) is drawn in white: on the
    /// art's dark foot it didn't read.
    override var image: UIImage? {
        didSet {
            if let image, image.renderingMode != .alwaysTemplate, Self.isDark(image) {
                tintColor = CueInk.ui(TextLevel.primary)
                self.image = image.withRenderingMode(.alwaysTemplate)
                return
            }
            place()
        }
    }

    /// Dark: one even colour, none of it bright (The Odyssey's dim blue,
    /// spread 0.004; a deep red goes white too), from a tiny copy, once
    /// per picture.
    private static let darkness = NSCache<UIImage, NSNumber>()
    static func isDark(_ image: UIImage) -> Bool {
        if let known = darkness.object(forKey: image) { return known.boolValue }
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        var peak: Double = 0, weight: Double = 0, square: Double = 0
        if let cg = image.cgImage,
           let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8,
                                   bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            context.interpolationQuality = .low
            context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            for i in stride(from: 0, to: pixels.count, by: 4) {
                let alpha = Double(pixels[i + 3]) / 255
                guard alpha > 0.5 else { continue }
                // Premultiplied: back to the colour, then its luminance.
                let r = Double(pixels[i]) / 255 / alpha, g = Double(pixels[i + 1]) / 255 / alpha
                let b = Double(pixels[i + 2]) / 255 / alpha
                let light = max(r, g, b)
                peak += light * alpha
                square += light * light * alpha
                weight += alpha
            }
        }
        let mean = weight > 0 ? peak / weight : 1
        let spread = weight > 0 ? (max(0, square / weight - mean * mean)).squareRoot() : 0
        // One even colour only: a logo with a picture in it (Infinity
        // Castle's emblem, spread 0.2) went a white blob.
        let dark = weight > 0 && mean < 0.7 && spread < 0.1
        darkness.setObject(NSNumber(value: dark), forKey: image)
        return dark
    }
    /// Called once it's placed (the badges sit over it).
    var onPlace: (() -> Void)?

    private func place() {
        defer { onPlace?() }
        guard let size = image?.size, size.width > 0, size.height > 0, !room.isEmpty else {
            bounds = .zero
            center = CGPoint(x: room.minX, y: room.maxY)
            return
        }
        let fitted = LogoFit(area: room.width * room.height * areaShare, maxSize: room.size)
            .size(for: size)
        bounds = CGRect(origin: .zero, size: fitted)
        center = CGPoint(x: room.minX + fitted.width / 2, y: room.maxY - fitted.height / 2)
    }
}

/// A label whose lines start at its top, however many there are (a plain
/// `UILabel` centres them in its height).
final class TopAlignedLabel: UILabel {
    override func drawText(in rect: CGRect) {
        let fitted = textRect(forBounds: rect, limitedToNumberOfLines: numberOfLines)
        super.drawText(in: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: fitted.height))
    }
}
