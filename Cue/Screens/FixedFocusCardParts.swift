import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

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

/// Touchpad parallax tilt, foreground depth, and moving specular sheen
/// driven by UIKit's `UIMotionEffect` for the single focused view.
@MainActor
final class FocusTilt {
    struct Style: Sendable {
        let maxAngle: CGFloat
        let maxShift: CGFloat
        let sheenOpacity: Float
        let foregroundShift: CGFloat
        let maxEdgeLift: CGFloat?

        // The sheen's strength on overlay (`makeSheenLayer`): 1.5× what plain
        // white over the picture had, then its centre about a fifth up.
        static let card = Style(maxAngle: 0.062, maxShift: 7, sheenOpacity: 0.34, foregroundShift: 4, maxEdgeLift: nil)
        static let landscape = Style(maxAngle: 0.042, maxShift: 7, sheenOpacity: 0.30, foregroundShift: 5, maxEdgeLift: nil)
        static let showcase = Style(maxAngle: 0.042, maxShift: 7, sheenOpacity: 0.30, foregroundShift: 5, maxEdgeLift: nil)
        static let ranked = Style(maxAngle: 0.058, maxShift: 7, sheenOpacity: 0.34, foregroundShift: 4, maxEdgeLift: nil)
        /// Today's Pick, the full-width card.
        static let wide = Style(maxAngle: 0.022, maxShift: 6, sheenOpacity: 0.24, foregroundShift: 6, maxEdgeLift: nil)
        static let pill = Style(maxAngle: 0.010, maxShift: 8, sheenOpacity: 0, foregroundShift: 0, maxEdgeLift: 1.5)
        static let row = Style(maxAngle: 0.008, maxShift: 5, sheenOpacity: 0, foregroundShift: 0, maxEdgeLift: 1.5)
    }

    private static let settleKey = "cue.focusTilt.settle"

    /// The band's light: a little brighter in its middle and quicker to
    /// fall off toward its edges than the first one ((1 - r²)² at 90 %),
    /// still with no rim to see (2026-12-08). Its height tapers toward its
    /// sides (to 60 % at the ends): taller in the middle, lower out at the
    /// sides than a plain ellipse; above and below it a faint skirt reaches
    /// further, dimmer than the band's edges.
    private static let skirtReach = 2.0 / 1.55

    private static let sheenImage: CGImage? = {
        let side = 256
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        for y in 0..<side {
            let v = (Double(y) + 0.5) / Double(side) * 2 - 1
            for x in 0..<side {
                let u = (Double(x) + 0.5) / Double(side) * 2 - 1
                let taper = 1 - 0.4 * u * u
                let r2 = u * u + (v / taper) * (v / taper)
                guard r2 < 1 else { continue }
                // The band itself keeps its size: the image is taller than
                // it by `skirtReach`, that room a faint skirt dimmer than
                // the band's own edges.
                let vc = v * skirtReach
                let c2 = u * u + (vc / taper) * (vc / taper)
                let core = c2 < 1 ? pow(1 - c2, 3) : 0
                let skirt = 0.18 * (1 - r2) * (1 - r2)
                let alpha = UInt8(((core + skirt * (1 - core)) * 255).rounded())
                let i = (y * side + x) * 4
                // Premultiplied white.
                pixels[i] = alpha; pixels[i + 1] = alpha; pixels[i + 2] = alpha; pixels[i + 3] = alpha
            }
        }
        return pixels.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                      bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
    }()

    private static func restPosition(in bounds: CGRect) -> CGPoint {
        CGPoint(x: bounds.midX, y: bounds.midY - bounds.height * 0.44)
    }

    /// Blended as overlay (2026-12-08): light on the picture, its bright
    /// parts lifted most and black left black. Plain white over it (screen
    /// is the same for white) greyed the dark parts: a haze, not light.
    static func makeSheenLayer() -> CALayer {
        let layer = CALayer()
        layer.contents = sheenImage
        layer.compositingFilter = "overlayBlendMode"
        layer.opacity = 0
        return layer
    }

    static func layoutSheen(_ layer: CALayer, in bounds: CGRect) {
        guard !bounds.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // A wide band (a round spot the card's size was tried 2026-12-08,
        // a ball as Apple TV's, nearly even with a soft rim, and a slight
        // oval: the band was better, their shapes read cheap). Taller since,
        // its light tapering toward the sides and a faint skirt reaching
        // further (`sheenImage`; 0.95 of the card, then 1.35 untapered,
        // then 1.55 with no skirt, 2.4 wide, were before).
        layer.bounds = CGRect(origin: .zero, size: CGSize(width: bounds.width * 2.15, height: bounds.height * 2.0))
        if layer.opacity == 0 {
            layer.position = restPosition(in: bounds)
        }
        CATransaction.commit()
    }

    private final class Probe: UIMotionEffect {
        var onOffset: (@MainActor (UIOffset) -> Void)?

        override init() { super.init() }
        required init?(coder: NSCoder) { super.init(coder: coder) }

        override func copy(with zone: NSZone? = nil) -> Any {
            let copy = Probe()
            copy.onOffset = onOffset
            return copy
        }

        override func keyPathsAndRelativeValues(forViewerOffset viewerOffset: UIOffset) -> [String: Any]? {
            MainActor.assumeIsolated { onOffset?(viewerOffset) }
            return ["center": NSValue(cgPoint: .zero)]
        }
    }

    private var probe: Probe?
    private weak var attachedHost: UIView?
    private weak var targetView: UIView?
    private weak var sheenLayer: CALayer?
    private weak var foregroundView: UIView?
    private weak var elevatedHostLayer: CALayer?
    private weak var elevatedLayer: CALayer?
    private var style: Style = .card
    private var lastOffset: UIOffset = .zero
    private var settleToken = 0
    private var targetUsesSublayer = false

    func setActive(_ active: Bool, on host: UIView, target: UIView,
                   sheen: CALayer? = nil, foreground: UIView? = nil, elevate: CALayer? = nil,
                   sublayer: Bool? = nil, style: Style) {
        let enabled = active && PerformanceSettingsStore.shared.motionOn
        let useSublayer = sublayer ?? (target === host)
        if enabled {
            self.style = style
            if attachedHost === host, targetView === target, sheenLayer === sheen,
               foregroundView === foreground, elevatedLayer === elevate,
               targetUsesSublayer == useSublayer, probe != nil {
                return
            }
            if let oldHost = attachedHost, let oldProbe = probe {
                oldHost.removeMotionEffect(oldProbe)
            }
            resetStored(animated: false, resetElevation: true, oldSublayer: targetUsesSublayer)
            settleToken &+= 1
            lastOffset = .zero
            target.layer.removeAnimation(forKey: Self.settleKey)
            foreground?.layer.removeAnimation(forKey: Self.settleKey)
            sheen?.removeAnimation(forKey: Self.settleKey)
            let next = Probe()
            next.onOffset = { [weak self] offset in
                self?.apply(offset)
            }
            probe = next
            attachedHost = host
            targetView = target
            sheenLayer = sheen
            foregroundView = foreground
            elevatedHostLayer = host.layer
            elevatedLayer = elevate
            targetUsesSublayer = useSublayer
            host.layer.zPosition = 200
            elevate?.zPosition = 200
            if let sheen, style.sheenOpacity > 0 {
                if let bounds = sheen.superlayer?.bounds, !bounds.isEmpty {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    sheen.position = Self.restPosition(in: bounds)
                    sheen.transform = CATransform3DIdentity
                    CATransaction.commit()
                }
                sheen.opacity = style.sheenOpacity
            }
            Self.smoothEdges(target.layer)
            host.addMotionEffect(next)
        } else {
            if attachedHost == nil, probe == nil, targetView == nil,
               target.layer.animation(forKey: Self.settleKey) != nil {
                return
            }
            let oldHost = attachedHost
            let oldSublayer = targetUsesSublayer
            if let oldHost, let oldProbe = probe {
                oldHost.removeMotionEffect(oldProbe)
            }
            probe = nil
            attachedHost = nil
            targetUsesSublayer = false
            lastOffset = .zero
            settleToken &+= 1
            let token = settleToken
            let hostLayer = host.layer
            let extraLayer = elevate ?? elevatedLayer
            let oldHostLayer = elevatedHostLayer
            let settling = reset(target: target, sublayer: useSublayer, sheen: sheen, foreground: foreground)
            if targetView !== target || sheenLayer !== sheen || foregroundView !== foreground || oldSublayer != useSublayer {
                resetStored(animated: true, resetElevation: false, oldSublayer: oldSublayer)
            }
            if settling {
                hostLayer.zPosition = 100
                extraLayer?.zPosition = 100
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) { [weak self, weak hostLayer, weak extraLayer, weak oldHostLayer] in
                    guard let self, self.settleToken == token else { return }
                    hostLayer?.zPosition = 0
                    extraLayer?.zPosition = 0
                    oldHostLayer?.zPosition = 0
                }
            } else {
                hostLayer.zPosition = 0
                extraLayer?.zPosition = 0
                oldHostLayer?.zPosition = 0
            }
            targetView = nil
            sheenLayer = nil
            foregroundView = nil
            elevatedHostLayer = nil
            elevatedLayer = nil
        }
    }

    /// The layers that draw a tilted view's edge, smoothed: Core Animation
    /// leaves a turned edge in steps unless asked (plain to see along the
    /// billboard's and Today's Pick's long top and foot). Only those as large
    /// as the view: nothing inside it has an edge there.
    private static func smoothEdges(_ layer: CALayer) {
        layer.allowsEdgeAntialiasing = true
        for sub in layer.sublayers ?? []
        where sub.bounds.width >= layer.bounds.width - 1 && sub.bounds.height >= layer.bounds.height - 1 {
            smoothEdges(sub)
        }
    }

    func detach(from host: UIView, reset shouldReset: Bool) {
        let oldSublayer = targetUsesSublayer
        if let oldProbe = probe {
            host.removeMotionEffect(oldProbe)
            if attachedHost === host {
                probe = nil
                attachedHost = nil
            }
        }
        targetUsesSublayer = false
        lastOffset = .zero
        settleToken &+= 1
        host.layer.zPosition = 0
        if elevatedHostLayer === host.layer {
            elevatedHostLayer = nil
        }
        if shouldReset {
            host.layer.removeAnimation(forKey: Self.settleKey)
            targetView?.layer.removeAnimation(forKey: Self.settleKey)
            foregroundView?.layer.removeAnimation(forKey: Self.settleKey)
            sheenLayer?.removeAnimation(forKey: Self.settleKey)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            resetStored(animated: false, resetElevation: true, oldSublayer: oldSublayer)
            CATransaction.commit()
        }
        targetView = nil
        sheenLayer = nil
        foregroundView = nil
        elevatedHostLayer = nil
        elevatedLayer = nil
    }

    private func setTiltTransform(_ transform: CATransform3D, on target: UIView, sublayer: Bool) {
        if sublayer {
            target.layer.sublayerTransform = transform
        } else {
            target.layer.transform = transform
        }
    }

    private func animateLayerToIdentity(_ layer: CALayer, sublayer: Bool) -> Bool {
        let keyPath = sublayer ? "sublayerTransform" : "transform"
        let model = sublayer ? layer.sublayerTransform : layer.transform
        let alreadySettling = layer.animation(forKey: Self.settleKey) != nil
        if alreadySettling, CATransform3DEqualToTransform(model, CATransform3DIdentity) {
            return true
        }
        let source = alreadySettling ? (layer.presentation() ?? layer) : layer
        let from = sublayer ? source.sublayerTransform : source.transform
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if sublayer {
            layer.sublayerTransform = CATransform3DIdentity
        } else {
            layer.transform = CATransform3DIdentity
        }
        CATransaction.commit()
        layer.removeAnimation(forKey: Self.settleKey)
        if CATransform3DEqualToTransform(from, CATransform3DIdentity) {
            return false
        }
        let anim = CASpringAnimation(keyPath: keyPath)
        anim.mass = 1
        anim.stiffness = 320
        anim.damping = 35.8
        anim.fromValue = NSValue(caTransform3D: from)
        anim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        anim.duration = anim.settlingDuration
        layer.add(anim, forKey: Self.settleKey)
        return true
    }

    private func animateSheenOut(_ sheen: CALayer) {
        let alreadyFading = sheen.animation(forKey: Self.settleKey) != nil
        if alreadyFading, sheen.opacity == 0 {
            return
        }
        let from = (alreadyFading ? (sheen.presentation() ?? sheen) : sheen).opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sheen.opacity = 0
        sheen.transform = CATransform3DIdentity
        CATransaction.commit()
        sheen.removeAnimation(forKey: Self.settleKey)
        guard from > 0 else { return }
        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = from
        anim.toValue = Float(0)
        anim.duration = 0.18
        anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        sheen.add(anim, forKey: Self.settleKey)
    }

    @discardableResult
    private func reset(target: UIView, sublayer: Bool, sheen: CALayer?, foreground: UIView?) -> Bool {
        let tilted = animateLayerToIdentity(target.layer, sublayer: sublayer)
        if let foreground {
            _ = animateLayerToIdentity(foreground.layer, sublayer: false)
        }
        if let sheen {
            animateSheenOut(sheen)
        }
        return tilted
    }

    private func resetStored(animated: Bool, resetElevation: Bool, oldSublayer: Bool) {
        if animated {
            if let targetView {
                _ = animateLayerToIdentity(targetView.layer, sublayer: oldSublayer)
            }
            if let foregroundView {
                _ = animateLayerToIdentity(foregroundView.layer, sublayer: false)
            }
            if let sheenLayer {
                animateSheenOut(sheenLayer)
            }
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if let targetView {
                setTiltTransform(CATransform3DIdentity, on: targetView, sublayer: oldSublayer)
            }
            foregroundView?.layer.transform = CATransform3DIdentity
            sheenLayer?.opacity = 0
            sheenLayer?.transform = CATransform3DIdentity
            CATransaction.commit()
        }
        if resetElevation {
            elevatedHostLayer?.zPosition = 0
            elevatedLayer?.zPosition = 0
        }
    }

    nonisolated static func transform(for offset: UIOffset, size: CGSize = .zero, style: Style) -> CATransform3D {
        let h = max(-1, min(1, offset.horizontal))
        let v = max(-1, min(1, offset.vertical))
        var angleY = style.maxAngle
        var angleX = style.maxAngle
        if let lift = style.maxEdgeLift {
            if size.width > 0 { angleY = min(angleY, lift / (size.width / 2)) }
            if size.height > 0 { angleX = min(angleX, lift / (size.height / 2)) }
        }
        var t = CATransform3DIdentity
        t.m34 = -1 / 1800
        t = CATransform3DTranslate(t, h * style.maxShift, v * style.maxShift, 0)
        t = CATransform3DRotate(t, -h * angleY, 0, 1, 0)
        t = CATransform3DRotate(t, v * angleX, 1, 0, 0)
        return t
    }

    private func apply(_ offset: UIOffset) {
        guard let target = targetView else { return }
        let h = max(-1, min(1, offset.horizontal))
        let v = max(-1, min(1, offset.vertical))
        if h == 0, v == 0, hypot(lastOffset.horizontal, lastOffset.vertical) > 0.06 {
            _ = reset(target: target, sublayer: targetUsesSublayer, sheen: sheenLayer, foreground: foregroundView)
            lastOffset = .zero
            return
        }
        lastOffset = UIOffset(horizontal: h, vertical: v)

        target.layer.removeAnimation(forKey: Self.settleKey)
        foregroundView?.layer.removeAnimation(forKey: Self.settleKey)
        sheenLayer?.removeAnimation(forKey: Self.settleKey)

        let clamped = UIOffset(horizontal: h, vertical: v)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        setTiltTransform(Self.transform(for: clamped, size: target.bounds.size, style: style),
                         on: target, sublayer: targetUsesSublayer)

        if let foreground = foregroundView, style.foregroundShift != 0 {
            foreground.layer.transform = CATransform3DMakeTranslation(
                h * style.foregroundShift, v * style.foregroundShift, 0)
        }

        if let sheen = sheenLayer, style.sheenOpacity > 0,
           let bounds = sheen.superlayer?.bounds, !bounds.isEmpty {
            let rest = Self.restPosition(in: bounds)
            let dy = v >= 0 ? v * bounds.height * 0.86 : v * bounds.height * 0.72
            sheen.transform = CATransform3DIdentity
            sheen.position = CGPoint(x: rest.x + h * bounds.width * 0.42, y: rest.y + dy)
            let share: Float = v >= 0 ? 1 : Float(max(0, 1 + v * 0.75))
            sheen.opacity = style.sheenOpacity * share
        }
    }
}

/// Focusable UIKit pill host for SwiftUI buttons so tvOS delivers real
/// `UIMotionEffect` tilt via `FocusTilt` while keeping all pill styling in SwiftUI.
struct TiltPillButton<Content: View>: UIViewRepresentable {
    var style: FocusTilt.Style = .pill
    var pressLift: CGFloat = DetailActionButton.focusScale
    var tiltEnabled: Bool = true
    let action: () -> Void
    var onFocus: ((Bool) -> Void)? = nil
    var onAnchor: ((UIView) -> Void)? = nil
    @ViewBuilder let content: (Bool) -> Content
    @Environment(\.isEnabled) private var isEnabled

    func makeUIView(context: Context) -> TiltPillHostView<Content> {
        TiltPillHostView(
            style: style,
            pressLift: pressLift,
            isEnabled: isEnabled,
            tiltEnabled: tiltEnabled,
            action: action,
            onFocus: onFocus,
            content: content
        )
    }

    func updateUIView(_ view: TiltPillHostView<Content>, context: Context) {
        view.update(
            style: style,
            pressLift: pressLift,
            isEnabled: isEnabled,
            tiltEnabled: tiltEnabled,
            action: action,
            onFocus: onFocus,
            content: content
        )
        onAnchor?(view)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TiltPillHostView<Content>, context: Context) -> CGSize? {
        uiView.fittingSize(for: proposal)
    }
}

final class TiltPillHostView<Content: View>: UIView {
    private let host: UIHostingController<Content>
    private let tilt = FocusTilt()
    private var lit = false
    private var pressed = false
    private var pressedAt = Date.distantPast
    private var pressID = 0

    private var content: (Bool) -> Content
    private var style: FocusTilt.Style
    private var pressLift: CGFloat
    private var isEnabled: Bool
    private var tiltEnabled: Bool
    private var action: () -> Void
    private var onFocus: ((Bool) -> Void)?

    init(style: FocusTilt.Style,
         pressLift: CGFloat,
         isEnabled: Bool,
         tiltEnabled: Bool,
         action: @escaping () -> Void,
         onFocus: ((Bool) -> Void)?,
         content: @escaping (Bool) -> Content) {
        self.style = style
        self.pressLift = pressLift
        self.isEnabled = isEnabled
        self.tiltEnabled = tiltEnabled
        self.action = action
        self.onFocus = onFocus
        self.content = content
        self.host = UIHostingController(rootView: content(false))
        super.init(frame: .zero)
        clipsToBounds = false
        backgroundColor = .clear
        host.view.backgroundColor = .clear
        host.view.clipsToBounds = false
        host.view.isUserInteractionEnabled = false
        host.safeAreaRegions = []
        addSubview(host.view)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var canBecomeFocused: Bool { isEnabled }

    override var intrinsicContentSize: CGSize {
        fittingSize(for: .unspecified)
    }

    func fittingSize(for proposal: ProposedViewSize) -> CGSize {
        let w = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 10_000
        let h = proposal.height.flatMap { $0.isFinite ? $0 : nil } ?? 10_000
        let measured = host.sizeThatFits(in: CGSize(width: w, height: h))
        return CGSize(width: measured.width.rounded(.up), height: measured.height.rounded(.up))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        host.view.bounds = CGRect(origin: .zero, size: bounds.size)
        host.view.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            tilt.detach(from: self, reset: true)
            if lit || pressed {
                lit = false
                pressed = false
                pressID &+= 1
                transform = .identity
                host.rootView = content(false)
            }
        }
    }

    private var elevatedContainer: CALayer? {
        superview?.subviews.count == 1 ? superview?.layer : nil
    }

    private func syncTilt() {
        tilt.setActive(lit && tiltEnabled, on: self, target: host.view, elevate: elevatedContainer, style: style)
    }

    func update(style: FocusTilt.Style,
                pressLift: CGFloat,
                isEnabled: Bool,
                tiltEnabled: Bool,
                action: @escaping () -> Void,
                onFocus: ((Bool) -> Void)?,
                content: @escaping (Bool) -> Content) {
        self.style = style
        self.pressLift = pressLift
        self.isEnabled = isEnabled
        self.tiltEnabled = tiltEnabled
        self.action = action
        self.onFocus = onFocus
        self.content = content
        host.rootView = content(lit)
        invalidateIntrinsicContentSize()
        syncTilt()
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let now = context.nextFocusedView === self
        guard now != lit else { return }
        lit = now
        if !now, pressed {
            pressed = false
            pressID &+= 1
            animatePress(released: false)
        }
        host.rootView = content(now)
        syncTilt()
        onFocus?(now)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard isEnabled, presses.contains(where: { $0.type == .select }) else {
            super.pressesBegan(presses, with: event)
            return
        }
        pressed = true
        pressedAt = .now
        pressID &+= 1
        animatePress(released: false)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { $0.type == .select }) else {
            super.pressesEnded(presses, with: event)
            return
        }
        guard pressed else { return }
        let id = pressID
        let left = DetailActionButton.pressInTime - Date.now.timeIntervalSince(pressedAt)
        if isEnabled { action() }
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, left)) { [weak self] in
            guard let self, self.pressed, self.pressID == id else { return }
            self.pressed = false
            self.animatePress(released: true)
        }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if pressed {
            pressed = false
            pressID &+= 1
            animatePress(released: false)
        }
        super.pressesCancelled(presses, with: event)
    }

    private func animatePress(released: Bool) {
        guard pressLift > 1 else { return }
        if pressed {
            let scale = 1 / pressLift
            UIView.animate(withDuration: DetailActionButton.pressInTime, delay: 0,
                           options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                self.transform = CGAffineTransform(scaleX: scale, y: scale)
            }
            return
        }
        guard transform != .identity else { return }
        UIView.animate(withDuration: released ? 0.3 : TopNavFocus.leaveTime, delay: 0, usingSpringWithDamping: 1,
                       initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.transform = .identity
        }
    }
}
