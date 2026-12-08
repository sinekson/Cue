import SwiftUI

// MARK: - Settings 2 in UIKit (2026-11-23)

/// Settings 2's look in UIKit, value for value with the SwiftUI parts it
/// replaces: the cards' fill and corners, the rows' insets, the pills' and
/// round buttons' focus (the white in 0.15 s on a spring, out 0.15 s
/// linear, grown 10 % on focus's 0.3 s spring, a press back to the resting
/// size), the rows' plate (the glass, lit, 0.12 s).
enum UISettings {
    static let textSize: CGFloat = 24
    /// The words from the card's edge, and a plate's inset from it.
    static let textInset = CardSettingsRow.textInset
    static let plateInset = CardSettingsRow.plateInset
    static let plateBleed = CardSettingsRow.plateBleed
    static let rowInset = textInset - plateInset
    static let rowVertical: CGFloat = 14
    static let lift = DetailActionButton.detailsFocusScale
    /// A section's label's room over its card.
    static let labelRoom = CardSettingsSection.labelRoom
    static let sectionGap: CGFloat = 40
    /// Between two rows: a hairline 4 pt either side; beside the well of
    /// rows only to read, room for its bleed and a plate's.
    static let hairlineRoom: CGFloat = 9
    static var wellGap: CGFloat { 2 * plateBleed + plateInset }
    static let plateRadius = Spotlight.cornerRadius - CardSettingsRow.plateInset
    static var cardFill: UIColor { CueInk.uiFill(dark: 0.07, light: 0.24) }
    static var restFill: UIColor { CueInk.uiFill(dark: 0.13, light: 0.32) }
    static var selectedFill: UIColor { CueInk.uiFill(dark: 0.28, light: 0.55) }
    static var hairline: UIColor { CueInk.ui(0.10) }
    static var quietOnPlate: UIColor { UIColor.black.withAlphaComponent(0.6) }

    static func label(_ size: CGFloat = textSize, _ weight: UIFont.Weight = .regular,
                      _ level: CGFloat = TextLevel.primary) -> UILabel {
        let label = UILabel()
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = CueInk.ui(level)
        label.adjustsFontForContentSizeCategory = false
        return label
    }

    /// A row's name over its line.
    static func titleStack(_ title: UILabel, _ detail: UILabel, spacing: CGFloat) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: [title, detail])
        stack.axis = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }

    static func symbol(_ name: String, _ size: CGFloat, _ weight: UIImage.SymbolWeight = .semibold) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: weight))
    }

    /// The view focus is on now, if any.
    @MainActor static func focusedView(in view: UIView) -> UIView? {
        view.window?.windowScene?.focusSystem?.focusedItem as? UIView
    }
}

// MARK: Parts

/// A SwiftUI view inside a UIKit row (an avatar, a rating's mark, a
/// poster, the glass plate): not hit-testable, no safe area.
final class UISettingsHosted: UIView {
    private let host: UIHostingController<AnyView>

    init(_ view: AnyView, size: CGSize? = nil) {
        host = UIHostingController(rootView: view)
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        addSubview(host.view)
        if let size {
            translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: size.width),
                                         heightAnchor.constraint(equalToConstant: size.height)])
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(_ view: AnyView) { host.rootView = view }

    override func layoutSubviews() {
        super.layoutSubviews()
        host.view.frame = bounds
    }
}

/// A row's plate: the glass (`GlassHighlight`), lit for focus, faint for
/// the shown category or a lifted row (flat, the chosen grey); concentric with the card, past its
/// row by the bleed above and below.
final class UISettingsPlate {
    private weak var row: UIView?
    private var lit: UISettingsHosted?
    private var faint: UISettingsHosted?

    init(row: UIView) { self.row = row }

    private func make(_ focused: Bool) -> UISettingsHosted {
        let shape = RoundedRectangle(cornerRadius: UISettings.plateRadius, style: .continuous)
        // The shown one flat, the pills' chosen grey: as glass it read raised
        // beside the focus.
        let view = UISettingsHosted(focused ? AnyView(GlassHighlight(focused: true, shape: shape))
                                            : AnyView(shape.fill(FlatControl.selected)))
        view.alpha = 0
        row?.insertSubview(view, at: 0)
        return view
    }

    func layout() {
        guard let row else { return }
        let frame = row.bounds.insetBy(dx: 0, dy: -UISettings.plateBleed)
        lit?.frame = frame
        faint?.frame = frame
    }

    /// Glass only where it shows: made the first time it's wanted.
    func show(lit on: Bool, faint faintOn: Bool, animated: Bool) {
        if on, lit == nil { lit = make(true); layout() }
        if faintOn, faint == nil { faint = make(false); layout() }
        let change = {
            self.lit?.alpha = on ? 1 : 0
            self.faint?.alpha = faintOn && !on ? 1 : 0
        }
        if animated {
            UIView.animate(withDuration: 0.12, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                           animations: change)
        } else {
            change()
        }
    }
}

/// A focusable capsule or circle: its resting face (nothing, the grey of
/// the chosen one, or the rest fill), the white platter with its shadow
/// fading in and out over it, grown on focus, back to size on a press.
class UISettingsPill: UIView {
    let platter = UIView()
    let white = UIView()
    var onSelect: () -> Void = {}
    /// While false, focus passes it by (a choice row's pills but the
    /// chosen one, coming into the row; the other buttons while a row is
    /// lifted).
    var reachable: () -> Bool = { true }
    private let tilt = FocusTilt()

    override init(frame: CGRect) {
        super.init(frame: frame)
        platter.isUserInteractionEnabled = false
        white.isUserInteractionEnabled = false
        white.backgroundColor = .white
        white.alpha = 0
        white.layer.shadowColor = UIColor.black.cgColor
        white.layer.shadowOpacity = 0.35
        white.layer.shadowRadius = 12
        white.layer.shadowOffset = CGSize(width: 0, height: 6)
        addSubview(platter)
        addSubview(white)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var canBecomeFocused: Bool { reachable() }

    override func layoutSubviews() {
        super.layoutSubviews()
        for view in [platter, white] {
            view.bounds = CGRect(origin: .zero, size: bounds.size)
            view.center = CGPoint(x: bounds.midX, y: bounds.midY)
            view.layer.cornerRadius = bounds.height / 2
        }
        white.layer.shadowPath = UIBezierPath(roundedRect: CGRect(origin: .zero, size: bounds.size),
                                              cornerRadius: bounds.height / 2).cgPath
    }

    /// Words and symbols in their focused or resting colour.
    func styleContent(focused: Bool) {}

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        guard focused || context.previouslyFocusedView === self else { return }
        tilt.setActive(focused, on: self, target: self, style: .pill)
        if focused {
            UIView.animate(springDuration: 0.15, bounce: 0, initialSpringVelocity: 0, delay: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction]) { self.white.alpha = 1 }
        } else {
            UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .curveLinear]) {
                self.white.alpha = 0
            }
        }
        UIView.transition(with: self, duration: 0.15, options: [.transitionCrossDissolve, .beginFromCurrentState,
                                                                .allowUserInteraction]) {
            self.styleContent(focused: focused)
        }
        UIView.animate(springDuration: Motion.focusDuration, bounce: 0, initialSpringVelocity: 0, delay: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.transform = focused ? CGAffineTransform(scaleX: UISettings.lift, y: UISettings.lift) : .identity
        }
    }

    // A press: back to the resting size (0.1 s), up again on release.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { $0.type == .select }) else { return super.pressesBegan(presses, with: event) }
        UIView.animate(withDuration: 0.1, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut]) {
            self.transform = .identity
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { $0.type == .select }) else { return super.pressesEnded(presses, with: event) }
        settle()
        onSelect()
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { $0.type == .select }) else { return super.pressesCancelled(presses, with: event) }
        settle()
    }

    private func settle() {
        UIView.animate(withDuration: 0.1, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut]) {
            self.transform = self.isFocused ? CGAffineTransform(scaleX: UISettings.lift, y: UISettings.lift) : .identity
        }
    }
}

/// A choice's pill: its word, 23 pt medium, 20 pt either side, 48 tall;
/// the chosen one on the selected grey.
final class UISettingsChoicePill: UISettingsPill {
    let label = UISettings.label(23, .medium)
    var chosen = false {
        didSet {
            platter.backgroundColor = chosen ? UISettings.selectedFill : .clear
            styleContent(focused: isFocused)
        }
    }

    init(text: String) {
        super.init(frame: .zero)
        label.text = text
        label.textAlignment = .center
        addSubview(label)
        styleContent(focused: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func styleContent(focused: Bool) {
        label.textColor = focused ? .black : CueInk.ui(chosen ? TextLevel.primary : TextLevel.secondary)
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: ceil(label.intrinsicContentSize.width) + 40, height: 48)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = CGRect(origin: .zero, size: bounds.size).insetBy(dx: 20, dy: 0)
    }
}

/// A round button: 52 pt, the rest fill, its symbol 21 pt semibold (red
/// for what no menu undoes), nudged where a symbol is lopsided.
final class UISettingsRoundButton: UISettingsPill {
    let symbol = UIImageView()
    /// Words in place of the symbol: a capsule as tall, 22 pt in each side.
    private let words = UISettings.label(23, .medium)
    /// A small symbol after the words (a chevron, a pencil).
    private let after = UIImageView()
    private static let afterGap: CGFloat = 10
    private(set) var danger = false
    private var nudge: CGFloat = 0
    /// Lit row (a lifted one): no fill, the symbol dimmer.
    var onLitRow = false { didSet { platter.alpha = onLitRow ? 0 : 1; styleContent(focused: isFocused) } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        platter.backgroundColor = UISettings.restFill
        symbol.contentMode = .center
        addSubview(symbol)
        words.textAlignment = .center
        words.isHidden = true
        addSubview(words)
        after.contentMode = .center
        after.isHidden = true
        addSubview(after)
    }

    /// The title in words instead of the symbol (`SettingsAction.spelled`).
    func set(words text: String?, trailing: String? = nil) {
        let image = text == nil ? nil : trailing.flatMap { UISettings.symbol($0, 18)?.withRenderingMode(.alwaysTemplate) }
        guard words.text != text || words.isHidden != (text == nil) || after.image != image else { return }
        words.text = text
        words.isHidden = text == nil
        symbol.isHidden = text != nil
        after.image = image
        after.isHidden = image == nil
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    private var afterWidth: CGFloat { after.isHidden ? 0 : (after.image?.size.width ?? 0) + Self.afterGap }

    required init?(coder: NSCoder) { fatalError() }

    func set(icon: String, danger: Bool, nudge: CGFloat) {
        symbol.image = UISettings.symbol(icon, 21)?.withRenderingMode(.alwaysTemplate)
        self.danger = danger
        self.nudge = nudge
        styleContent(focused: isFocused)
        setNeedsLayout()
    }

    override func styleContent(focused: Bool) {
        symbol.tintColor = danger ? .systemRed : focused ? .black
            : onLitRow ? UISettings.quietOnPlate : CueInk.ui(TextLevel.primary)
        words.textColor = symbol.tintColor
        after.tintColor = symbol.tintColor
    }

    override var intrinsicContentSize: CGSize {
        words.isHidden ? CGSize(width: 52, height: 52)
            : CGSize(width: ceil(words.intrinsicContentSize.width) + 44 + ceil(afterWidth), height: 52)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        symbol.frame = CGRect(origin: CGPoint(x: nudge, y: 0), size: bounds.size)
        let inner = bounds.insetBy(dx: 22, dy: 0)
        words.frame = CGRect(x: inner.minX, y: 0, width: inner.width - afterWidth, height: bounds.height)
        after.frame = CGRect(x: words.frame.maxX + Self.afterGap, y: 0, width: max(afterWidth - Self.afterGap, 0), height: bounds.height)
    }
}

/// A profile's avatar to press: 120 pt, focused a white ring round it
/// (the pills' white, 6 pt past it) and grown as the pills.
final class UISettingsAvatarButton: UISettingsPill {
    private let avatar: UISettingsHosted
    private var key = ""
    static let size: CGFloat = 120
    static let ring: CGFloat = 6

    init() {
        avatar = UISettingsHosted(AnyView(EmptyView()))
        super.init(frame: .zero)
        platter.backgroundColor = .clear
        addSubview(avatar)
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(key: String, _ view: () -> AnyView) {
        guard key != self.key else { return }
        self.key = key
        avatar.set(AnyView(view().frame(width: Self.size, height: Self.size)))
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: Self.size + 2 * Self.ring, height: Self.size + 2 * Self.ring)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        avatar.frame = bounds.insetBy(dx: Self.ring, dy: Self.ring)
    }
}

/// A profile's top row (`UISettingsRow.Profile`): the avatar (Select:
/// change it), the name over what it is, its actions round buttons at the
/// end. Coming in: the nearest across.
final class UISettingsProfileRow: UISettingsControlRow, UISettingsRowView {
    private var model: UISettingsRow.Profile
    private let avatar = UISettingsAvatarButton()
    private var buttons: [String: UISettingsRoundButton] = [:]

    init(_ model: UISettingsRow.Profile) {
        self.model = model
        super.init(spacing: 14, textSpacing: 4)
        title.font = .systemFont(ofSize: 36, weight: .semibold)
        row.insertArrangedSubview(avatar, at: 0)
        row.setCustomSpacing(26, after: avatar)
        configure()
    }

    required init?(coder: NSCoder) { fatalError() }

    func apply(_ row: UISettingsRow) -> Bool {
        guard case .profile(let model) = row else { return false }
        self.model = model
        configure()
        return true
    }

    private func configure() {
        title.text = model.title
        detail.text = model.detail
        detail.isHidden = model.detail.isEmpty
        title.alpha = model.dimmed ? 0.6 : 1
        detail.alpha = title.alpha
        avatar.alpha = model.dimmed ? 0.4 : 1
        avatar.set(key: model.key, model.avatar)
        avatar.onSelect = { [weak self] in self?.model.onAvatar() }
        let dimmed = model.dimmed
        avatar.reachable = { !dimmed }
        var kept: [UISettingsRoundButton] = []
        for action in model.actions {
            let button = buttons[action.id] ?? UISettingsRoundButton()
            buttons[action.id] = button
            button.set(icon: action.icon, danger: action.danger, nudge: action.nudge)
            button.accessibilityLabel = action.title
            button.onSelect = { action.action() }
            kept.append(button)
        }
        for (key, button) in buttons where !kept.contains(where: { $0 === button }) {
            button.removeFromSuperview()
            buttons[key] = nil
        }
        for (index, button) in kept.enumerated() where controls.arrangedSubviews.firstIndex(of: button) != index {
            controls.insertArrangedSubview(button, at: index)
        }
    }

    override var entry: UIView? {
        let ordered = ([avatar] + controls.arrangedSubviews).filter { $0.canBecomeFocused }
        guard let from = UISettings.focusedView(in: self), let window else { return avatar }
        let x = from.convert(CGPoint(x: from.bounds.midX, y: 0), to: window).x
        return ordered.min { abs($0.convert(CGPoint(x: $0.bounds.midX, y: 0), to: window).x - x)
            < abs($1.convert(CGPoint(x: $1.bounds.midX, y: 0), to: window).x - x) }
    }
}
