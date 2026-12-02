import SwiftUI

// MARK: Cards, sections, the page

/// A section's card: its rows on the cards' fill, 22 pt corners, the
/// plates' inset round them; a hairline between two rows (under them: a
/// lit plate covers the ones beside it); rows only to read together in a
/// well.
final class UISettingsCard: UIView {
    private let stack = UIStackView()
    private var views: [String: UISettingsRowView] = [:]
    /// A row's view by its id.
    func rowView(_ id: String) -> UISettingsRowView? { views[id] }
    private var shape: [String] = []
    private var wells: [UIView] = []
    private let compact: Bool
    private let hairlineRoom: CGFloat
    private var insets: [NSLayoutConstraint] = []
    /// No fill and no padding: the row is its own card.
    var bare = false {
        didSet {
            guard bare != oldValue else { return }
            backgroundColor = bare ? .clear : UISettings.cardFill
            let pad = CardSettingsRow.cardPadding
            let values = bare ? [0, 0, 0, 0] : [pad.leading, -pad.trailing, pad.top, -pad.bottom]
            for (constraint, value) in zip(insets, values) { constraint.constant = value }
        }
    }

    init(compact: Bool = false) {
        self.compact = compact
        hairlineRoom = compact ? 11 : UISettings.hairlineRoom
        super.init(frame: .zero)
        backgroundColor = UISettings.cardFill
        layer.cornerRadius = Spotlight.cornerRadius
        layer.cornerCurve = .continuous
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        let pad = CardSettingsRow.cardPadding
        insets = [
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad.leading),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad.trailing),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: pad.top),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -pad.bottom),
        ]
        NSLayoutConstraint.activate(insets)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The row views in order (the categories, a page's focus).
    private(set) var rows: [UISettingsRowView] = []

    func set(_ models: [UISettingsRow]) {
        var next: [UISettingsRowView] = []
        var seen: Set<String> = []
        // A row made anew (its kind or its pills changed) goes into the stack
        // even when the order stands: it vanished, taking focus with it.
        var replaced = false
        for model in models {
            let id = model.id
            guard seen.insert(id).inserted else { continue }
            if let view = views[id], view.apply(model) {
                next.append(view)
            } else {
                replaced = replaced || views[id] != nil
                views[id]?.removeFromSuperview()
                let view = makeSettingsRow(model, compact: compact)
                views[id] = view
                next.append(view)
            }
        }
        for (id, view) in views where !seen.contains(id) {
            view.removeFromSuperview()
            views[id] = nil
        }
        let newShape = models.map { ($0.onlyToRead ? "r:" : "a:") + $0.id }
        rows = next
        guard newShape != shape || replaced else { return }
        let reorder = newShape != shape && Set(newShape) == Set(shape)
        shape = newShape
        arrange(models)
        // A row moved (Up and Down while lifted): the rows slide.
        if reorder, window != nil {
            UIView.animate(springDuration: 0.2, bounce: 0, initialSpringVelocity: 0, delay: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.layoutIfNeeded()
            }
        }
    }

    /// A lifted row passes its neighbour (one that can move too): the two
    /// views swap in the stack and slide, nothing else is touched (the
    /// rules between them are alike).
    func shift(_ row: UISettingsActionRow, by step: Int) -> Bool {
        guard let index = rows.firstIndex(where: { $0 === row }), rows.indices.contains(index + step),
              let other = rows[index + step] as? UISettingsActionRow, other.canMove,
              let a = stack.arrangedSubviews.firstIndex(of: row),
              let b = stack.arrangedSubviews.firstIndex(of: other) else { return false }
        let (low, high) = a < b ? (row, other) : (other, row)
        let (lowAt, highAt) = (min(a, b), max(a, b))
        stack.insertArrangedSubview(high, at: lowAt)
        stack.insertArrangedSubview(low, at: highAt)
        rows.swapAt(index, index + step)
        // The order the store will have after the drop: no arrange then.
        if shape.indices.contains(index + step) { shape.swapAt(index, index + step) }
        for view in rows { stack.bringSubviewToFront(view) }
        stack.bringSubviewToFront(row)
        UIView.animate(springDuration: 0.2, bounce: 0, initialSpringVelocity: 0, delay: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.stack.layoutIfNeeded()
        }
        return true
    }

    private func arrange(_ models: [UISettingsRow]) {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            if !(view is UISettingsRowView) { view.removeFromSuperview() }
        }
        wells.forEach { $0.removeFromSuperview() }
        wells = []
        var runStart: UIView?
        var previous: UIView?
        for (index, model) in models.enumerated() where index < rows.count {
            let view = rows[index]
            let sunk = model.onlyToRead
            if index > 0 {
                let previousSunk = models[index - 1].onlyToRead
                if sunk != previousSunk {
                    stack.addArrangedSubview(Self.space(UISettings.wellGap))
                } else {
                    stack.addArrangedSubview(Self.rule(room: hairlineRoom))
                }
                if previousSunk, !sunk, let start = runStart, let end = previous { addWell(start, end); runStart = nil }
            }
            if sunk, runStart == nil { runStart = view }
            stack.addArrangedSubview(view)
            previous = view
        }
        if let start = runStart, let end = previous { addWell(start, end) }
        // The rows over the hairlines: a lit plate covers the ones beside it.
        for view in rows { stack.bringSubviewToFront(view) }
    }

    private func addWell(_ first: UIView, _ last: UIView) {
        // SwiftUI's own well (its inner shade): Core Animation's blur drew
        // an edge round it.
        let well = UISettingsHosted(AnyView(EmbeddedWell()))
        well.translatesAutoresizingMaskIntoConstraints = false
        insertSubview(well, belowSubview: stack)
        NSLayoutConstraint.activate([
            well.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            well.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            well.topAnchor.constraint(equalTo: first.topAnchor, constant: -UISettings.plateBleed),
            well.bottomAnchor.constraint(equalTo: last.bottomAnchor, constant: UISettings.plateBleed),
        ])
        wells.append(well)
    }

    private static func space(_ height: CGFloat) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.heightAnchor.constraint(equalToConstant: height).isActive = true
        return view
    }

    private static func rule(room: CGFloat) -> UIView {
        let line = space(room)
        let rule = UIView()
        rule.backgroundColor = UISettings.hairline
        rule.translatesAutoresizingMaskIntoConstraints = false
        line.addSubview(rule)
        NSLayoutConstraint.activate([
            rule.heightAnchor.constraint(equalToConstant: 1),
            rule.centerYAnchor.constraint(equalTo: line.centerYAnchor),
            rule.leadingAnchor.constraint(equalTo: line.leadingAnchor, constant: UISettings.rowInset),
            rule.trailingAnchor.constraint(equalTo: line.trailingAnchor, constant: -UISettings.rowInset),
        ])
        return line
    }
}

/// One section of a page (`UISettingsPageView`): its label, then its rows
/// on one card.
struct UISettingsSection {
    var label: String? = nil
    var rows: [UISettingsRow]
    /// No card of its own (a profile's header: its own colour).
    var bare = false
    /// Narrower than the column, centred in it (the wizard's cards).
    var width: CGFloat? = nil
}

/// A section's view: its label (24 pt semibold, tertiary, at the words'
/// edge, 30 pt tall and 12 above the card), then its card.
final class UISettingsSectionView: UIView {
    let label = UISettings.label(UISettings.textSize, .semibold, TextLevel.tertiary)
    let card: UISettingsCard
    private var labelHeight: NSLayoutConstraint!
    private var cardTop: NSLayoutConstraint!
    private var leading: NSLayoutConstraint!
    private var trailing: NSLayoutConstraint!
    private var labelLeading: NSLayoutConstraint!
    private var width: CGFloat?

    init(compact: Bool = false) {
        card = UISettingsCard(compact: compact)
        super.init(frame: .zero)
        for view in [label, card] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        label.numberOfLines = 1
        labelHeight = label.heightAnchor.constraint(equalToConstant: UISettings.labelRoom - 12)
        cardTop = card.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 12)
        leading = card.leadingAnchor.constraint(equalTo: leadingAnchor)
        trailing = card.trailingAnchor.constraint(equalTo: trailingAnchor)
        labelLeading = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: UISettings.textInset)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor),
            labelLeading,
            label.trailingAnchor.constraint(equalTo: trailingAnchor),
            labelHeight, cardTop, leading, trailing,
            card.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    override func layoutSubviews() {
        let side = width.map { max(0, (bounds.width - $0) / 2) } ?? 0
        if leading.constant != side {
            leading.constant = side
            trailing.constant = -side
            labelLeading.constant = side + UISettings.textInset
        }
        super.layoutSubviews()
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(_ section: UISettingsSection) {
        let labelled = !(section.label ?? "").isEmpty
        label.text = section.label
        label.isHidden = !labelled
        labelHeight.constant = labelled ? UISettings.labelRoom - 12 : 0
        cardTop.constant = labelled ? 12 : 0
        card.bare = section.bare
        card.set(section.rows)
        if width != section.width {
            width = section.width
            setNeedsLayout()
        }
    }
}

/// A page in the right column: its sections 40 apart, scrolling under the
/// fade into the gap above the column (`scrollTo`). A page whose first
/// section has no label starts its
/// card level with the categories' first card. Scrolled only by us, on
/// Core Animation (the engine's own scroll runs on the main thread).
class UISettingsPageView: UIView, UIScrollViewDelegate {
    /// The gap above the column the page scrolls into, the fade over it.
    static let above = SettingsTopFade.height
    static let fade = SettingsTopFade.fade
    /// Past the focused row, what shows of the next one (about a row).
    static let peek: CGFloat = 70
    /// Under the last card, to the screen's foot.
    static let foot: CGFloat = 60
    /// Beyond the column: shadows and grown pills, unclipped.
    static let sideRoom: CGFloat = 80
    static let footRoom: CGFloat = 200

    let scroll = UIScrollView()
    /// The scroll and its fade; a pinned view sits beside it, outside the fade.
    private let holder = UIView()
    /// Stays at the column's top while the rows scroll under it (the
    /// avatar picker's preview); its height fixed.
    private var pinned: UIView?
    private var pinnedHeight: CGFloat = 0
    /// With a pinned view: one card from it to the column's foot, the rows
    /// scrolling inside it, fading out at its edges.
    private let pinnedCard = UIView()
    static let edgeFade: CGFloat = 16
    private var column: CGRect?
    private let content = UIStackView()
    private var sectionViews: [UISettingsSectionView] = []
    private var topRoom: NSLayoutConstraint!
    private let fadeMask = CAGradientLayer()
    /// Fades out at the column's foot too (the wizard: its dots are there).
    var fadesAtFoot = false
    private var offset: CGFloat = 0
    /// The row focus was on last in this page (it lands there again).
    private weak var lastFocused: UIView?

    init() {
        super.init(frame: .zero)
        clipsToBounds = false
        scroll.delegate = self
        scroll.clipsToBounds = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        holder.clipsToBounds = false
        addSubview(holder)
        holder.addSubview(scroll)
        content.axis = .vertical
        content.spacing = UISettings.sectionGap
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(content)
        topRoom = content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: Self.above)
        NSLayoutConstraint.activate([
            topRoom,
            content.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -Self.foot),
        ])
        fadeMask.colors = [UIColor.clear.cgColor, UIColor.clear.cgColor, UIColor.black.cgColor, UIColor.black.cgColor]
        holder.layer.mask = fadeMask
    }

    /// A view kept at the column's top, `height` tall; the rows start a
    /// section's gap under it and scroll there.
    func pin(_ view: UIView, height: CGFloat) {
        pinned?.removeFromSuperview()
        pinned = view
        pinnedHeight = height
        pinnedCard.backgroundColor = UISettings.cardFill
        pinnedCard.layer.cornerRadius = Spotlight.cornerRadius
        pinnedCard.layer.cornerCurve = .continuous
        pinnedCard.isUserInteractionEnabled = false
        insertSubview(pinnedCard, at: 0)
        addSubview(view)
        for view in sectionViews where !view.card.bare { view.card.backgroundColor = .clear }
        if let column { place(column: column) }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Laid out over the column: the scroll from the gap above it.
    func place(column: CGRect) {
        self.column = column
        frame = CGRect(x: column.minX - Self.sideRoom, y: column.minY - Self.above,
                       width: column.width + 2 * Self.sideRoom, height: column.height + Self.above + Self.footRoom)
        holder.frame = bounds
        // Pinned: the top of one card level with the categories' first, to
        // the foot; the rows (an unlabelled first section) right under the
        // pinned view, fading out at its edge and at the card's foot.
        let cardTop = Self.above + UISettings.labelRoom
        let cardBottom = Self.above + column.height - Self.foot
        let room = pinned == nil ? 0 : pinnedHeight
        pinned?.frame = CGRect(x: Self.sideRoom, y: cardTop, width: column.width, height: pinnedHeight)
        pinnedCard.frame = CGRect(x: Self.sideRoom, y: cardTop, width: column.width, height: cardBottom - cardTop)
        scroll.frame = CGRect(x: Self.sideRoom, y: room, width: column.width, height: column.height + Self.above - room)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fadeMask.frame = holder.bounds
        let h = holder.bounds.height
        func at(_ y: CGFloat) -> NSNumber { NSNumber(value: Double(y / h)) }
        if pinned == nil, fadesAtFoot {
            let foot = Self.above + column.height
            fadeMask.colors = [UIColor.clear, .clear, .black, .black, .clear, .clear].map(\.cgColor)
            fadeMask.locations = [0, at(Self.above - Self.fade), at(Self.above), at(foot - 60), at(foot), 1]
        } else if pinned == nil {
            fadeMask.colors = [UIColor.clear.cgColor, UIColor.clear.cgColor, UIColor.black.cgColor, UIColor.black.cgColor]
            fadeMask.locations = [0, at(Self.above - Self.fade), at(Self.above), 1]
        } else {
            let line = cardTop + pinnedHeight
            fadeMask.colors = [UIColor.clear, .clear, .black, .black, .clear, .clear].map(\.cgColor)
            fadeMask.locations = [0, at(line), at(line + Self.edgeFade),
                                  at(cardBottom - Self.edgeFade), at(cardBottom), 1]
        }
        CATransaction.commit()
    }

    func set(_ sections: [UISettingsSection]) {
        while sectionViews.count < sections.count {
            let view = UISettingsSectionView()
            sectionViews.append(view)
            content.addArrangedSubview(view)
        }
        while sectionViews.count > sections.count {
            sectionViews.removeLast().removeFromSuperview()
        }
        for (view, section) in zip(sectionViews, sections) {
            view.set(section)
            if pinned != nil, !section.bare { view.card.backgroundColor = .clear }
        }
        let labelled = !(sections.first?.label ?? "").isEmpty
        topRoom.constant = Self.above + (labelled ? 0 : UISettings.labelRoom)
        // Its rows came (a page that loads): focus onto them.
        if isFocused, firstFocusable != nil {
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
            return
        }
        // A row moved (lifted, Up and Down) stays in view.
        if let focused = UISettings.focusedView(in: self), focused.isDescendant(of: content) {
            scrollTo(focused, animated: true)
        }
    }

    /// The first row focus can take.
    var firstFocusable: UIView? {
        for section in sectionViews {
            for row in section.card.rows {
                if row.canBecomeFocused { return row }
                if let control = row as? UISettingsControlRow, let entry = control.entry { return entry }
                if let buttons = row as? UISettingsButtonsRow, let entry = buttons.entry { return entry }
                // A grid: the chosen tile (the avatar picker opens on yours), else the first.
                if let grid = row as? UISettingsTileGridRow {
                    let tiles = grid.subviews.compactMap { $0 as? UISettingsGridTile }
                    if let tile = tiles.first(where: \.chosen) ?? tiles.first { return tile }
                }
                if let posters = row as? UISettingsPosterGridRow, let first = posters.firstTile { return first }
            }
        }
        return nil
    }

    /// Where focus goes next time the page takes it: the row `id` (its
    /// first control). False: no such row.
    @discardableResult
    func prefer(row id: String) -> Bool {
        layoutIfNeeded()
        for section in sectionViews {
            guard let row = section.card.rowView(id) else { continue }
            let target: UIView? = row.canBecomeFocused ? row : (row as? UISettingsControlRow)?.entry
            guard let target else { return false }
            lastFocused = target
            return true
        }
        return false
    }

    /// A page with nothing to press holds focus itself, unseen (Back and
    /// Left still work from it).
    override var canBecomeFocused: Bool { firstFocusable == nil }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let lastFocused, lastFocused.window != nil, lastFocused.canBecomeFocused { return [lastFocused] }
        return firstFocusable.map { [$0] } ?? []
    }

    /// Back at the page's top, as it opens.
    func reset() {
        lastFocused = nil
        offset = 0
        scroll.contentOffset = .zero
    }

    // The engine's own scroll, stopped where the page is.
    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        targetContentOffset.pointee = scrollView.contentOffset
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        guard let next = context.nextFocusedView, next.isDescendant(of: content) else { return }
        lastFocused = next
        scrollTo(next, animated: true)
    }

    /// Only when needed, and as little as needed (tvOS's own lists): a
    /// page that fits never moves; a taller one moves as focus nears an
    /// edge, just far enough that the next row shows below the focused
    /// one, or going up, its section's label over a section's first row;
    /// never past the last card. (Before, 2026-11-23: the focused row's
    /// section snapped to the column's top line on every move — too much
    /// movement on pages that fit.)
    func scrollTo(_ view: UIView, animated: Bool) {
        layoutIfNeeded()
        guard let section = sectionViews.first(where: { view.isDescendant(of: $0) }) else { return }
        // The row (a tile in the avatars' grid: the tile itself).
        let rowView = view is UISettingsGridTile ? view
            : section.card.rows.first(where: { view.isDescendant(of: $0) }) ?? view
        let row = rowView.convert(rowView.bounds, to: content).offsetBy(dx: 0, dy: content.frame.minY)
        // The section's first row (a tile: the grid's first line).
        var first = section.card.rows.first.map { view.isDescendant(of: $0) } ?? false
        if first, view is UISettingsGridTile, let grid = view.superview {
            let top = grid.subviews.filter { $0 is UISettingsGridTile }.map(\.frame.minY).min() ?? 0
            first = view.frame.minY <= top + 1
        }
        let height = scroll.bounds.height
        let end = (sectionViews.last.map { $0.frame.maxY } ?? 0) + content.frame.minY + Self.foot
        // What shows: a pinned view's page, inside its card's fades.
        let bottom = pinned == nil ? height : height - Self.foot - Self.edgeFade
        var target = offset
        if row.maxY + Self.peek > target + bottom { target = row.maxY + Self.peek - bottom }
        let wantedTop = first ? section.frame.minY + content.frame.minY : row.minY - Self.peek
        // Where what scrolls goes out of sight (a pinned view's page: lower).
        let line = Self.above + (pinned == nil ? 0 : UISettings.labelRoom + Self.edgeFade)
        if wantedTop < target + line { target = wantedTop - line }
        target = min(target, max(0, end - height))
        target = max(0, target)
        // Back in the page's first section: all the way to the top, level
        // with the categories again (its missing label left it a few points short).
        if section === sectionViews.first, first || row.minY - Self.peek < Self.above { target = 0 }
        // The first row to press, below rows only to read (For You's taste):
        // as near the top as it stays in view, so what's above it can be read.
        if let firstRow = firstFocusable, firstRow === view || firstRow.isDescendant(of: rowView) {
            target = max(0, min(target, row.maxY + Self.peek - bottom))
        }
        guard abs(target - offset) > 0.5 else {
            if abs(scroll.contentOffset.y - target) > 0.5 { scroll.contentOffset.y = target }
            return
        }
        offset = target
        if animated {
            FixedFocusMotion.run(duration: Motion.moveDuration, animations: {
                self.scroll.contentOffset = CGPoint(x: 0, y: target)
            }) { _ in }
        } else {
            scroll.contentOffset = CGPoint(x: 0, y: target)
        }
    }
}

// MARK: - The keyboard, from UIKit

/// Opens the tvOS keyboard straight away (`KeyboardPresenter`'s way): a
/// hidden field becomes first responder.
final class UISettingsKeyboard: NSObject, UITextFieldDelegate {
    private let field = KeyboardPresenter.HiddenField()
    private var commit: ((String) -> Void)?

    func attach(to view: UIView) {
        field.alpha = 0.01
        field.delegate = self
        field.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        view.addSubview(field)
    }

    func ask(text: String, placeholder: String, commit: @escaping (String) -> Void) {
        self.commit = commit
        field.text = text
        field.placeholder = placeholder
        open(tries: 30)
    }

    /// As soon as the field is on screen (a page just made isn't yet).
    private func open(tries: Int) {
        if field.window != nil, field.becomeFirstResponder() { return }
        guard tries > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { self.open(tries: tries - 1) }
    }

    func textFieldDidEndEditing(_ field: UITextField) {
        commit?(field.text ?? "")
        commit = nil
    }

    func textFieldShouldReturn(_ field: UITextField) -> Bool {
        field.resignFirstResponder()
        return true
    }
}
