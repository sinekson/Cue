import SwiftUI
import UIKit

/// A round glass button; focused white with a dark icon, as Details' buttons
/// (`ButtonFocus`). Focusable only while the buttons are in use, so the
/// arrows scrub during playback.
final class PlayerButton: UIButton {
    static let size: CGFloat = 72

    var takesFocus = false
    private let glass = GlassBacking(Circle())
    private let platter = UIView()
    private let tilt = FocusTilt()

    init(icon: String, label: String) {
        super.init(frame: .zero)
        accessibilityLabel = label
        let symbol = UIImage.SymbolConfiguration(pointSize: 28, weight: .medium)
        setImage(UIImage(systemName: icon, withConfiguration: symbol)?.withRenderingMode(.alwaysTemplate), for: .normal)
        adjustsImageWhenHighlighted = false
        tintColor = CueInk.ui(TextLevel.primary)
        platter.backgroundColor = .white
        platter.alpha = 0
        platter.isUserInteractionEnabled = false
        ButtonFocus.lift(platter)
        insertSubview(glass, at: 0)
        insertSubview(platter, at: 1)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var canBecomeFocused: Bool { takesFocus && super.canBecomeFocused }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            ButtonFocus.size(isHighlighted ? .press : .release) { self.paintSize() }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        glass.frame = bounds
        platter.frame = bounds
        platter.layer.cornerRadius = bounds.width / 2
        platter.layer.shadowPath = UIBezierPath(ovalIn: platter.bounds).cgPath
        imageView.map(bringSubviewToFront)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        tilt.setActive(isFocused, on: self, target: self, style: .pill)
        ButtonFocus.white(isFocused) { self.paint() }
        ButtonFocus.size(.focus) { self.paintSize() }
    }

    private func paint() {
        platter.alpha = isFocused ? 1 : 0
        tintColor = isFocused ? UIColor.black.withAlphaComponent(0.85)
                              : CueInk.ui(TextLevel.primary)
    }

    private func paintSize() {
        let scale = isFocused && !isHighlighted ? ButtonFocus.scale : 1
        transform = CGAffineTransform(scaleX: scale, y: scale)
    }
}

/// Details' buttons' focus (`DetailActionButton`) for the player's glass
/// buttons: the white in on a 0.15 s spring, out over 0.15 s linear; the size
/// 10 % on focus's spring both ways; a press back to resting size in 0.1 s,
/// up again on a 0.3 s spring; the white's shadow 35 %.
enum ButtonFocus {
    enum Change { case focus, press, release }

    static let scale = DetailActionButton.detailsFocusScale
    private static let options: UIView.AnimationOptions = [
        .beginFromCurrentState, .overrideInheritedDuration, .overrideInheritedCurve, .allowUserInteraction
    ]

    static func white(_ lit: Bool, _ changes: @escaping () -> Void) {
        if lit {
            UIView.animate(withDuration: 0.15, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0,
                           options: options, animations: changes)
        } else {
            UIView.animate(withDuration: 0.15, delay: 0, options: options.union(.curveLinear), animations: changes)
        }
    }

    static func size(_ change: Change, _ changes: @escaping () -> Void) {
        if change == .press {
            UIView.animate(withDuration: DetailActionButton.pressInTime, delay: 0,
                           options: options.union(.curveEaseOut), animations: changes)
        } else {
            UIView.animate(withDuration: change == .focus ? Motion.focusDuration : 0.3, delay: 0,
                           usingSpringWithDamping: 1, initialSpringVelocity: 0, options: options, animations: changes)
        }
    }

    static func lift(_ view: UIView) {
        liftShadow(view)
        view.layer.shadowOpacity = 0.35
    }
}

/// Above the title: Skip Intro and where it ends. Opposite it: the next
/// episode as a card with its picture. Glass at rest; focused white with dark
/// content, 12 pt wider.
/// The controller takes its Select: no button, so nothing fires twice.
final class PlayerPrompt: UIView {
    private static let pillHeight: CGFloat = 88
    private static let pillPadding: CGFloat = 44
    /// Level with the buttons' feet.
    static let bottom: CGFloat = 172
    private var shift: CGFloat = 0
    private static let cardWidth: CGFloat = 420
    private static let cardPadding: CGFloat = 16
    private static let pictureHeight: CGFloat = (cardWidth - cardPadding * 2) * 9 / 16

    var takesFocus = false
    override var canBecomeFocused: Bool { takesFocus }

    private let glass = GlassBacking(RoundedRectangle(cornerRadius: SettingsMetrics.tallRowRadius, style: .continuous))
    private let platter = UIView()
    private let picture = UIImageView()
    private let heading = UILabel()
    private let detail = UILabel()
    private var isCard = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        alpha = 0
        platter.backgroundColor = .white
        platter.alpha = 0
        platter.layer.cornerCurve = .continuous
        platter.layer.cornerRadius = SettingsMetrics.tallRowRadius
        picture.contentMode = .scaleAspectFill
        picture.clipsToBounds = true
        picture.layer.cornerRadius = SettingsMetrics.tallRowRadius - Self.cardPadding
        picture.layer.cornerCurve = .continuous
        heading.font = .systemFont(ofSize: 25, weight: .medium)
        detail.font = .systemFont(ofSize: 24)
        for sub in [glass, platter, picture, heading, detail] as [UIView] { addSubview(sub) }
        restyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func showPill(_ text: String, detail second: String) {
        isCard = false
        heading.text = text
        detail.text = second
        picture.image = nil
        place()
    }

    func showCard(heading text: String, detail second: String, picture image: UIImage?) {
        isCard = true
        heading.text = text
        detail.text = second
        picture.image = image
        place()
    }

    func setHeading(_ text: String) { heading.text = text }

    /// Center, not transform: its transform is its focus.
    func setShift(_ shift: CGFloat) {
        center.y += shift - self.shift
        self.shift = shift
    }

    private func place() {
        guard let page = superview?.bounds else { return }
        transform = .identity
        let text = max(heading.intrinsicContentSize.width, detail.intrinsicContentSize.width)
        let size = isCard
            ? CGSize(width: Self.cardWidth, height: Self.cardPadding * 2 + Self.pictureHeight + 86)
            : CGSize(width: text + Self.pillPadding * 2, height: Self.pillHeight)
        frame = CGRect(x: 80, y: page.height - Self.bottom + shift - size.height, width: size.width, height: size.height)
        if isFocused { transform = focusGrowth }
        picture.isHidden = !isCard
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        glass.frame = bounds
        platter.frame = bounds
        guard isCard else {
            let width = bounds.width - Self.pillPadding * 2
            heading.frame = CGRect(x: Self.pillPadding, y: 12, width: width, height: 32)
            detail.frame = CGRect(x: Self.pillPadding, y: heading.frame.maxY, width: width, height: 32)
            return
        }
        let inset = Self.cardPadding
        let width = bounds.width - inset * 2
        picture.frame = CGRect(x: inset, y: inset, width: width, height: Self.pictureHeight)
        heading.frame = CGRect(x: inset, y: picture.frame.maxY + 12, width: width, height: 32)
        detail.frame = CGRect(x: inset, y: heading.frame.maxY + 2, width: width, height: 32)
    }

    /// In points, as a menu's rows: a share of a wide card is a big jump.
    private var focusGrowth: CGAffineTransform {
        let scale = (bounds.width + 12) / max(bounds.width, 1)
        return CGAffineTransform(scaleX: scale, y: scale)
    }

    private func restyle() {
        heading.textColor = isFocused ? UIColor.black.withAlphaComponent(0.85)
                                      : CueInk.ui(TextLevel.primary)
        detail.textColor = isFocused ? UIColor.black.withAlphaComponent(0.65)
                                     : CueInk.ui(TextLevel.secondary)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = isFocused
        focusChange(duration: 0.2) {
            self.platter.alpha = focused ? 1 : 0
            self.restyle()
            self.transform = focused ? self.focusGrowth : .identity
        }
    }
}
