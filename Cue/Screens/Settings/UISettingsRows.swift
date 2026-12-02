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
    /// Capsule buttons side by side, centred, on no card (a wizard's
    /// Continue and Skip).
    case buttons(Buttons)
    /// Posters to like in one line, each over its name (the wizard's taste).
    case posters(Posters)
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

    struct Buttons {
        let id: String
        let actions: [SettingsAction]
    }

    struct Posters {
        let id: String
        /// The row's name, as Home's.
        var title: String? = nil
        let items: [PosterItem]
    }

    struct PosterItem {
        let id: String
        let title: String
        let detail: String
        let poster: String?
        /// Liked: its heart on the poster.
        let on: Bool
        let action: () -> Void
    }

    struct Tiles {
        let id: String
        let groups: [(name: String, tiles: [Tile])]
        /// The gate's round look at this size (a new profile's avatars and
        /// profiles): the circle alone with the cards' rim, focused 5 %
        /// larger with the bright edge and a soft shadow, a caption under
        /// it; left-aligned slots, a group a line of its own, no labels.
        var round: CGFloat? = nil
    }

    struct Tile {
        enum Face {
            case colour(hex: String, initial: String)
            case avatar(url: String, name: String)
            /// A symbol on the flat plate (Start Fresh), as Add Profile.
            case symbol(String)
        }
        let id: String
        let face: Face
        let chosen: Bool
        /// Under a round tile.
        var caption: String? = nil
        /// Focus came to it (the wizard's preview follows it).
        var onFocus: (() -> Void)? = nil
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
        case .buttons(let row): row.id
        case .posters(let row): row.id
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

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        guard focused || context.previouslyFocusedView === self else { return }
        plate.show(lit: focused, faint: selected, animated: true)
        UIView.transition(with: self, duration: 0.12, options: [.transitionCrossDissolve, .beginFromCurrentState,
                                                                .allowUserInteraction]) {
            self.paint(focused)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { $0.type == .select }) else { return super.pressesEnded(presses, with: event) }
        model.action()
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { $0.type == .select }) else { return super.pressesBegan(presses, with: event) }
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
    case .buttons(let model): UISettingsButtonsRow(model)
    case .posters(let model): UISettingsPosterGridRow(model)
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

    static let picture: CGFloat = 80
    static func height(_ face: UISettingsRow.Tile.Face) -> CGFloat {
        switch face {
        case .colour, .symbol: 12 + picture + 12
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
            if loading { UISettingsPicture.load(url, size: Self.picture, into: picture) }
            initial.isHidden = true
            name.isHidden = false
            name.text = title
        case .symbol:
            initial.isHidden = true
            name.isHidden = true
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
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { $0.type == .select }) else { return super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { $0.type == .select }) else { return super.pressesEnded(presses, with: event) }
        model.action()
    }
}

/// One tile in the gate's look (a new profile's avatars and profiles):
/// the circle alone with the cards' rim, focused 5 % larger with the
/// bright edge and a soft shadow on focus's spring; a caption under it at
/// a caption's levels, stepping down by the growth.
final class UISettingsRoundTile: UIView, UISettingsGridTile {
    private var model: UISettingsRow.Tile
    var chosen: Bool { model.chosen }
    private let side: CGFloat
    private let disc = UIView()
    private let picture = UIImageView()
    private let initial = UILabel()
    private let symbol = UIImageView()
    private let rim = UIView()
    private let caption = UISettings.label(24, .medium)
    private var loadedURL: String?

    static let captionGap: CGFloat = 22
    static func height(side: CGFloat, captioned: Bool) -> CGFloat {
        side + (captioned ? captionGap + ceil(UIFont.systemFont(ofSize: 24, weight: .medium).lineHeight) : 0)
    }

    init(_ model: UISettingsRow.Tile, side: CGFloat) {
        self.model = model
        self.side = side
        super.init(frame: .zero)
        disc.layer.cornerRadius = side / 2
        disc.layer.shadowColor = UIColor.black.cgColor
        disc.layer.shadowOpacity = 0
        disc.layer.shadowRadius = 18
        disc.layer.shadowOffset = CGSize(width: 0, height: 10)
        disc.layer.shadowPath = UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: side, height: side)).cgPath
        picture.clipsToBounds = true
        picture.contentMode = .scaleAspectFill
        picture.layer.cornerRadius = side / 2
        initial.font = .systemFont(ofSize: side * 0.42, weight: .heavy)
        initial.textColor = .white
        initial.textAlignment = .center
        symbol.contentMode = .center
        rim.isUserInteractionEnabled = false
        rim.layer.cornerRadius = side / 2
        rim.layer.borderWidth = 2
        caption.textAlignment = .center
        caption.lineBreakMode = .byTruncatingTail
        addSubview(disc)
        for view in [picture, initial, symbol, rim] as [UIView] { disc.addSubview(view) }
        addSubview(caption)
        configure()
        style(animated: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(_ model: UISettingsRow.Tile) {
        self.model = model
        configure()
    }

    private func configure() {
        initial.isHidden = true
        symbol.isHidden = true
        picture.isHidden = true
        switch model.face {
        case .colour(let hex, let letter):
            picture.backgroundColor = UIColor(Color(profileHex: hex))
            picture.image = nil
            picture.isHidden = false
            loadedURL = nil
            initial.text = letter
            initial.isHidden = false
        case .avatar(let url, _):
            picture.backgroundColor = UIColor.white.withAlphaComponent(0.08)
            picture.isHidden = false
            if loadedURL != url {
                loadedURL = url
                picture.image = nil
                UISettingsPicture.load(url, size: side, into: picture)
            }
        case .symbol(let name):
            loadedURL = nil
            symbol.isHidden = false
            symbol.image = UISettings.symbol(name, side * 0.3)
        }
        caption.text = model.caption
        caption.isHidden = model.caption == nil
        style(animated: false)
    }

    private func style(animated: Bool) {
        let focused = isFocused
        let outlines = FixedFocusRing.outlines
        let plate: Bool = { if case .symbol = model.face { return true } else { return false } }()
        let change = {
            if plate {
                self.disc.backgroundColor = focused ? UIColor(FlatControl.focus) : UIColor(FlatControl.rest)
                self.symbol.tintColor = focused ? UIColor(FlatControl.contentOnFocus) : UIColor(FlatControl.content)
                self.symbol.image = self.symbol.image?.withRenderingMode(.alwaysTemplate)
            } else {
                self.disc.backgroundColor = .clear
            }
            self.rim.layer.borderColor = UIColor.white.withAlphaComponent(focused && outlines == .high ? 0.75 : 0.30).cgColor
            self.rim.alpha = outlines == .off || (plate && focused) ? 0 : 1
            self.disc.layer.shadowOpacity = focused ? 0.45 : 0
            self.caption.textColor = CueInk.ui(focused ? TextLevel.primary : TextLevel.secondary)
        }
        let grow = {
            let scale = focused ? ProfileGate.focusScale : 1
            self.disc.transform = CGAffineTransform(scaleX: scale, y: scale)
            self.caption.transform = CGAffineTransform(translationX: 0, y: focused ? self.side * (scale - 1) / 2 : 0)
        }
        guard animated else { change(); grow(); return }
        UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: change)
        FixedFocusMotion.run(duration: Motion.focusDuration, animations: grow) { _ in }
    }

    override var canBecomeFocused: Bool { true }

    override func layoutSubviews() {
        super.layoutSubviews()
        let saved = disc.transform
        disc.transform = .identity
        disc.frame = CGRect(x: (bounds.width - side) / 2, y: 0, width: side, height: side)
        disc.transform = saved
        for view in [picture, initial, symbol, rim] as [UIView] { view.frame = disc.bounds }
        let savedCaption = caption.transform
        caption.transform = .identity
        caption.frame = CGRect(x: 0, y: side + Self.captionGap, width: bounds.width,
                               height: ceil(caption.font.lineHeight))
        caption.transform = savedCaption
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        if context.nextFocusedView === self { model.onFocus?() }
        guard context.nextFocusedView === self || context.previouslyFocusedView === self else { return }
        style(animated: true)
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
/// tertiary), ten across, 6 apart, lines 12 apart. Round (the wizard):
/// slots of the circle's size, the cards' gap apart, each line centred,
/// each group starting a line, no names.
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

    private var round: CGFloat? { model.round }
    private var captioned: Bool { model.groups.contains { $0.tiles.contains { $0.caption != nil } } }

    private func build() {
        let ids = ["\(round ?? 0)"] + model.groups.flatMap { [$0.name] + $0.tiles.map(\.id) }
        if ids != shape {
            shape = ids
            tiles.values.forEach { $0.removeFromSuperview() }
            labels.forEach { $0.removeFromSuperview() }
            tiles = [:]
            labels = []
            for group in model.groups {
                if round == nil {
                    let label = UISettings.label(UISettings.textSize, .semibold, TextLevel.tertiary)
                    label.text = group.name
                    labels.append(label)
                    addSubview(label)
                }
                for tile in group.tiles {
                    let view: UIView = round.map { UISettingsRoundTile(tile, side: $0) } ?? UISettingsTile(tile)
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
                    (tiles[tile.id] as? UISettingsRoundTile)?.update(tile)
                }
            }
        }
    }

    private var labelHeight: CGFloat { 12 + ceil(UIFont.systemFont(ofSize: UISettings.textSize, weight: .semibold).lineHeight) + 4 }

    /// Round: room above and below for the grown circle and its shadow.
    private static let roundRoom: CGFloat = 24

    /// Round lines are centred, so a short one leaves room either side the
    /// engine finds nothing in (Down from an edge tile went nowhere, or past
    /// it to a wider line): a guide fills each side, to its nearest tile.
    private var sideGuides: [UIFocusGuide] = []

    private var guidedLines: [CGRect] = []

    private func guideSides(_ lines: [(frame: CGRect, first: UIView, last: UIView)]) {
        // Only when the lines moved (new constraints lay the view out again).
        let frames = lines.map(\.frame) + [CGRect(x: 0, y: 0, width: bounds.width, height: 0)]
        guard frames != guidedLines else { return }
        guidedLines = frames
        sideGuides.forEach { removeLayoutGuide($0) }
        sideGuides = []
        for line in lines {
            for (x, width, target) in [(CGFloat(-400), line.frame.minX + 400, line.first),
                                       (line.frame.maxX, bounds.width + 400 - line.frame.maxX, line.last)] where width > 1 {
                let guide = UIFocusGuide()
                addLayoutGuide(guide)
                NSLayoutConstraint.activate([
                    guide.leadingAnchor.constraint(equalTo: leadingAnchor, constant: x),
                    guide.widthAnchor.constraint(equalToConstant: width),
                    guide.topAnchor.constraint(equalTo: topAnchor, constant: line.frame.minY),
                    guide.heightAnchor.constraint(equalToConstant: line.frame.height),
                ])
                guide.preferredFocusEnvironments = [target]
                sideGuides.append(guide)
            }
        }
    }

    private func measure(width: CGFloat, place: Bool) -> CGFloat {
        if let side = round {
            var lineFrames: [(frame: CGRect, first: UIView, last: UIView)] = []
            // A caption's slot is wider than its circle (a longer name).
            let slot = side + (captioned ? 60 : 0)
            let gap = FixedFocusMetrics.gap - (captioned ? 60 : 0)
            let across = max(1, Int((width + gap) / (slot + gap)))
            let tileHeight = UISettingsRoundTile.height(side: side, captioned: captioned)
            let lineGap: CGFloat = captioned ? 40 : 32
            var y = Self.roundRoom
            for (index, group) in model.groups.enumerated() where !group.tiles.isEmpty {
                if index > 0 { y += lineGap }
                for (i, tile) in group.tiles.enumerated() {
                    let line = i / across, column = i % across
                    // Each line centred (the wizard is centred).
                    let inLine = CGFloat(min(across, group.tiles.count - line * across))
                    let left = (width - (inLine * slot + (inLine - 1) * gap)) / 2
                    if place {
                        tiles[tile.id]?.frame = CGRect(x: left + CGFloat(column) * (slot + gap),
                                                       y: y + CGFloat(line) * (tileHeight + lineGap),
                                                       width: slot, height: tileHeight)
                    }
                }
                let lines = (group.tiles.count + across - 1) / across
                if place {
                    for line in 0..<lines {
                        let members = group.tiles[(line * across)..<min(group.tiles.count, (line + 1) * across)]
                            .compactMap { tiles[$0.id] }
                        guard let first = members.first, let last = members.last else { continue }
                        lineFrames.append((first.frame.union(last.frame), first, last))
                    }
                }
                y += CGFloat(lines) * tileHeight + CGFloat(max(0, lines - 1)) * lineGap
            }
            if place, lineFrames.count > 1 { guideSides(lineFrames) }
            return y + Self.roundRoom
        }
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

/// Capsule buttons centred on a row of no card: the wizard's Continue,
/// Skip, Create (the card rows' pills, spelled out).
final class UISettingsButtonsRow: UIView, UISettingsRowView {
    private var model: UISettingsRow.Buttons
    private var buttons: [String: UISettingsRoundButton] = [:]
    private let stack = UIStackView()

    init(_ model: UISettingsRow.Buttons) {
        self.model = model
        super.init(frame: .zero)
        stack.axis = .horizontal
        stack.spacing = 24
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
        ])
        configure()
    }

    required init?(coder: NSCoder) { fatalError() }

    func apply(_ row: UISettingsRow) -> Bool {
        guard case .buttons(let model) = row else { return false }
        self.model = model
        configure()
        return true
    }

    private func configure() {
        var kept: [UISettingsRoundButton] = []
        for action in model.actions {
            let button = buttons[action.id] ?? UISettingsRoundButton()
            buttons[action.id] = button
            button.set(icon: action.icon, danger: action.danger, nudge: 0)
            button.set(words: action.title)
            button.accessibilityLabel = action.title
            button.onSelect = { action.action() }
            kept.append(button)
        }
        for (key, button) in buttons where !kept.contains(where: { $0 === button }) {
            button.removeFromSuperview()
            buttons[key] = nil
        }
        for (index, button) in kept.enumerated() where stack.arrangedSubviews.firstIndex(of: button) != index {
            stack.insertArrangedSubview(button, at: index)
        }
    }

    var entry: UIView? { stack.arrangedSubviews.first }
}

/// A poster to like, as every poster card: the cards' corners and rim,
/// focused grown by `focusLift` with the bright edge and the soft shadow;
/// its name and line under it at a caption's levels, stepping down by the
/// growth. Liked: the taste badge's heart (Cue's red on the badges'
/// plate) top left.
final class UISettingsPosterTile: UIView, UISettingsGridTile {
    private var model: UISettingsRow.PosterItem
    private let card = UIView()
    private let picture = UIImageView()
    private let rim = UIImageView()
    private let ring = UIView()
    private let shadow = UIImageView()
    private let heart = UIView()
    private let heartSymbol = UIImageView()
    private let name = UISettings.label(FixedFocusMetrics.captionSize, .medium)
    private let detail = UISettings.label(FixedFocusMetrics.captionSize, .regular)

    static let size = FixedFocusMetrics.posterCard
    static let captionGap: CGFloat = 16
    static let font = UIFont.systemFont(ofSize: FixedFocusMetrics.captionSize, weight: .medium)
    static var height: CGFloat { size.height + captionGap + 2 * ceil(font.lineHeight) + 2 }
    private static var lift: CGFloat { FixedFocusMetrics.focusLift(size) }

    init(_ model: UISettingsRow.PosterItem) {
        self.model = model
        super.init(frame: .zero)
        shadow.image = FixedFocusCardEdge.shadowImage
        shadow.alpha = 0
        picture.contentMode = .scaleAspectFill
        picture.clipsToBounds = true
        picture.layer.cornerRadius = Spotlight.cornerRadius
        picture.layer.cornerCurve = .continuous
        picture.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        rim.image = FixedFocusCardEdge.rim
        // Home's focus edge: the rim's width, bright (Card Outlines' high only).
        ring.layer.cornerRadius = Spotlight.cornerRadius
        ring.layer.cornerCurve = .continuous
        ring.alpha = 0
        heart.backgroundColor = UIColor.black.withAlphaComponent(0.8)
        heart.layer.cornerRadius = 10
        heart.layer.cornerCurve = .continuous
        heartSymbol.contentMode = .center
        heartSymbol.image = UISettings.symbol("heart.fill", 21)?
            .withTintColor(FixedFocusBadges.cue, renderingMode: .alwaysOriginal)
        heart.addSubview(heartSymbol)
        card.addSubview(shadow)
        for view in [picture, rim, ring, heart] as [UIView] { card.addSubview(view) }
        for view in [card, name, detail] as [UIView] { addSubview(view) }
        configure(loading: true)
        style(animated: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(_ model: UISettingsRow.PosterItem) {
        self.model = model
        configure(loading: false)
    }

    private func configure(loading: Bool) {
        if loading { UISettingsPicture.load(model.poster, size: Self.size.width, into: picture) }
        name.text = model.title
        detail.text = model.detail
        detail.isHidden = model.detail.isEmpty
        heart.isHidden = !model.on
    }

    private func style(animated: Bool) {
        let focused = isFocused
        let lift = Self.lift
        let fade = {
            self.ring.alpha = focused ? 1 : 0
            self.shadow.alpha = focused ? 1 : 0
            self.name.textColor = CueInk.ui(focused ? TextLevel.primary : TextLevel.secondary)
            self.detail.textColor = CueInk.ui(focused ? TextLevel.body : TextLevel.tertiary)
        }
        let grow = {
            let scale = focused ? 1 + lift : 1
            self.card.transform = CGAffineTransform(scaleX: scale, y: scale)
            let step = CGAffineTransform(translationX: 0, y: focused ? Self.size.height * lift / 2 : 0)
            self.name.transform = step
            self.detail.transform = step
        }
        guard animated else { fade(); grow(); return }
        UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: fade)
        FixedFocusMotion.run(duration: Motion.focusDuration, animations: grow) { _ in }
    }

    override var canBecomeFocused: Bool { true }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = Self.size
        let saved = card.transform
        card.transform = .identity
        card.frame = CGRect(origin: .zero, size: size)
        card.transform = saved
        for view in [picture, rim, ring] as [UIView] { view.frame = card.bounds }
        ring.layer.borderWidth = FixedFocusRing.width
        ring.layer.borderColor = FixedFocusRing.color.cgColor
        let pad = FixedFocusCardEdge.shadowPad
        shadow.frame = card.bounds.insetBy(dx: -pad, dy: -pad)
        heart.frame = CGRect(x: 12, y: 12, width: 45, height: 40)
        heartSymbol.frame = heart.bounds
        let line = ceil(Self.font.lineHeight)
        for (label, y) in [(name, size.height + Self.captionGap), (detail, size.height + Self.captionGap + line + 2)] {
            let kept = label.transform
            label.transform = .identity
            label.frame = CGRect(x: FixedFocusMetrics.textIndent, y: y, width: size.width - FixedFocusMetrics.textIndent, height: line)
            label.transform = kept
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        guard context.nextFocusedView === self || context.previouslyFocusedView === self else { return }
        if context.nextFocusedView === self { superview?.bringSubviewToFront(self) }
        style(animated: true)
    }

    /// The focused card's growth above its top (the row's name steps up by it).
    static var growthAbove: CGFloat { size.height * lift / 2 }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { $0.type == .select }) else { return super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { $0.type == .select }) else { return super.pressesEnded(presses, with: event) }
        model.action()
    }
}

/// Posters in one line under the row's name, as Home's moving-focus rows:
/// running the screen's width, scrolled only by us on the move's spring by
/// Home's window (`windowOffset`: as many in full as fit, slivers either
/// side once it has moved); the name steps up by the focused card's growth
/// while that card is under it.
final class UISettingsPosterGridRow: UIView, UISettingsRowView, UIScrollViewDelegate {
    private var model: UISettingsRow.Posters
    private var tiles: [String: UISettingsPosterTile] = [:]
    private var shape: [String] = []
    private let scroll = UIScrollView()
    private let name = UILabel()
    private var windowStart = 0
    private var offset: CGFloat = 0
    static let gap = FixedFocusMetrics.gap
    static var tileWidth: CGFloat { UISettingsPosterTile.size.width }
    /// Above and below the cards: their growth and shadow.
    private static let room: CGFloat = 40
    private static var titleHeight: CGFloat { FixedFocusMetrics.titleHeight }

    init(_ model: UISettingsRow.Posters) {
        self.model = model
        super.init(frame: .zero)
        scroll.clipsToBounds = false
        scroll.delegate = self
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        addSubview(scroll)
        name.font = FixedFocusRowCell.titleFont
        name.textColor = CueInk.ui(TextLevel.primary)
        addSubview(name)
        build()
    }

    required init?(coder: NSCoder) { fatalError() }

    func apply(_ row: UISettingsRow) -> Bool {
        guard case .posters(let model) = row else { return false }
        self.model = model
        build()
        return true
    }

    private func build() {
        name.text = model.title
        name.isHidden = model.title == nil
        let ids = model.items.map(\.id)
        if ids != shape {
            shape = ids
            let old = tiles
            tiles = [:]
            for item in model.items {
                if let view = old[item.id] {
                    view.update(item)
                    tiles[item.id] = view
                } else {
                    let view = UISettingsPosterTile(item)
                    tiles[item.id] = view
                    scroll.addSubview(view)
                }
            }
            for (id, view) in old where tiles[id] == nil { view.removeFromSuperview() }
            setNeedsLayout()
        } else {
            for item in model.items { tiles[item.id]?.update(item) }
        }
    }

    private var tileHeight: CGFloat { UISettingsPosterTile.height }
    private var top: CGFloat { model.title == nil ? 0 : Self.titleHeight }

    /// The first poster (a page's first row to press).
    var firstTile: UIView? { model.items.first.flatMap { tiles[$0.id] } }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: top + tileHeight + 12) }

    /// The screen's left edge in this row's space.
    private var screenLeft: CGFloat { window.map { -convert(CGPoint.zero, to: $0).x } ?? -FixedFocusMetrics.inset }

    override func layoutSubviews() {
        super.layoutSubviews()
        let left = screenLeft
        name.frame = CGRect(x: left + FixedFocusMetrics.titleInset, y: FixedFocusMetrics.titleDrop + nameStep,
                            width: 1200, height: FixedFocusMetrics.titleLine)
        // The scroll runs the screen's width; the cards from the rows' edge.
        scroll.frame = CGRect(x: left, y: top - Self.room, width: 1920, height: tileHeight + 2 * Self.room)
        var x = FixedFocusMetrics.inset
        for item in model.items {
            tiles[item.id]?.frame = CGRect(x: x, y: Self.room, width: Self.tileWidth, height: tileHeight)
            x += Self.tileWidth + Self.gap
        }
        scroll.contentSize = CGSize(width: x - Self.gap + FixedFocusMetrics.inset, height: scroll.bounds.height)
        if abs(scroll.contentOffset.x - offset) > 0.5 { scroll.contentOffset = CGPoint(x: offset, y: 0) }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()
    }

    // MARK: Home's moves

    private var nameStep: CGFloat = 0

    /// Home's window: as many cards in full as the screen holds, slivers of
    /// the ones before and after split evenly once the row has moved.
    private func windowOffset(focusing index: Int) -> CGFloat {
        let gap = Self.gap, card = Self.tileWidth, pitch = card + gap
        let count = model.items.count
        let room = 1920 - 2 * (gap + FixedFocusMetrics.destinationSliver)
        let shown = max(1, Int((room + gap) / pitch))
        if index < windowStart { windowStart = index }
        if index > windowStart + shown - 1 { windowStart = index - shown + 1 }
        guard windowStart > 0 else { return 0 }
        let edge = (1920 - CGFloat(shown) * card - CGFloat(shown - 1) * gap) / 2
        let content = 2 * FixedFocusMetrics.inset + CGFloat(count) * pitch - gap
        let end = max(0, content - 1920)
        return min(FixedFocusMetrics.inset + CGFloat(windowStart) * pitch - edge, end)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let next = context.nextFocusedView
        let index = model.items.firstIndex { tiles[$0.id] === next }
        if let index { offset = windowOffset(focusing: index) }
        // The name out of the grown card's way, only while it's under it.
        var step: CGFloat = 0
        if let index, model.title != nil {
            let cardLeft = FixedFocusMetrics.inset + CGFloat(index) * (Self.tileWidth + Self.gap) - offset
            let lift = UISettingsPosterTile.growthAbove
            let nameEnd = FixedFocusMetrics.titleInset + name.intrinsicContentSize.width
            if cardLeft - lift < nameEnd, cardLeft + Self.tileWidth + lift > FixedFocusMetrics.titleInset { step = -lift }
        }
        let moved = abs(scroll.contentOffset.x - offset) > 0.5 || step != nameStep
        nameStep = step
        guard moved else { return }
        let target = offset
        FixedFocusMotion.run(duration: Motion.moveDuration, animations: {
            self.scroll.contentOffset = CGPoint(x: target, y: 0)
            self.name.frame.origin.y = FixedFocusMetrics.titleDrop + step
        }) { _ in }
    }

    // The engine's own scroll, stopped: we move the row.
    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        targetContentOffset.pointee = scrollView.contentOffset
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // The engine's focus scroll sets the offset directly: put it back.
        if abs(scrollView.contentOffset.x - offset) > 0.5 { scrollView.contentOffset = CGPoint(x: offset, y: 0) }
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
