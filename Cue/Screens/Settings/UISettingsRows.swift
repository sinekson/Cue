import SwiftUI

// MARK: Rows

/// What a page's row is (`UISettingsSection.rows`): built anew on every
/// change; the cards keep each row's view by its id and update it.
enum UISettingsRow {
    case link(Link)
    case choice(Choice)
    case actions(Actions)
    case info(id: String? = nil, title: String, value: String)
    case note(String)
    /// A SwiftUI piece (the taste's columns, a profile's header).
    case hosted(Hosted)
    /// Tiles to pick from, ten across under their kinds' names (avatars).
    case tiles(Tiles)
    /// A profile's top row: the avatar to press, its name,
    /// its actions as round buttons.
    case profile(Profile)

    struct Profile {
        let id: String
        /// Changes when the avatar does.
        let key: String
        let title: String
        let detail: String
        /// Going away (deleted when the page is left): faded, as a removed row.
        var dimmed = false
        let avatar: () -> AnyView
        let onAvatar: () -> Void
        let actions: [SettingsAction]
    }

    struct Hosted {
        let id: String
        /// Changes when the piece does.
        let key: String
        /// Only to read: in the well with rows to read.
        var readOnly = false
        let view: () -> AnyView
    }

    struct Tiles {
        let id: String
        let groups: [(name: String, tiles: [Tile])]
    }

    struct Tile {
        enum Face {
            case colour(hex: String, initial: String)
            case avatar(url: String, name: String)
        }
        let id: String
        let face: Face
        let chosen: Bool
        let action: () -> Void
    }

    /// A row that opens a page (a chevron) or does something (none).
    struct Link {
        let id: String
        let title: String
        var description: String? = nil
        var value: String? = nil
        var leading: Leading? = nil
        var danger = false
        var chevron = true
        /// Its button opens a list to pick from (`SettingsDropdown`), not a
        /// page: a chevron pointing down.
        var dropdown = false
        let action: () -> Void
    }

    /// Two or three choices on the row (`SettingsChoiceRow`).
    struct Choice {
        let id: String
        let title: String
        var description: String? = nil
        let options: [SettingsOption]
        let selection: String
        let onPick: (String) -> Void
    }

    /// A list item with its actions on it as round buttons (`ActionListRow`).
    struct Actions {
        let id: String
        var leading: Leading? = nil
        let title: String
        let detail: String
        var dimmed = false
        let actions: [SettingsAction]
        /// This row is lifted / any row is.
        var moving = false
        var anyMoving = false
        /// Dropped, how far it went (rows, + down): the store moves once.
        var onMove: (Int) -> Void = { _ in }
        var onDrop: () -> Void = {}
    }

    /// A picture before the name, drawn in SwiftUI; `key` says when it
    /// changed.
    struct Leading {
        let key: String
        var size = CGSize(width: 56, height: 56)
        var view: (() -> AnyView)? = nil
        /// A title's poster, small, drawn in UIKit (a long list: a SwiftUI
        /// host each was too heavy).
        var poster: String? = nil

        static func poster(_ url: String?) -> Leading {
            Leading(key: url ?? "none", size: CGSize(width: 44, height: 66), poster: url ?? "")
        }
    }

    var id: String {
        switch self {
        case .link(let row): row.id
        case .choice(let row): row.id
        case .actions(let row): row.id
        case .info(let id, let title, _): id ?? ("info." + title)
        case .note(let text): "note." + text
        case .hosted(let row): row.id
        case .tiles(let row): row.id
        case .profile(let row): row.id
        }
    }

    var onlyToRead: Bool {
        switch self {
        case .info: true
        case .hosted(let row): row.readOnly
        default: false
        }
    }

    /// On / Off as a choice row: Off first.
    static func onOff(id: String, title: String, description: String? = nil, isOn: Bool,
                      set: @escaping (Bool) -> Void) -> UISettingsRow {
        .choice(Choice(id: id, title: title, description: description,
                       options: [SettingsOption(id: "off", label: "Off"), SettingsOption(id: "on", label: "On")],
                       selection: isOn ? "on" : "off") { set($0 == "on") })
    }
}

/// A row's view: takes a new model of its kind (false: another kind, made
/// anew).
@MainActor protocol UISettingsRowView: UIView {
    func apply(_ row: UISettingsRow) -> Bool
}

/// A leading picture's view, remade only when its key changes.
@MainActor private final class UISettingsLeadingView {
    private(set) var view: UISettingsHosted?
    private(set) var poster: UIView?
    private var key: String?
    private var size: CGSize = .zero

    /// The picture's view, whichever kind.
    var shown: UIView? { view ?? poster }

    /// A poster: 6 pt corners, a faint edge, a faint fill while it loads.
    private func posterView(size: CGSize) -> UIView {
        let frame = UIView()
        frame.translatesAutoresizingMaskIntoConstraints = false
        frame.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        frame.layer.cornerRadius = 6
        frame.layer.cornerCurve = .continuous
        frame.layer.borderWidth = 1
        frame.layer.borderColor = UIColor.white.withAlphaComponent(0.15).cgColor
        frame.clipsToBounds = true
        let image = UIImageView()
        image.contentMode = .scaleAspectFill
        image.translatesAutoresizingMaskIntoConstraints = false
        frame.addSubview(image)
        NSLayoutConstraint.activate([
            frame.widthAnchor.constraint(equalToConstant: size.width),
            frame.heightAnchor.constraint(equalToConstant: size.height),
            image.leadingAnchor.constraint(equalTo: frame.leadingAnchor),
            image.trailingAnchor.constraint(equalTo: frame.trailingAnchor),
            image.topAnchor.constraint(equalTo: frame.topAnchor),
            image.bottomAnchor.constraint(equalTo: frame.bottomAnchor),
        ])
        frame.bringSubviewToFront(image)
        return frame
    }

    /// The view for this picture: the same one while its key holds.
    func update(_ leading: UISettingsRow.Leading?, dimmed: Bool, in stack: UIStackView) {
        guard let leading else {
            view?.removeFromSuperview()
            poster?.removeFromSuperview()
            view = nil
            poster = nil
            key = nil
            return
        }
        let wanted = leading.key + (dimmed ? ".dim" : "")
        guard wanted != key || leading.size != size else { return }
        key = wanted
        if let url = leading.poster {
            poster?.removeFromSuperview()
            view?.removeFromSuperview()
            view = nil
            let made = posterView(size: leading.size)
            UISettingsPicture.load(url.isEmpty ? nil : url, size: leading.size.height, into: made.subviews[0] as! UIImageView)
            made.alpha = 1
            (made.subviews[0] as! UIImageView).alpha = dimmed ? 0.4 : 1
            stack.insertArrangedSubview(made, at: 0)
            poster = made
            size = leading.size
            return
        }
        poster?.removeFromSuperview()
        poster = nil
        guard let make = leading.view else { return }
        let content = AnyView(make().saturation(dimmed ? 0 : 1)
            .frame(width: leading.size.width, height: leading.size.height))
        if let view, leading.size == size {
            view.set(content)
        } else {
            view?.removeFromSuperview()
            let made = UISettingsHosted(content, size: leading.size)
            stack.insertArrangedSubview(made, at: 0)
            view = made
        }
        size = leading.size
    }
}

/// The categories' row (`compact`: 9 pt above and below), the whole row
/// lit: the name, focused the lit plate, dark words; the one shown on the
/// flat grey while focus is in its settings. In the right column a link
/// is its name and a button instead (`Actions(link:)`).
final class UISettingsLinkRow: UIView, UISettingsRowView {
    private var model: UISettingsRow.Link
    private let compact: Bool
    private let title = UISettings.label(UISettings.textSize, .medium)
    private let detail = UISettings.label(UISettings.textSize, .regular, TextLevel.body)
    private let value = UISettings.label(UISettings.textSize, .regular, TextLevel.body)
    private let chevron = UIImageView(image: UISettings.symbol("chevron.right", 20)?.withRenderingMode(.alwaysTemplate))
    private let row = UIStackView()
    private let leading = UISettingsLeadingView()
    private lazy var plate = UISettingsPlate(row: self)
    private let tilt = FocusTilt()
    private var pressed = false
    /// The shown category (`compact` rows): the faint plate.
    var selected = false { didSet { if selected != oldValue { plate.show(lit: isFocused, faint: selected, animated: true) } } }
    var reachable: () -> Bool = { true }

    init(_ model: UISettingsRow.Link, compact: Bool = false) {
        self.model = model
        self.compact = compact
        super.init(frame: .zero)
        detail.numberOfLines = 2
        let text = UISettings.titleStack(title, detail, spacing: 2)
        let trailing = UIStackView(arrangedSubviews: [value, chevron])
        trailing.axis = .horizontal
        trailing.spacing = 12
        trailing.alignment = .center
        let spacer = UIView()
        spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 24 - 2 * 16).isActive = true
        row.addArrangedSubview(text)
        row.addArrangedSubview(spacer)
        row.addArrangedSubview(trailing)
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 16
        text.setContentHuggingPriority(.required, for: .horizontal)
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        trailing.setContentHuggingPriority(.required, for: .horizontal)
        trailing.setContentCompressionResistancePriority(.required, for: .horizontal)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        let vertical: CGFloat = compact ? 9 : UISettings.rowVertical
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: UISettings.rowInset),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -UISettings.rowInset),
            row.topAnchor.constraint(equalTo: topAnchor, constant: vertical),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -vertical),
        ])
        configure()
    }

    required init?(coder: NSCoder) { fatalError() }

    func apply(_ row: UISettingsRow) -> Bool {
        guard case .link(let model) = row else { return false }
        self.model = model
        configure()
        return true
    }

    /// The shown category, or the current choice of a list: the flat grey.

    private func configure() {
        plate.show(lit: isFocused, faint: selected, animated: window != nil)
        title.text = model.title
        detail.text = model.description
        detail.isHidden = (model.description ?? "").isEmpty
        value.text = model.value
        value.isHidden = (model.value ?? "").isEmpty
        chevron.isHidden = !model.chevron
        leading.update(model.leading, dimmed: false, in: row)
        paint(isFocused)
    }

    private func paint(_ lit: Bool) {
        title.textColor = model.danger ? .systemRed : lit ? .black : CueInk.ui(TextLevel.primary)
        let quiet = lit ? UISettings.quietOnPlate : CueInk.ui(TextLevel.body)
        detail.textColor = quiet
        value.textColor = quiet
        chevron.tintColor = quiet
    }

    override var canBecomeFocused: Bool { reachable() }

    override func layoutSubviews() {
        super.layoutSubviews()
        plate.layout()
    }

    private func updateLift() {
        let scale: CGFloat = isFocused && !pressed ? 1.02 : 1
        if pressed {
            UIView.animate(withDuration: DetailActionButton.pressInTime, delay: 0,
                           options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                self.transform = .identity
            }
            return
        }
        UIView.animate(springDuration: 0.22, bounce: 0, initialSpringVelocity: 0, delay: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.transform = scale == 1 ? .identity : CGAffineTransform(scaleX: scale, y: scale)
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        guard focused || context.previouslyFocusedView === self else { return }
        if !focused { pressed = false }
        plate.show(lit: focused, faint: selected, animated: true)
        UIView.transition(with: self, duration: 0.12, options: [.transitionCrossDissolve, .beginFromCurrentState,
                                                                .allowUserInteraction]) {
            self.paint(focused)
        }
        updateLift()
        tilt.setActive(focused, on: self, target: self, style: .row)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { $0.type == .select }) else { return super.pressesBegan(presses, with: event) }
        pressed = true
        updateLift()
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { $0.type == .select }) else { return super.pressesEnded(presses, with: event) }
        pressed = false
        updateLift()
        model.action()
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if pressed {
            pressed = false
            updateLift()
        }
        super.pressesCancelled(presses, with: event)
    }
}

/// A row: its name over its line at the left, its controls at the right,
/// the rows' insets; coming in from another row, a guide over it sends
/// focus to the control it prefers (`entry`): SwiftUI's `focusSection`.
class UISettingsControlRow: UIView {
    let title = UISettings.label(UISettings.textSize, .medium)
    let detail = UISettings.label(UISettings.textSize, .regular, TextLevel.body)
    let controls = UIStackView()
    let row = UIStackView()
    let text: UIStackView
    private let guide = UIFocusGuide()

    init(spacing: CGFloat, textSpacing: CGFloat) {
        text = UISettings.titleStack(title, detail, spacing: textSpacing)
        super.init(frame: .zero)
        controls.axis = .horizontal
        controls.spacing = spacing
        controls.alignment = .center
        row.addArrangedSubview(text)
        row.addArrangedSubview(controls)
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 24
        text.setContentHuggingPriority(.defaultLow, for: .horizontal)
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        controls.setContentHuggingPriority(.required, for: .horizontal)
        controls.setContentCompressionResistancePriority(.required, for: .horizontal)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        addLayoutGuide(guide)
        guide.preferredFocusEnvironments = [self]
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: UISettings.rowInset),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -UISettings.rowInset),
            row.topAnchor.constraint(equalTo: topAnchor, constant: UISettings.rowVertical),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -UISettings.rowVertical),
            guide.leadingAnchor.constraint(equalTo: leadingAnchor),
            guide.trailingAnchor.constraint(equalTo: trailingAnchor),
            guide.topAnchor.constraint(equalTo: topAnchor),
            guide.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Where focus goes coming into the row.
    var entry: UIView? { nil }

    override var preferredFocusEnvironments: [UIFocusEnvironment] { entry.map { [$0] } ?? [] }

    var holdsFocus: Bool { UISettings.focusedView(in: self)?.isDescendant(of: self) ?? false }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        // The guide only from outside: inside, it would catch every move.
        guide.isEnabled = !(context.nextFocusedView?.isDescendant(of: self) ?? false)
    }
}

/// Two or three choices on their row (`SettingsChoiceRow`): the pills 12
/// apart; coming in only the chosen one takes focus; the line under the
/// name says what the focused choice means, else the chosen one's.
final class UISettingsChoiceRow: UISettingsControlRow, UISettingsRowView {
    private var model: UISettingsRow.Choice
    private var pills: [UISettingsChoicePill] = []
    private var focusedOption: String?

    init(_ model: UISettingsRow.Choice) {
        self.model = model
        super.init(spacing: 12, textSpacing: 4)
        for option in model.options {
            let pill = UISettingsChoicePill(text: option.label)
            pill.reachable = { [weak self, weak pill] in (pill?.chosen ?? false) || (self?.holdsFocus ?? false) }
            pills.append(pill)
            controls.addArrangedSubview(pill)
        }
        configure()
    }

    required init?(coder: NSCoder) { fatalError() }

    func apply(_ row: UISettingsRow) -> Bool {
        guard case .choice(let model) = row, model.options.map(\.id) == self.model.options.map(\.id) else { return false }
        self.model = model
        configure()
        return true
    }

    private func configure() {
        title.text = model.title
        for (pill, option) in zip(pills, model.options) {
            pill.label.text = option.label
            pill.chosen = option.id == model.selection
            pill.onSelect = { [weak self] in
                guard let self else { return }
                self.model.onPick(option.id)
            }
        }
        let shown = model.options.first { $0.id == (focusedOption ?? model.selection) }
        detail.text = shown?.detail ?? model.description ?? ""
    }

    override var entry: UIView? { pills.first(where: \.chosen) ?? pills.first }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let index = pills.firstIndex { $0 === context.nextFocusedView }
        focusedOption = index.map { model.options[$0].id }
        configure()
    }
}

/// A list item with its actions on the row as round buttons, 14 apart
/// (`ActionListRow`): its picture, name over detail; dimmed (removed, to
/// undo) its words and picture faded; lifted to move, the faint plate, a
/// shadow outside it, 2 % larger, Up and Down moving it.
final class UISettingsActionRow: UISettingsControlRow, UISettingsRowView {
    private var model: UISettingsRow.Actions
    private var buttons: [String: UISettingsRoundButton] = [:]
    private let leading = UISettingsLeadingView()
    private lazy var plate = UISettingsPlate(row: self)

    init(_ model: UISettingsRow.Actions) {
        self.model = model
        super.init(spacing: 14, textSpacing: 2)
        row.spacing = 18
        text.spacing = 2
        configure()
    }

    required init?(coder: NSCoder) { fatalError() }

    func apply(_ row: UISettingsRow) -> Bool {
        let model: UISettingsRow.Actions
        switch row {
        case .actions(let actions): model = actions
        case .link(let link): model = .init(link: link)
        default: return false
        }
        let wasMoving = self.model.moving
        self.model = model
        configure()
        if wasMoving != model.moving {
            lift(model.moving)
            moveGuides.forEach { $0.isEnabled = model.moving }
        }
        return true
    }

    private func configure() {
        title.text = model.title
        detail.text = model.detail
        detail.isHidden = model.detail.isEmpty
        let fade: CGFloat = model.dimmed ? 0.6 : 1
        title.alpha = fade
        detail.alpha = fade
        leading.update(model.leading, dimmed: model.dimmed, in: row)
        leading.view?.alpha = fade
        if let picture = leading.shown { row.setCustomSpacing(18, after: picture) }
        // The buttons by their key: focus stays on one as it turns.
        var kept: [UISettingsRoundButton] = []
        for action in model.actions {
            let button = buttons[action.id] ?? UISettingsRoundButton()
            buttons[action.id] = button
            let icon = action.move && model.moving ? "checkmark" : action.icon
            button.set(icon: icon, danger: action.danger, nudge: action.nudge)
            button.set(words: action.spelled ? action.title : nil, trailing: action.trailing)
            button.accessibilityLabel = action.title
            button.onLitRow = false
            let moving = model.moving, anyMoving = model.anyMoving
            button.reachable = { !anyMoving || (action.move && moving) }
            button.onSelect = { [weak self] in
                guard let self else { return }
                if action.move, self.model.moving { self.drop() } else { action.action() }
            }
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

    /// The lifted row's shadow, outside the plate only: the chosen grey is
    /// see-through (white 55 % in light), a shadow under it greyed the row
    /// (read dirty, 2026-11-28).
    private lazy var liftShadow: CALayer = {
        let shadow = CALayer()
        shadow.shadowColor = UIColor.black.cgColor
        shadow.shadowRadius = 18
        shadow.shadowOffset = CGSize(width: 0, height: 9)
        shadow.shadowOpacity = 0.35
        shadow.opacity = 0
        let cut = CAShapeLayer()
        cut.fillRule = .evenOdd
        shadow.mask = cut
        layer.insertSublayer(shadow, at: 0)
        return shadow
    }()

    private func lift(_ up: Bool) {
        plate.show(lit: false, faint: up, animated: true)
        if up { layoutLiftShadow() }
        UIView.animate(springDuration: 0.18, bounce: 0, initialSpringVelocity: 0, delay: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.transform = up ? CGAffineTransform(scaleX: 1.02, y: 1.02) : .identity
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = liftShadow.presentation()?.opacity ?? liftShadow.opacity
        liftShadow.opacity = up ? 1 : 0
        fade.toValue = liftShadow.opacity
        fade.duration = 0.18
        liftShadow.add(fade, forKey: "lift")
    }

    private func layoutLiftShadow() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let plateRect = bounds.insetBy(dx: 0, dy: -UISettings.plateBleed)
        let shape = UIBezierPath(roundedRect: plateRect, cornerRadius: UISettings.plateRadius)
        liftShadow.frame = bounds
        liftShadow.shadowPath = shape.cgPath
        let cut = UIBezierPath(rect: plateRect.insetBy(dx: -80, dy: -80))
        cut.append(shape)
        (liftShadow.mask as? CAShapeLayer)?.path = cut.cgPath
        CATransaction.commit()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        plate.layout()
        if model.moving { layoutLiftShadow() }
    }

    /// Coming in: the button nearest the one focus leaves, across.
    override var entry: UIView? {
        let ordered = controls.arrangedSubviews.filter { $0.canBecomeFocused }
        guard let from = UISettings.focusedView(in: self), let window else { return ordered.last }
        let x = from.convert(CGPoint(x: from.bounds.midX, y: 0), to: window).x
        return ordered.min { abs($0.convert(CGPoint(x: $0.bounds.midX, y: 0), to: window).x - x)
            < abs($1.convert(CGPoint(x: $1.bounds.midX, y: 0), to: window).x - x) }
    }

    /// Lifted: Up and Down move the row (focus stays on its Move button),
    /// nothing else takes focus.
    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        guard model.moving else { return super.shouldUpdateFocus(in: context) }
        if context.focusHeading.contains(.up) { step(-1) }
        else if context.focusHeading.contains(.down) { step(1) }
        return false
    }

    /// It can be lifted, so others can pass it.
    var canMove: Bool { model.actions.contains(where: \.move) }

    /// One step a press: a click reaches both the press and the guides,
    /// and the engine asks again as the row moves. Only the card's views
    /// move while it's lifted (the page and the store wait for the drop:
    /// a rebuild, a save and a Nuvio push each step dropped frames).
    private var lastStep = Date.distantPast
    private var moved = 0
    private func step(_ by: Int) {
        guard Date().timeIntervalSince(lastStep) > 0.2 else { return }
        lastStep = Date()
        guard let card = sequence(first: superview, next: { $0?.superview }).compactMap({ $0 as? UISettingsCard }).first,
              card.shift(self, by: by) else { return }
        moved += by
        if let page = sequence(first: superview, next: { $0?.superview }).compactMap({ $0 as? UISettingsPageView }).first,
           let focused = UISettings.focusedView(in: self) {
            page.scrollTo(focused, animated: true)
        }
    }

    private func drop() {
        let by = moved
        moved = 0
        if by != 0 { model.onMove(by) }
        model.onDrop()
    }

    /// Lifted, a click Up or Down moves it (the engine has nowhere to go:
    /// nothing else can take focus); a swipe reaches `shouldUpdateFocus`
    /// through the guides above and below.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard model.moving else { return super.pressesBegan(presses, with: event) }
        if presses.contains(where: { $0.type == .upArrow }) { step(-1) }
        else if presses.contains(where: { $0.type == .downArrow }) { step(1) }
        else if !presses.contains(where: { $0.type == .menu }) { super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard model.moving else { return super.pressesEnded(presses, with: event) }
        if presses.contains(where: { $0.type == .menu }) { drop() }
        else if !presses.contains(where: { [.upArrow, .downArrow].contains($0.type) }) { super.pressesEnded(presses, with: event) }
    }

    private lazy var moveGuides: [UIFocusGuide] = {
        let up = UIFocusGuide(), down = UIFocusGuide()
        for guide in [up, down] {
            addLayoutGuide(guide)
            guide.preferredFocusEnvironments = [self]
            guide.isEnabled = false
        }
        NSLayoutConstraint.activate([
            up.leadingAnchor.constraint(equalTo: leadingAnchor), up.trailingAnchor.constraint(equalTo: trailingAnchor),
            up.bottomAnchor.constraint(equalTo: topAnchor, constant: -1), up.heightAnchor.constraint(equalToConstant: 40),
            down.leadingAnchor.constraint(equalTo: leadingAnchor), down.trailingAnchor.constraint(equalTo: trailingAnchor),
            down.topAnchor.constraint(equalTo: bottomAnchor, constant: 1), down.heightAnchor.constraint(equalToConstant: 40),
        ])
        return [up, down]
    }()
}

/// A row only to read: name and value, the value in the body's level.
final class UISettingsInfoRow: UIView, UISettingsRowView {
    private let title = UISettings.label(UISettings.textSize, .medium)
    private let value = UISettings.label(UISettings.textSize, .regular, TextLevel.body)

    init(title: String, value: String) {
        super.init(frame: .zero)
        let spacer = UIView()
        let row = UIStackView(arrangedSubviews: [self.title, spacer, self.value])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        self.title.setContentCompressionResistancePriority(.required, for: .horizontal)
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        self.value.setContentHuggingPriority(.required, for: .horizontal)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: UISettings.rowInset),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -UISettings.rowInset),
            row.topAnchor.constraint(equalTo: topAnchor, constant: UISettings.rowVertical),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -UISettings.rowVertical),
        ])
        set(title: title, value: value)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func set(title: String, value: String) {
        self.title.text = title
        self.value.text = value
    }

    func apply(_ row: UISettingsRow) -> Bool {
        guard case .info(_, let title, let value) = row else { return false }
        set(title: title, value: value)
        return true
    }
}

/// A line of text in a card (an empty list, how to get a key).
final class UISettingsNoteRow: UIView, UISettingsRowView {
    private let label = UISettings.label(UISettings.textSize, .regular, TextLevel.body)

    init(_ text: String) {
        super.init(frame: .zero)
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: UISettings.rowInset),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -UISettings.rowInset),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
        set(text)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func set(_ text: String) {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 6
        label.attributedText = NSAttributedString(string: text, attributes: [.paragraphStyle: style])
    }

    func apply(_ row: UISettingsRow) -> Bool {
        guard case .note(let text) = row else { return false }
        set(text)
        return true
    }
}

@MainActor
func makeSettingsRow(_ row: UISettingsRow, compact: Bool = false) -> UISettingsRowView {
    switch row {
    case .link(let model) where compact: UISettingsLinkRow(model, compact: true)
    case .link(let model): UISettingsActionRow(.init(link: model))
    case .choice(let model): UISettingsChoiceRow(model)
    case .actions(let model): UISettingsActionRow(model)
    case .info(_, let title, let value): UISettingsInfoRow(title: title, value: value)
    case .note(let text): UISettingsNoteRow(text)
    case .hosted(let model): UISettingsHostedRow(model)
    case .tiles(let model): UISettingsTileGridRow(model)
    case .profile(let model): UISettingsProfileRow(model)
    }
}

/// A picture for a UIKit row, from the app's cache, decoded at its size.
enum UISettingsPicture {
    @MainActor static func load(_ url: String?, size: CGFloat, into view: UIImageView) {
        view.accessibilityIdentifier = url
        guard let url else { view.image = nil; return }
        let key = RemoteImage.memoryKey(url, maxDimension: size, maxPixels: nil)
        if let hit = ImageCache.shared.image(for: key) { view.image = hit; return }
        view.image = nil
        Task { @MainActor [weak view] in
            _ = await ImageCache.shared.preload(url, maxDimension: size)
            guard let view, view.accessibilityIdentifier == url else { return }
            UIView.transition(with: view, duration: 0.2, options: .transitionCrossDissolve) {
                view.image = ImageCache.shared.image(for: key)
            }
        }
    }

    @MainActor static func loadAvatar(_ url: String?, into view: UIImageView, keepCurrent: Bool = false) {
        view.accessibilityIdentifier = url
        guard let url else { view.image = nil; return }
        let key = ProfileStore.avatarMemoryKey(url)
        if let hit = ImageCache.shared.image(for: key) { view.image = hit; return }
        if !keepCurrent { view.image = nil }
        Task { @MainActor [weak view] in
            _ = await ImageCache.shared.preload(url, maxPixels: ProfileStore.avatarPixelBudget)
            guard let view, view.accessibilityIdentifier == url else { return }
            UIView.transition(with: view, duration: 0.2, options: .transitionCrossDissolve) {
                view.image = ImageCache.shared.image(for: key)
            }
        }
    }
}

/// A SwiftUI piece in a card, as tall as it wants to be.
final class UISettingsHostedRow: UIView, UISettingsRowView {
    private let host: UIHostingController<AnyView>
    private var key: String

    /// Measured at the card's width (SwiftUI's own intrinsic size came
    /// out zero for pieces that fill their width).
    private var height: CGFloat = 0
    private var measuredWidth: CGFloat = 0

    init(_ model: UISettingsRow.Hosted) {
        host = UIHostingController(rootView: model.view())
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        key = model.key
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        addSubview(host.view)
    }

    required init?(coder: NSCoder) { fatalError() }

    func apply(_ row: UISettingsRow) -> Bool {
        guard case .hosted(let model) = row else { return false }
        if model.key != key {
            key = model.key
            host.rootView = model.view()
            measuredWidth = 0
            setNeedsLayout()
        }
        return true
    }

    private func measure(_ width: CGFloat) -> CGFloat {
        ceil(host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: height > 0 ? height : measure(1200))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width > 0, bounds.width != measuredWidth {
            measuredWidth = bounds.width
            let measured = measure(bounds.width)
            if abs(measured - height) > 0.5 {
                height = measured
                invalidateIntrinsicContentSize()
            }
        }
        host.view.frame = bounds
    }
}

/// One tile to pick: a colour with the initial on it, or an avatar over
/// its name; focused the rows' lit glass, chosen the faint one, 4 pt in
/// from its room either side, 16 pt corners.
/// A tile in a grid of tiles (the page scrolls by its lines).
protocol UISettingsGridTile: UIView {
    /// The one picked (a grid opens on it).
    var chosen: Bool { get }
}

extension UISettingsGridTile {
    var chosen: Bool { false }
}

final class UISettingsTile: UIView, UISettingsGridTile {
    private var model: UISettingsRow.Tile
    var chosen: Bool { model.chosen }
    private let picture = UIImageView()
    private let initial = UILabel()
    private let name = UISettings.label(23, .medium)
    private var lit: UISettingsHosted?
    private var faint: UISettingsHosted?
    private let tilt = FocusTilt()

    static let picture: CGFloat = 80
    static func height(_ face: UISettingsRow.Tile.Face) -> CGFloat {
        switch face {
        case .colour: 12 + picture + 12
        case .avatar: 12 + picture + 8 + ceil(UIFont.systemFont(ofSize: 23, weight: .medium).lineHeight) + 12
        }
    }

    init(_ model: UISettingsRow.Tile) {
        self.model = model
        super.init(frame: .zero)
        picture.clipsToBounds = true
        picture.contentMode = .scaleAspectFill
        picture.layer.cornerRadius = Self.picture / 2
        picture.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        initial.font = .systemFont(ofSize: 36, weight: .heavy)
        initial.textColor = .white
        initial.textAlignment = .center
        name.textAlignment = .center
        name.adjustsFontSizeToFitWidth = true
        name.minimumScaleFactor = 0.9
        for view in [picture, initial, name] as [UIView] { addSubview(view) }
        configure(loading: true)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(_ model: UISettingsRow.Tile) {
        self.model = model
        configure(loading: false)
    }

    private func configure(loading: Bool) {
        switch model.face {
        case .colour(let hex, let letter):
            picture.backgroundColor = UIColor(Color(profileHex: hex))
            initial.text = letter
            initial.isHidden = false
            name.isHidden = true
        case .avatar(let url, let title):
            if loading { UISettingsPicture.loadAvatar(url, into: picture) }
            initial.isHidden = true
            name.isHidden = false
            name.text = title
        }
        paint()
        show(animated: !loading)
    }

    private func paint() {
        name.textColor = isFocused ? .black : CueInk.ui(TextLevel.primary)
    }

    private func plate(_ focused: Bool) -> UISettingsHosted {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let view = UISettingsHosted(focused ? AnyView(GlassHighlight(focused: true, shape: shape))
                                            : AnyView(shape.fill(FlatControl.selected)))
        view.alpha = 0
        insertSubview(view, at: 0)
        view.frame = bounds.insetBy(dx: 4, dy: 0)
        return view
    }

    private func show(animated: Bool) {
        if isFocused, lit == nil { lit = plate(true) }
        if model.chosen, faint == nil { faint = plate(false) }
        let change = {
            self.lit?.alpha = self.isFocused ? 1 : 0
            self.faint?.alpha = self.model.chosen && !self.isFocused ? 1 : 0
            self.paint()
        }
        if animated {
            UIView.animate(withDuration: 0.12, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                           animations: change)
        } else {
            change()
        }
    }

    override var canBecomeFocused: Bool { true }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = Self.picture
        picture.frame = CGRect(x: (bounds.width - side) / 2, y: 12, width: side, height: side)
        initial.frame = picture.frame
        name.frame = CGRect(x: 6, y: picture.frame.maxY + 8, width: bounds.width - 12,
                            height: ceil(name.font.lineHeight))
        for plate in [lit, faint].compactMap({ $0 }) { plate.frame = bounds.insetBy(dx: 4, dy: 0) }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        guard context.nextFocusedView === self || context.previouslyFocusedView === self else { return }
        show(animated: true)
        tilt.setActive(isFocused, on: self, target: self, style: .card)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { $0.type == .select }) else { return super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { $0.type == .select }) else { return super.pressesEnded(presses, with: event) }
        model.action()
    }
}

/// Tiles to pick from: each kind under its name (24 pt semibold,
/// tertiary), ten across, 6 apart, lines 12 apart.
final class UISettingsTileGridRow: UIView, UISettingsRowView {
    private var model: UISettingsRow.Tiles
    private var tiles: [String: UIView] = [:]
    private var labels: [UILabel] = []
    private var shape: [String] = []
    static let across = 10
    static let gap: CGFloat = 6
    static let lineGap: CGFloat = 12
    private var height: CGFloat = 0

    init(_ model: UISettingsRow.Tiles) {
        self.model = model
        super.init(frame: .zero)
        build()
    }

    required init?(coder: NSCoder) { fatalError() }

    func apply(_ row: UISettingsRow) -> Bool {
        guard case .tiles(let model) = row else { return false }
        self.model = model
        build()
        return true
    }

    private func build() {
        let ids = model.groups.flatMap { [$0.name] + $0.tiles.map(\.id) }
        if ids != shape {
            shape = ids
            tiles.values.forEach { $0.removeFromSuperview() }
            labels.forEach { $0.removeFromSuperview() }
            tiles = [:]
            labels = []
            for group in model.groups {
                let label = UISettings.label(UISettings.textSize, .semibold, TextLevel.tertiary)
                label.text = group.name
                labels.append(label)
                addSubview(label)
                for tile in group.tiles {
                    let view = UISettingsTile(tile)
                    tiles[tile.id] = view
                    addSubview(view)
                }
            }
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        } else {
            for group in model.groups {
                for tile in group.tiles {
                    (tiles[tile.id] as? UISettingsTile)?.update(tile)
                }
            }
        }
    }

    private var labelHeight: CGFloat { 12 + ceil(UIFont.systemFont(ofSize: UISettings.textSize, weight: .semibold).lineHeight) + 4 }

    private func measure(width: CGFloat, place: Bool) -> CGFloat {
        let tileWidth = (width - CGFloat(Self.across - 1) * Self.gap) / CGFloat(Self.across)
        var y: CGFloat = 0
        for (index, group) in model.groups.enumerated() {
            if place, labels.indices.contains(index) {
                labels[index].frame = CGRect(x: UISettings.rowInset, y: y + 12, width: width - UISettings.rowInset,
                                             height: labelHeight - 16)
            }
            y += labelHeight
            guard let first = group.tiles.first else { continue }
            let tileHeight = UISettingsTile.height(first.face)
            for (i, tile) in group.tiles.enumerated() {
                let line = i / Self.across, column = i % Self.across
                if place {
                    tiles[tile.id]?.frame = CGRect(x: CGFloat(column) * (tileWidth + Self.gap),
                                                   y: y + CGFloat(line) * (tileHeight + Self.lineGap),
                                                   width: tileWidth, height: tileHeight)
                }
            }
            let lines = (group.tiles.count + Self.across - 1) / Self.across
            y += CGFloat(lines) * tileHeight + CGFloat(max(0, lines - 1)) * Self.lineGap
        }
        return y + 12
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: bounds.width > 0 ? height : measure(width: 1200, place: false))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let measured = measure(width: bounds.width, place: true)
        if abs(measured - height) > 0.5 {
            height = measured
            invalidateIntrinsicContentSize()
        }
    }
}

extension UISettingsRow.Actions {
    /// A row that opens a page or asks for a value, as its name and one
    /// button (decided 2026-12-02; the whole row lit was before): the value
    /// and a chevron in it ("English ›"), a round chevron with no value;
    /// a value set in place (Name) with a pencil.
    init(link: UISettingsRow.Link) {
        let value = (link.value ?? "").isEmpty ? nil : link.value
        let symbol = link.dropdown ? "chevron.down" : link.chevron ? "chevron.right" : "pencil"
        let button = SettingsAction(title: value ?? link.title, icon: symbol, key: "go",
                                    spelled: value != nil, trailing: value == nil ? nil : symbol,
                                    action: link.action)
        self.init(id: link.id, leading: link.leading, title: link.title, detail: link.description ?? "",
                  actions: [button])
    }
}

/// A row's list to pick from (languages, a profile to copy from): the
/// menus' glass panel under its button, the current one checked; a pick
/// closes it (an options page of lit rows was before, 2026-12-02).
@MainActor
enum SettingsDropdown {
    static func open(from view: UIView, _ options: [SettingsOption], selection: String, onPick: @escaping (String) -> Void) {
        guard let button = UISettings.focusedView(in: view) else { return }
        let entries = options.map { option in
            MenuEntry(title: option.label, icon: "", checked: option.id == selection) { onPick(option.id) }
        }
        HoldMenu.shared.open(HoldMenuRequest(entries: entries, anchor: button.convert(button.bounds, to: nil), below: true))
    }
}
