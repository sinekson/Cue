import SwiftUI
import UIKit

/// A tab of the shelf: focused a white capsule, the chosen one brighter at rest.
final class PanelTab: UIView {
    static let height: CGFloat = 56
    /// The word's distance from the pill's edge.
    static let padding: CGFloat = 24
    /// `FlatControl.selected`.
    private static let chosenFill: CGFloat = 0.28

    private let platter = UIView()
    private let title = UILabel()
    private let icon = UIImageView()
    let text: String
    /// Select's job, for a tab that's a button (Refresh).
    var action: (() -> Void)?
    /// A button looks like one at rest, as Audio and Subtitles: it needs a
    /// press, where a tab acts on focus.
    private var glass: GlassBacking?
    private var pressed = false
    private let tilt = FocusTilt()
    /// The symbol turns while it works, as the loading dots: a half turn (it
    /// looks the same there), a brief rest, again; stopped, it settles on its
    /// next half turn, never longer than a quick settle.
    var busy = false {
        didSet {
            guard busy != oldValue else { return }
            busy ? turn() : stopTurning()
        }
    }
    private static let halfTurn: CFTimeInterval = 0.7
    private static let turnRest: CFTimeInterval = 0.3
    private static let settleDuration: CFTimeInterval = 0.4

    private func turn() {
        let spin = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        spin.values = [0, CGFloat.pi, CGFloat.pi]
        spin.keyTimes = [0, NSNumber(value: Self.halfTurn / (Self.halfTurn + Self.turnRest)), 1]
        spin.timingFunctions = [CAMediaTimingFunction(name: .easeInEaseOut), CAMediaTimingFunction(name: .linear)]
        spin.duration = Self.halfTurn + Self.turnRest
        spin.isCumulative = true
        spin.repeatCount = .infinity
        icon.layer.add(spin, forKey: "turn")
    }

    private func stopTurning() {
        guard icon.layer.animation(forKey: "turn") != nil else { return }
        var angle = (icon.layer.presentation()?.value(forKeyPath: "transform.rotation.z") as? CGFloat) ?? 0
        if angle < 0 { angle += .pi * 2 }
        let target = (angle / .pi).rounded(.up) * .pi
        let rest = CABasicAnimation(keyPath: "transform.rotation.z")
        rest.fromValue = angle
        rest.toValue = target
        rest.duration = min(Self.halfTurn * Double((target - angle) / .pi), Self.settleDuration)
        rest.timingFunction = CAMediaTimingFunction(name: .easeOut)
        icon.layer.add(rest, forKey: "turn")
    }

    var chosen = false {
        didSet { paint() }
    }

    /// The chosen one keeps a pill at rest, as Details' season: the flat
    /// control's selected fill. Not while the shelf only peeks.
    var marksChosen = true {
        didSet { paint() }
    }

    /// Folded away it can't take focus.
    var available = true

    /// On the page (the stage's list), not on glass over a picture: the
    /// page's ink, no shadow; chosen, Details' season pill; a button (Refresh)
    /// a flat control, not glass.
    var onPage = false {
        didSet {
            glass?.isHidden = onPage
            paint()
        }
    }

    /// Asks every add-on again, past the caches.
    static func refresh() -> PanelTab { PanelTab(symbol: "arrow.trianglehead.2.clockwise.rotate.90", named: "Refresh") }

    /// A MARK in the log (the player's; elsewhere Play/Pause three times).
    static func mark() -> PanelTab { PanelTab(symbol: "flag", named: "Mark") }

    /// The symbol swapped a moment for another (the flag's check once marked).
    func flash(_ symbol: String) {
        let config = UIImage.SymbolConfiguration(pointSize: 26, weight: .medium)
        let old = icon.image
        UIView.transition(with: icon, duration: Motion.fadeDuration, options: .transitionCrossDissolve) {
            self.icon.image = UIImage(systemName: symbol, withConfiguration: config)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            UIView.transition(with: self.icon, duration: Motion.fadeDuration, options: .transitionCrossDissolve) {
                self.icon.image = old
            }
        }
    }

    /// A symbol in place of the word: a round glass button.
    convenience init(symbol: String, named text: String) {
        self.init(text)
        title.text = nil
        let glass = GlassBacking(Circle())
        insertSubview(glass, at: 0)
        self.glass = glass
        ButtonFocus.lift(platter)
        icon.image = UIImage(systemName: symbol,
                             withConfiguration: UIImage.SymbolConfiguration(pointSize: 26, weight: .medium))
        icon.contentMode = .center
        icon.layer.shadowColor = UIColor.black.cgColor
        icon.layer.shadowOffset = .zero
        icon.layer.shadowRadius = 8
        paint()
    }

    init(_ text: String) {
        self.text = text
        super.init(frame: .zero)
        platter.backgroundColor = .white
        platter.alpha = 0
        title.text = text
        title.font = .systemFont(ofSize: 26, weight: .medium)
        title.textAlignment = .center
        title.layer.shadowColor = UIColor.black.cgColor
        title.layer.shadowOffset = .zero
        title.layer.shadowRadius = 8
        for sub in [platter, title, icon] as [UIView] { addSubview(sub) }
        paint()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (tab: PanelTab, _) in tab.paint() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var canBecomeFocused: Bool { available }

    var width: CGFloat { icon.image == nil ? title.intrinsicContentSize.width + Self.padding * 2 : Self.height }

    override func layoutSubviews() {
        super.layoutSubviews()
        platter.frame = bounds
        platter.layer.cornerRadius = bounds.height / 2
        title.frame = bounds
        icon.frame = bounds
        glass?.frame = bounds
        platter.layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: bounds.height / 2).cgPath
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard action != nil, presses.contains(where: { $0.type == .select }) else {
            return super.pressesBegan(presses, with: event)
        }
        setPressed(true)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard let action, presses.contains(where: { $0.type == .select }) else {
            return super.pressesEnded(presses, with: event)
        }
        setPressed(false)
        // A hold's release landing here (Refresh, focused as the list came) isn't a press.
        guard !HoldMenu.shared.releasePending else { return }
        action()
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        setPressed(false)
        super.pressesCancelled(presses, with: event)
    }

    private func setPressed(_ down: Bool) {
        pressed = down
        // (A tab's press: Refresh is the one with an action, a button.)
        ButtonFocus.size(down ? .press : .release) { self.paintSize() }
    }

    private func paint() {
        let level = chosen || glass != nil ? TextLevel.primary : TextLevel.body
        title.textColor = isFocused ? UIColor.black.withAlphaComponent(0.85)
            : onPage ? CueInk.ui(level) : UIColor.white.withAlphaComponent(level)
        icon.tintColor = title.textColor
        title.layer.shadowOpacity = isFocused || onPage ? 0 : 0.8
        icon.layer.shadowOpacity = title.layer.shadowOpacity
        // On the page `FlatControl`'s fills (white, lighter on light).
        let light = traitCollection.userInterfaceStyle == .light
        let chosenFill = onPage && light ? 0.55 : Self.chosenFill
        let restFill: CGFloat = onPage && glass != nil ? (light ? 0.32 : 0.13) : 0
        platter.alpha = isFocused ? 1 : chosen && marksChosen && glass == nil ? chosenFill : restFill
    }

    /// A tab 5 %, a button (Refresh) as Details' buttons.
    private func paintSize() {
        let scale = isFocused && !pressed ? glass == nil ? 1.05 : ButtonFocus.scale : 1
        transform = CGAffineTransform(scaleX: scale, y: scale)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        tilt.setActive(isFocused, on: self, target: self, style: .pill)
        if glass != nil {
            ButtonFocus.white(isFocused) { self.paint() }
            ButtonFocus.size(.focus) { self.paintSize() }
        } else {
            focusChange(duration: 0.2) {
                self.paint()
                self.paintSize()
            }
        }
    }
}

/// From the bottom: tabs, plain words, over a page of glass. The tab follows
/// the focus; one height for every page, so a switch moves nothing.
class PlayerSheet: UIView {
    enum Place { case away, peek, open }

    static let inset: CGFloat = 28
    /// How much lower the controls, its peek and a prompt rest with the controls gone.
    static let drop: CGFloat = 24
    private static let tabsGap: CGFloat = 24
    /// The tabs and the gap under them; the page starts past the screen's edge.
    static let tabRow = PanelTab.height + tabsGap
    static let tabSpacing: CGFloat = 8

    private let clip = UIView()
    let glass: GlassBacking
    let tabRow = UIView()
    private var tabs: [PanelTab]
    /// Tabs that unfold from one (Sources into its add-ons) while one of them
    /// is chosen, in its place; they share its page.
    private var fold: (tab: Int, extras: Range<Int>)?
    /// Where focus goes on the folded tab: the last one chosen.
    private var lastExtra: Int?
    /// Unfolded as the sheet closed: it folds, and opens unfolded on this one.
    private var heldExtra: String?
    /// The stage's: the fold is all there is, unfolded for good, nothing before it.
    var foldOnly = false
    /// The stage's: on the page, no glass; the cards run on past its edges
    /// as a row's, the tabs over the cards' edge.
    var onPage = false {
        didSet {
            glass.isHidden = onPage
            clip.clipsToBounds = !onPage
            for tab in tabs + [again] { tab.onPage = onPage }
            found.layer.shadowOpacity = onPage ? 0 : 0.8
            setNeedsLayout()
        }
    }
    private var unfolded: Bool { foldOnly || fold?.extras.contains(current) == true }
    /// On the folded tab or one it unfolded into, open: Refresh and when the
    /// links were found come out after them.
    private var inFold: Bool {
        place == .open && (fold.map { $0.tab == current || $0.extras.contains(current) } ?? false)
    }
    let again = PanelTab.refresh()
    /// The player's shelf: Mark, at the tab row's right end, while the log runs.
    var mark: PanelTab? {
        didSet {
            oldValue?.removeFromSuperview()
            if let mark { tabRow.addSubview(mark) }
            setNeedsLayout()
        }
    }
    let found = PlayerSheet.foundLabel()
    static let foundGap: CGFloat = 16
    /// Unfolded, they stand a little apart from the tabs before them.
    private static let foldGap: CGFloat = 32
    /// Refresh's distance from the last of them.
    static let refreshGap: CGFloat = 16

    /// When the links in hand were found, beside Refresh: body level, the tabs' shadow.
    static func foundLabel() -> UILabel {
        let found = UILabel()
        found.font = .systemFont(ofSize: 24, weight: .medium)
        found.textColor = CueInk.ui(TextLevel.body)
        found.layer.shadowColor = UIColor.black.cgColor
        found.layer.shadowOffset = .zero
        found.layer.shadowRadius = 8
        found.layer.shadowOpacity = 0.8
        return found
    }

    /// When the links in hand were found, beside Refresh.
    var foundAt: Date? {
        didSet { showFound() }
    }

    /// Refresh's arrow turning and "Searching" while the add-ons are asked again.
    var searching = false {
        didSet {
            again.busy = searching
            showFound()
            // Done: the cards say so.
            if oldValue, !searching, let row = linksRow, !row.isHidden {
                row.layoutIfNeeded()
                FixedFocusMotion.pulse(row.visibleCells)
            }
        }
    }

    /// The links' row: it pulses when a search ends.
    var linksRow: ShelfRow?
    private var clock: Timer?

    func showFound() { found.text = Self.foundText(searching: searching, at: foundAt) }

    /// New links swap in one fade; the same links stay put.
    func swapLinks(_ change: () -> Void) {
        guard let row = linksRow, !row.isHidden, let page = row.superview,
              let before = row.snapshotView(afterScreenUpdates: false) else { return change() }
        change()
        before.frame = row.frame
        before.alpha = row.alpha
        page.insertSubview(before, aboveSubview: row)
        UIView.animate(withDuration: Motion.fadeDuration, delay: 0, options: [.curveEaseInOut]) {
            before.alpha = 0
        } completion: { _ in before.removeFromSuperview() }
    }

    static func foundText(searching: Bool, at foundAt: Date?) -> String? {
        if searching { return "Searching" }
        guard let foundAt else { return nil }
        let minutes = Int(Date().timeIntervalSince(foundAt) / 60)
        return minutes < 1 ? "Found just now" : "Found \(minutes) min ago"
    }
    /// One per tab; two tabs may share one.
    var pages: [UIView] = []
    /// In the gap under the tabs: Down lands on the page's preferred row, not
    /// the nearest, and Up reaches a tab from anywhere along it.
    private let guide = UIFocusGuide()
    /// Past the links' first and last card: on to the add-on before or after.
    private let sides = [UIFocusGuide(), UIFocusGuide()]
    /// Where the next add-on's page lands: its first card going right, its
    /// last going left. The pages read it as their page opens.
    enum Landing { case first, last }
    var landing: Landing?
    /// Focus asked for once, past the tabs' own preference.
    var focusTarget: UIFocusEnvironment?
    private(set) var current = 0
    private(set) var place = Place.away
    private var reachedEdge = Date.distantPast

    private var onTabs: Bool { tabs.contains(where: \.isFocused) || again.isFocused || mark?.isFocused == true }

    init(tabs titles: [String], height: CGFloat) {
        let radius = FixedFocusMetrics.panelRadius
        glass = GlassBacking(RoundedRectangle(cornerRadius: radius, style: .continuous))
        tabs = titles.map(PanelTab.init)
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: height))
        isHidden = true
        isUserInteractionEnabled = false
        clip.clipsToBounds = true
        clip.layer.cornerRadius = radius
        clip.layer.cornerCurve = .continuous
        addSubview(glass)
        addSubview(clip)
        addSubview(tabRow)
        for tab in tabs + [again] { tabRow.addSubview(tab) }
        again.alpha = 0
        again.available = false
        found.alpha = 0
        tabRow.addSubview(found)
        addLayoutGuide(guide)
        NSLayoutConstraint.activate([
            guide.leadingAnchor.constraint(equalTo: leadingAnchor),
            guide.trailingAnchor.constraint(equalTo: trailingAnchor),
            guide.topAnchor.constraint(equalTo: topAnchor, constant: PanelTab.height),
            guide.heightAnchor.constraint(equalToConstant: Self.tabsGap)
        ])
        for (index, side) in sides.enumerated() {
            side.isEnabled = false
            addLayoutGuide(side)
            NSLayoutConstraint.activate([
                index == 0 ? side.leadingAnchor.constraint(equalTo: leadingAnchor)
                           : side.trailingAnchor.constraint(equalTo: trailingAnchor),
                side.widthAnchor.constraint(equalToConstant: 8),
                side.topAnchor.constraint(equalTo: topAnchor, constant: Self.tabRow),
                side.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func add(pages new: [UIView]) {
        pages = new
        for page in Set(new) { clip.addSubview(page) }
        showTab()
    }

    /// Where the page goes: under the tabs, to the sheet's foot.
    var pageFrame: CGRect {
        CGRect(x: Self.inset, y: Self.inset, width: bounds.width - Self.inset * 2,
               height: bounds.height - Self.tabRow - Self.inset * 2)
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] { focusTarget.map { [$0] } ?? [tabs[current]] }

    /// The add-on `step` away from the chosen one, among those unfolded.
    private func neighbour(_ step: Int) -> Int? {
        guard unfolded, let fold, fold.extras.contains(current + step) else { return nil }
        return current + step
    }

    /// Only Left and Right out of the links' row reach the sides: there they
    /// stop, and the next add-on's page opens with focus on its near card.
    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        guard let row = linksRow, context.previouslyFocusedView?.isDescendant(of: row) == true,
              !(context.nextFocusedView?.isDescendant(of: row) ?? false),
              context.focusHeading.contains(.left) || context.focusHeading.contains(.right),
              let next = neighbour(context.focusHeading.contains(.right) ? 1 : -1)
        else { return super.shouldUpdateFocus(in: context) }
        let going = context.focusHeading.contains(.right) ? Landing.first : .last
        DispatchQueue.main.async { [self] in
            slideLinks(going == .first ? 1 : -1) {
                landing = going
                // The tabs' pills cross over as the cards do.
                let fade = CATransition()
                fade.type = .fade
                fade.duration = Motion.moveDuration
                tabRow.layer.add(fade, forKey: "chosen")
                choose(next)
                focusTarget = row
                setNeedsFocusUpdate()
                updateFocusIfNeeded()
                focusTarget = nil
                landing = nil
            }
        }
        return false
    }

    /// The cards going out toward the side being left, the new ones coming in
    /// from the other, a page's width, as one strip, on the move spring. Only the
    /// picture moves (the row itself stays put and whole, so focus lands).
    /// A press mid-way settles the last one first.
    private var leaving: UIView?
    private func slideLinks(_ direction: CGFloat, _ change: () -> Void) {
        guard let row = linksRow, !row.isHidden, let page = row.superview else { return change() }
        leaving?.removeFromSuperview()
        row.layer.removeAnimation(forKey: "slide")
        // What shows, to the glass's edge: the cards the row holds past it
        // would otherwise sweep over the new ones.
        let reach = ShelfRow.over - Self.inset
        let seen = CGRect(x: row.bounds.minX + reach, y: row.bounds.minY,
                          width: row.bounds.width - reach * 2, height: row.bounds.height)
        guard let before = row.resizableSnapshotView(from: seen, afterScreenUpdates: false, withCapInsets: .zero)
        else { return change() }
        change()
        row.layoutIfNeeded()
        before.frame = CGRect(x: row.frame.minX + reach, y: row.frame.minY, width: seen.width, height: seen.height)
        page.insertSubview(before, aboveSubview: row)
        leaving = before
        let move = { (layer: CALayer, from: CGFloat, to: CGFloat) in
            let spring = CASpringAnimation(perceptualDuration: Motion.moveDuration, bounce: 0)
            spring.keyPath = "transform.translation.x"
            spring.fromValue = from
            spring.toValue = to
            spring.duration = spring.settlingDuration
            spring.fillMode = .forwards
            spring.isRemovedOnCompletion = false
            layer.add(spring, forKey: "slide")
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self, weak before] in
            before?.removeFromSuperview()
            // Only the latest slide clears the row: an earlier one's end mustn't cut it.
            guard let self, self.leaving === before else { return }
            self.leaving = nil
            row.layer.removeAnimation(forKey: "slide")
        }
        // The page's width plus a gap, so the strip reads as one.
        let distance = page.bounds.width + ShelfRow.gap
        move(before.layer, 0, -direction * distance)
        move(row.layer, direction * distance, 0)
        CATransaction.commit()
        CATransaction.flush()
    }

    /// The sides only while focus is on a link with an add-on beside its own.
    private func aimSides() {
        let onLinks = linksRow.map { row in (UIFocusSystem.focusSystem(for: self)?.focusedItem as? UIView)?.isDescendant(of: row) == true } ?? false
        for (index, side) in sides.enumerated() {
            side.isEnabled = onLinks && neighbour(index == 0 ? -1 : 1) != nil
            side.preferredFocusEnvironments = [tabs[current]]
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let panel = bounds.inset(by: UIEdgeInsets(top: Self.tabRow, left: 0, bottom: 0, right: 0))
        tabRow.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: PanelTab.height)
        tabRow.center = CGPoint(x: bounds.midX + (onPage ? ShelfShape.cardsIn : 0), y: PanelTab.height / 2)
        glass.frame = panel
        clip.frame = panel
        var x: CGFloat = 0
        for (index, tab) in tabs.enumerated() where !tab.isHidden && fold?.extras.contains(index) != true {
            tab.frame = CGRect(x: x, y: 0, width: tab.width, height: PanelTab.height)
            guard let fold, index == fold.tab else {
                x += tab.width + Self.tabSpacing
                continue
            }
            // Folded, they wait in its place, so they unfold from it.
            let start = x
            x += foldOnly ? 0 : unfolded ? Self.foldGap : tab.width + Self.tabSpacing
            for extra in fold.extras {
                let width = tabs[extra].width
                tabs[extra].frame = CGRect(x: unfolded ? x : start, y: 0, width: width, height: PanelTab.height)
                if unfolded { x += width + Self.tabSpacing }
            }
            let end = !inFold || fold.extras.isEmpty ? start : x - Self.tabSpacing + Self.refreshGap
            again.frame = CGRect(x: end, y: 0, width: PanelTab.height, height: PanelTab.height)
            let after = end + PanelTab.height + Self.foundGap
            found.frame = CGRect(x: after, y: 0, width: max(bounds.width - after, 0), height: PanelTab.height)
            x = end + PanelTab.height + Self.tabSpacing
        }
        mark?.frame = CGRect(x: bounds.width - Self.inset - PanelTab.height, y: 0,
                             width: PanelTab.height, height: PanelTab.height)
        for page in pages {
            page.frame = page is ShelfRow ? pageFrame.insetBy(dx: -ShelfRow.over, dy: 0) : pageFrame
        }
    }

    /// One tab unfolds into these; `preferred` is where it opens.
    func setFold(_ tab: Int, into titles: [String], preferred: Int?) {
        let old = fold.map { tabs[$0.extras].map(\.text) } ?? []
        // None at all still makes the fold: Refresh comes out with it (no
        // add-ons on the stage left nothing to focus, and Back stuck).
        if old != titles || fold == nil {
            let chosen = unfolded ? tabs[current].text : nil
            if let fold {
                for extra in tabs[fold.extras] { extra.removeFromSuperview() }
                tabs.removeSubrange(fold.extras)
                pages.removeSubrange(fold.extras)
            }
            let start = tabs.count
            for title in titles {
                let extra = PanelTab(title)
                extra.onPage = onPage
                tabRow.insertSubview(extra, belowSubview: again)
                tabs.append(extra)
                pages.append(pages[tab])
            }
            fold = (tab, start..<tabs.count)
            if current >= tabs.count || (chosen != nil && titles.isEmpty) { current = tab }
            if let chosen, let fold, let same = tabs[fold.extras].firstIndex(where: { $0.text == chosen }) {
                current = same
            }
        }
        lastExtra = fold.flatMap { fold in
            fold.extras.isEmpty ? nil : preferred.map { fold.extras.lowerBound + $0 } ?? fold.extras.lowerBound
        }
        // Nothing to fold back to: on the first add-on as it comes.
        if foldOnly, current == tab, let lastExtra { current = lastExtra }
        showFold()
        showTab()
        setNeedsLayout()
    }

    /// The add-on behind a tab of the fold, by its place in it.
    func extra(_ index: Int) -> Int? {
        guard let fold, fold.extras.contains(index) else { return nil }
        return index - fold.extras.lowerBound
    }

    private func showFold() {
        guard let fold else { return }
        again.alpha = inFold ? 1 : 0
        again.available = inFold
        found.alpha = again.alpha
        tabs[fold.tab].alpha = unfolded ? 0 : 1
        tabs[fold.tab].available = !unfolded
        for extra in fold.extras {
            tabs[extra].alpha = unfolded ? 1 : 0
            tabs[extra].available = unfolded
        }
    }

    func setTabHidden(_ index: Int, _ hidden: Bool) {
        tabs[index].isHidden = hidden
        if hidden, current == index, let other = tabs.firstIndex(where: { !$0.isHidden }) { choose(other) }
        setNeedsLayout()
    }

    func choose(_ index: Int) {
        let was = (unfolded, inFold)
        current = index
        if unfolded { lastExtra = index }
        if was != (unfolded, inFold) {
            showFound()
            showFoldMoving()
        }
        showTab()
    }

    private func showFoldMoving() {
        UIView.animate(withDuration: Motion.focusDuration, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0,
                       options: [.beginFromCurrentState, .overrideInheritedDuration, .overrideInheritedCurve]) {
            self.showFold()
            self.setNeedsLayout()
            self.layoutIfNeeded()
        }
    }

    /// Gone, its tabs up the bottom edge with the controls, or open. The peek
    /// fades and moves a little as they do.
    func move(to new: Place) {
        guard new != place else { return }
        if new == .open {
            pageWillOpen()
            // The minutes go on while it's open.
            clock?.invalidate()
            clock = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self, self.place == .open else { return timer.invalidate() }
                    self.showFound()
                }
            }
            // Focus lands on the folded tab and passes on to it, unfolding.
            if let held = heldExtra, let fold, let index = tabs[fold.extras].firstIndex(where: { $0.text == held }) {
                lastExtra = index
            }
            heldExtra = nil
            showTab()
        } else if place == .open, unfolded, let fold {
            // Folded as it goes; the page keeps its links until it's gone.
            heldExtra = tabs[current].text
            lastExtra = current
            current = fold.tab
            place = new
            for (index, tab) in tabs.enumerated() { tab.chosen = index == current }
            showFound()
            showFoldMoving()
            aimGuide()
        }
        if isHidden {
            pageWillPeek()
            isHidden = false
            alpha = 0
            transform = transform(for: .away)
        }
        place = new
        isUserInteractionEnabled = new == .open
        for tab in tabs { tab.marksChosen = new == .open }
        UIView.animate(withDuration: Motion.presentDuration, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0) {
            self.transform = self.transform(for: new)
        }
        UIView.animate(withDuration: Motion.fadeDuration) {
            self.alpha = new == .away ? 0 : 1
        } completion: { _ in
            if self.place == .away { self.isHidden = true }
        }
    }

    private func transform(for place: Place) -> CGAffineTransform {
        let page = superview?.bounds.height ?? 0
        let top = center.y - bounds.height / 2
        switch place {
        case .open: return .identity
        case .peek: return CGAffineTransform(translationX: 0, y: page - Self.tabRow - top)
        case .away: return CGAffineTransform(translationX: 0, y: page - Self.tabRow - top + Self.drop)
        }
    }

    /// How far it rises from the peek when it opens.
    var rise: CGFloat { transform(for: .peek).ty }

    /// Up from the tabs leaves it. A press that climbed to them reaches the
    /// controller after the focus has moved, so it has to have rested there.
    var closes: Bool { onTabs && Date().timeIntervalSince(reachedEdge) > 0.2 }

    /// The page as it opens or its tab comes up.
    func showPage(_ index: Int) {}
    func pageWillPeek() {}
    func pageWillOpen() {}
    func pageTakesFocus(_ index: Int) -> Bool { true }
    var pageFocus: UIFocusEnvironment { pages[current] }

    private func showTab() {
        for (index, tab) in tabs.enumerated() { tab.chosen = index == current }
        for page in pages { page.isHidden = page !== pages[current] }
        showPage(current)
        aimGuide()
    }

    private func aimGuide() {
        guide.isEnabled = pageTakesFocus(current) || !onTabs
        guide.preferredFocusEnvironments = onTabs ? [pageFocus] : [tabs[current]]
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        if (context.nextFocusedView is PanelTab) != (context.previouslyFocusedView is PanelTab) { reachedEdge = Date() }
        if let tab = context.nextFocusedView as? PanelTab, let fold, !fold.extras.isEmpty, tab === tabs[fold.tab] {
            // The folded tab passes its focus on to the one it unfolds into.
            choose(lastExtra ?? fold.extras.lowerBound)
            DispatchQueue.main.async {
                self.setNeedsFocusUpdate()
                self.updateFocusIfNeeded()
            }
        } else if let tab = context.nextFocusedView as? PanelTab, let index = tabs.firstIndex(of: tab), index != current {
            choose(index)
        } else {
            aimGuide()
        }
        aimSides()
    }
}

/// What's really going out, in two columns.
final class DetailsPage: UIView {
    struct Fact: Equatable {
        let label: String
        let value: String
    }

    /// One fact.
    private final class Row: UIView {
        private static let labelWidth: CGFloat = 170
        static let font = UIFont.systemFont(ofSize: 24)

        private let name = UILabel()
        private let value = RunningLine(font: font)
        private var fact = Fact(label: "", value: "")

        override init(frame: CGRect) {
            super.init(frame: frame)
            name.font = Self.font
            name.textColor = CueInk.ui(TextLevel.secondary)
            value.color = CueInk.ui(TextLevel.primary)
            addSubview(name)
            addSubview(value)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        func set(_ new: Fact) {
            guard new != fact else { return }
            fact = new
            name.text = new.label
            value.text = new.value
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            name.frame = CGRect(x: 0, y: 0, width: Self.labelWidth, height: bounds.height)
            value.frame = CGRect(x: Self.labelWidth, y: 0, width: bounds.width - Self.labelWidth, height: bounds.height)
        }

        func setRunning(_ running: Bool) { value.running = running }
    }

    private var rows: [Row] = []

    override func layoutSubviews() {
        super.layoutSubviews()
        let column = (bounds.width - 40) / 2
        // As the other tabs' cards: the first line's capitals level with the
        // cards' tops, the longer column's last baseline with their caption's.
        let font = Row.font
        let lines = max(leftCount, rows.count - leftCount)
        let pitch = (PlayerShelf.cardRow - font.capHeight) / CGFloat(max(lines - 1, 1))
        let capTop = (pitch - font.lineHeight) / 2 + font.ascender - font.capHeight
        let top = ShelfShape.rowInsets.top - capTop
        for (index, row) in rows.enumerated() {
            let left = index < leftCount
            row.frame = CGRect(x: left ? ShelfShape.rowInsets.left : bounds.midX + 20,
                               y: top + CGFloat(left ? index : index - leftCount) * pitch,
                               width: column, height: pitch)
        }
    }

    private var leftCount = 0

    /// The file on the left, what plays on the right.
    func show(left: [Fact], right: [Fact]) {
        let new = left + right
        leftCount = left.count
        while rows.count < new.count {
            let row = Row()
            rows.append(row)
            addSubview(row)
        }
        while rows.count > new.count { rows.removeLast().removeFromSuperview() }
        for (row, fact) in zip(rows, new) { row.set(fact) }
        setNeedsLayout()
    }

    func startRunning() {
        layoutIfNeeded()
        rows.forEach { $0.setRunning(true) }
    }

    func stopRunning() { rows.forEach { $0.setRunning(false) } }
}

/// A row of the shelf's cards, as Details' rows: their gap, and their way of
/// scrolling (`FixedFocusRowCell.windowOffset`): as many cards in full as fit,
/// once it has moved a sliver of the one before and after, moved on the move
/// spring as focus goes, never by the system.
class ShelfRow: UICollectionView {
    /// Details' gap, whatever the card's width.
    static let gap: CGFloat = 40
    /// The row reaches a card past the page on both sides (the widest, Raw's),
    /// so the cards leaving are still drawn as they slide under the glass's
    /// edge (a collection view drops cells outside its bounds).
    static let over = SourceCard.rawFace.width + gap

    init(item: CGSize) {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = item
        layout.minimumLineSpacing = Self.gap
        var insets = ShelfShape.rowInsets
        insets.left += Self.over
        insets.right += Self.over
        layout.sectionInset = insets
        super.init(frame: .zero, collectionViewLayout: layout)
        backgroundColor = .clear
        // The focused card and its shadow reach past the row; the shelf clips.
        clipsToBounds = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        remembersLastFocusedIndexPath = false
        isScrollEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// The first card shown in full.
    private var windowStart = 0

    /// Focus on `index`: the row follows.
    func follow(_ index: Int) {
        let offset = windowOffset(focusing: index)
        guard offset != contentOffset.x else { return }
        FixedFocusMotion.run(duration: Motion.moveDuration) {
            self.contentOffset = CGPoint(x: offset, y: 0)
        } completion: { _ in }
    }

    /// `index` first in view, at once (opening on what plays).
    func show(_ index: Int) {
        windowStart = index
        layoutIfNeeded()
        contentOffset = CGPoint(x: windowOffset(focusing: index), y: 0)
    }

    /// The cards' size changed: the same window, laid out again at once.
    fileprivate func settle(on index: Int) {
        layoutIfNeeded()
        contentOffset = CGPoint(x: windowOffset(focusing: index), y: 0)
    }

    private func windowOffset(focusing index: Int) -> CGFloat {
        let count = numberOfItems(inSection: 0)
        let card = (collectionViewLayout as? UICollectionViewFlowLayout)?.itemSize.width ?? 0
        let gap = Self.gap
        let pitch = card + gap
        // The page's width, without the reach past it.
        let width = bounds.width - Self.over * 2
        let room = width - 2 * (gap + FixedFocusMetrics.destinationSliver)
        let shown = max(1, Int((room + gap) / pitch))
        if index < windowStart { windowStart = index }
        if index > windowStart + shown - 1 { windowStart = index - shown + 1 }
        windowStart = min(windowStart, max(0, count - shown))
        guard windowStart > 0 else { return 0 }
        let insets = ShelfShape.rowInsets
        let edge = (width - CGFloat(shown) * card - CGFloat(shown - 1) * gap) / 2
        let content = insets.left + insets.right + CGFloat(count) * pitch - gap
        return min(insets.left + CGFloat(windowStart) * pitch - edge, max(0, content - width))
    }
}

/// The links' row, the stage's and the shelf's: Down held on a link (the
/// hold menus' 0.45 s) swaps the cards between Raw and Styled, a quick check
/// of what a link really says. For this list only: Settings → Playback →
/// Source Cards is left as it is, and the next list opens in its look.
/// Down does nothing else there (the cards are the bottom row); Play/Pause
/// stays the player's.
final class SourcesRow: ShelfRow {
    private var swapped = false
    /// The look its cards are drawn in.
    var style: SourceCardStyle { swapped ? SourceCardStyle.current.other : SourceCardStyle.current }

    init() {
        super.init(item: SourceCard.size(SourceCardStyle.current))
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        hold.minimumPressDuration = HoldMenu.holdDuration
        hold.allowedPressTypes = [NSNumber(value: UIPress.PressType.downArrow.rawValue)]
        hold.allowedTouchTypes = []
        addGestureRecognizer(hold)
    }

    @objc private func held(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began, focusedIndex != nil else { return }
        swapped.toggle()
        restyle()
    }

    private var focusedIndex: Int? {
        indexPathsForVisibleItems.first { cellForItem(at: $0)?.isFocused == true }?.item
    }

    /// The other look in one dissolve, the cards kept (and focus with them)
    /// at their new size, the row on the same link.
    private func restyle() {
        guard let layout = collectionViewLayout as? UICollectionViewFlowLayout else { return }
        let index = focusedIndex ?? indexPathsForVisibleItems.map(\.item).min() ?? 0
        let all = (0..<numberOfItems(inSection: 0)).map { IndexPath(item: $0, section: 0) }
        UIView.transition(with: self, duration: Motion.fadeDuration,
                          options: [.transitionCrossDissolve, .allowUserInteraction]) {
            UIView.performWithoutAnimation {
                layout.itemSize = SourceCard.size(self.style)
                layout.invalidateLayout()
                self.reconfigureItems(at: all)
                self.settle(on: index)
            }
        }
    }
}

enum ShelfShape {
    /// The cards' left edge in the sheet.
    static let cardsIn = PlayerSheet.inset + PlayerShelf.rowInsets.left
    /// On the stage's page: the cards at the rows' edge, the sheet's foot
    /// `StagePictureView.detailsInset` above the screen's (no glass: its
    /// inset there shows as nothing).
    static let stageX = Spotlight.screenInset - cardsIn
    static let stageWidth = 1920 - 2 * stageX
    static var stageTop: CGFloat {
        1080 - StagePictureView.detailsInset - PlayerShelf.height + PlayerSheet.inset
    }
    /// How far the stage scrolls for the links: the card from Details' place
    /// to `cardGap` above them, the row up from under it.
    static var stageScroll: CGFloat {
        StagePictureView.detailsCard.maxY + StagePictureView.cardGap - stageTop
    }
    /// Details' scroll (`Motion.verticalDuration`, the rows' no-bounce spring).
    static let stageScrollAnimation: Animation = .spring(duration: Motion.verticalDuration, bounce: 0)
    static let height = PlayerShelf.height
    static let rowInsets = PlayerShelf.rowInsets
}

/// The shelf's measures, for the stage's: it has the same shelf for the links.
/// The stage's source list: the player's sheet, open, its Sources the whole
/// row of tabs (the add-ons, Refresh, when they were found) over the links.
final class StageSheet: PlayerSheet, UICollectionViewDataSource, UICollectionViewDelegate {
    var onPick: (StreamEntry) -> Void = { _ in }
    var onRefresh: () -> Void = {}
    var onBack: () -> Void = {}

    private let row = SourcesRow()
    /// Links tried that didn't play (`rejectionKey`): marked, and focus
    /// starts past them.
    var failed: Set<String> = [] {
        didSet { if failed != oldValue { row.reloadData() } }
    }
    private var entries: [StreamEntry] = []
    private var addons: [String] = []
    private var shown: [StreamEntry] = []
    /// The card last on, else the first.
    private var preferred: UUID?
    /// Where focus starts, until the first link is in.
    private var waitsOnRefresh = true
    /// Focus has come in from the stage once.
    private var entered = false
    /// A card to focus once its add-on's page is in.
    private var pendingFocus = false

    init() {
        super.init(tabs: ["Sources"], height: PlayerShelf.height)
        foldOnly = true
        onPage = true
        row.dataSource = self
        row.delegate = self
        row.register(SourceCard.self, forCellWithReuseIdentifier: "card")
        add(pages: [row])
        linksRow = row
        again.action = { [weak self] in self?.onRefresh() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, place != .open else { return }
        // Open from the start: the stage fades in as a whole. The add-ons may
        // be in already: their tabs again, open, so Refresh comes out with them.
        UIView.performWithoutAnimation {
            move(to: .open)
            setFold(0, into: addons, preferred: nil)
        }
    }

    /// The links as they come, into a shelf that's there from the start
    /// (glass, the add-ons' tabs, Refresh searching).
    func update(entries new: [StreamEntry], addons names: [String], loading: Bool, active: Bool) {
        row.isUserInteractionEnabled = active
        guard new.map(\.id) != entries.map(\.id) || names != addons else { return }
        let first = entries.isEmpty
        let change = {
            self.entries = new
            self.addons = names
            self.setFold(0, into: names, preferred: nil)
            self.showPage(self.current)
        }
        if first {
            change()
            // The first links fade in; only the picture, so focus can land
            // on them meanwhile.
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.duration = Motion.fadeDuration
            row.layer.add(fade, forKey: "fade")
        } else {
            swapLinks(change)
        }
        // The first link in: focus on it, once, unless focus is already on a
        // card; past the links that didn't play.
        if waitsOnRefresh, let link = new.first(where: { !failed.contains($0.rejectionKey) }) ?? new.first {
            waitsOnRefresh = false
            let focused = UIFocusSystem.focusSystem(for: self)?.focusedItem as? UIView
            if !(focused?.isDescendant(of: row) ?? false) { focus(on: link.id) }
        }
    }

    /// Focus on a link: the first as it comes, the one picked when Back returns.
    /// SwiftUI's host above refuses UIKit's focus requests, so the tabs are
    /// out of focus for a moment and focus falls to the row's preferred card.
    func focus(on id: UUID) {
        preferred = id
        DispatchQueue.main.async { [self] in
            // The add-ons' names can come after the links: their page first.
            guard let index = shown.firstIndex(where: { $0.id == id }) else {
                pendingFocus = true
                return
            }
            pendingFocus = false
            row.show(index)
            guard let focused = UIFocusSystem.focusSystem(for: self)?.focusedItem as? UIView,
                  focused.isDescendant(of: tabRow) else { return }
            tabRow.isUserInteractionEnabled = false
            setNeedsFocusUpdate()
            // Back once focus has left them (`didUpdateFocus`), or in any case soon.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { tabRow.isUserInteractionEnabled = true }
        }
    }

    /// Focus falls in from the stage where SwiftUI likes (a tab): on to the
    /// card it should be on.
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        if !tabRow.isUserInteractionEnabled, let next = context.nextFocusedView, !next.isDescendant(of: tabRow) {
            tabRow.isUserInteractionEnabled = true
        }
        guard !entered, let next = context.nextFocusedView, next.isDescendant(of: self) else { return }
        entered = true
        if !waitsOnRefresh, let id = shown.first(where: { $0.id == preferred })?.id ?? shown.first?.id ?? preferred {
            focus(on: id)
        }
    }

    /// Refresh first, while there's nothing else.
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        focusTarget.map { [$0] } ?? (waitsOnRefresh || addons.isEmpty ? [again] : [row])
    }

    /// The chosen add-on's links, on the card last on, else from the start.
    override func showPage(_ index: Int) {
        let addon = extra(index).map { addons[$0] }
        shown = addon.map { addon in entries.filter { $0.addonName == addon } } ?? []
        if let landing { preferred = (landing == .first ? shown.first : shown.last)?.id }
        row.reloadData()
        row.show(shown.firstIndex { $0.id == preferred } ?? 0)
        // The link asked for, else this page's first (the first link can be another add-on's).
        if pendingFocus, let id = shown.first(where: { $0.id == preferred })?.id ?? shown.first?.id { focus(on: id) }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { shown.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "card", for: indexPath)
        let entry = shown[indexPath.item]
        (cell as? SourceCard)?.show(entry, style: row.style, playing: false, failed: failed.contains(entry.rejectionKey))
        return cell
    }

    func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
        shown.isEmpty ? nil : IndexPath(item: shown.firstIndex { $0.id == preferred } ?? 0, section: 0)
    }

    func collectionView(_ collectionView: UICollectionView, didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
                        with coordinator: UIFocusAnimationCoordinator) {
        guard let next = context.nextFocusedIndexPath else { return }
        preferred = shown[next.item].id
        row.follow(next.item)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        // The release of the hold that opened the list isn't a pick.
        guard !HoldMenu.shared.releasePending else { return }
        onPick(shown[indexPath.item])
    }

    /// Back here never reaches SwiftUI's handler.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .menu }) { onBack() } else { super.pressesBegan(presses, with: event) }
    }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !presses.contains(where: { $0.type == .menu }) { super.pressesEnded(presses, with: event) }
    }
}

/// Down: the stream's details, the show's episodes, as Home's cards, and the
/// links, in the add-ons' order. A film has no episodes. Opens on the tabs; a
/// page's focus starts on what's playing.
final class PlayerShelf: PlayerSheet, UICollectionViewDataSource, UICollectionViewDelegate {
    struct Episode {
        let item: MetaItem
        let subtitle: String?
        let state: FixedFocusCardState
        let playing: Bool
        let pick: () -> Void
    }

    struct Source {
        let entry: StreamEntry
        let addon: String
        let playing: Bool
        let pick: () -> Void

        /// The same link, whoever's copy: refreshed entries are new values.
        var key: String {
            "\(entry.stream.url ?? entry.stream.infoHash ?? "")|\(entry.stream.title ?? "")|\(playing)"
        }
    }

    private enum Tab: Int { case details, episodes, sources }
    var showingDetails: Bool { current == Tab.details.rawValue }

    /// A little smaller than Details' episode cards (300 tall): three in full
    /// and the next one peeking, and once moved three with slivers.
    private static let cardHeight: CGFloat = 280
    static let card = CGSize(width: FixedFocusMetrics.landscapeWidth(height: cardHeight), height: cardHeight)
    private static let growth: CGFloat = 15
    static let rowInsets = UIEdgeInsets(top: growth, left: 8, bottom: growth, right: 8)
    /// A card and its one caption line (an episode's name), to the line's
    /// baseline: what shows, so it sits centred in the page.
    static let cardRow = card.height + FixedFocusMetrics.infoGap + captionBaseline
    /// The caption's baseline below its line's top (`FixedFocusDestinationCell`:
    /// a 30 pt line, the text centred in it).
    private static let captionBaseline: CGFloat = {
        let font = UIFont.systemFont(ofSize: 22)
        return ((30 - font.lineHeight) / 2 + font.ascender).rounded()
    }()
    static let height = PlayerSheet.tabRow + PlayerSheet.inset * 2 + cardRow + growth * 2
    /// Its foot above the screen's.
    static let margin: CGFloat = 30

    /// Filled as it opens: what's playing may have changed.
    var fill: () -> (episodes: [Episode], sources: [Source]) = { ([], []) }

    let details = DetailsPage()
    private let episodesRow = ShelfRow(item: CGSize(width: PlayerShelf.card.width, height: PlayerShelf.cardRow))
    private let sourcesRow = SourcesRow()
    private var episodes: [Episode] = []
    private var sources: [Source] = []
    /// The chosen add-on's: Sources unfolds into the add-ons.
    private var shown: [Source] = []
    private var addons: [String] = []

    init() {
        super.init(tabs: ["Details", "Episodes", "Sources"], height: Self.height)
        for row in [episodesRow, sourcesRow] {
            row.dataSource = self
            row.delegate = self
        }
        episodesRow.register(FixedFocusDestinationCell.self, forCellWithReuseIdentifier: "card")
        sourcesRow.register(SourceCard.self, forCellWithReuseIdentifier: "card")
        add(pages: [details, episodesRow, sourcesRow])
        linksRow = sourcesRow
    }

    override func pageTakesFocus(_ index: Int) -> Bool { index != Tab.details.rawValue }

    /// Its tabs show from here, so they have to be right.
    override func pageWillPeek() {
        let filled = fill()
        setTabHidden(Tab.episodes.rawValue, filled.episodes.isEmpty)
        unfold(filled.sources)
    }

    override func pageWillOpen() {
        (episodes, sources) = fill()
        setTabHidden(Tab.episodes.rawValue, episodes.isEmpty)
        unfold(sources)
        layoutIfNeeded()
        episodesRow.reloadData()
        episodesRow.show(episodes.firstIndex(where: \.playing) ?? 0)
    }

    /// Refresh's links, found while it's open: changed, the page swaps them in
    /// one fade; the same links stay put.
    func refreshSources() {
        let fresh = fill().sources
        guard fresh.map(\.key) != sources.map(\.key) else { return }
        swapLinks {
            sources = fresh
            unfold(sources)
        }
    }

    /// The add-ons in their order, opening on the one that's playing.
    private func unfold(_ sources: [Source]) {
        var seen = Set<String>()
        addons = sources.map(\.addon).filter { seen.insert($0).inserted }
        let playing = sources.first(where: \.playing).flatMap { addons.firstIndex(of: $0.addon) }
        setFold(Tab.sources.rawValue, into: addons, preferred: playing)
    }

    /// The links of the chosen add-on, on what's playing, else from the start.
    override func showPage(_ index: Int) {
        guard index == Tab.sources.rawValue || extra(index) != nil else { return }
        let addon = extra(index).map { addons[$0] }
        shown = addon.map { addon in sources.filter { $0.addon == addon } } ?? sources
        sourcesRow.reloadData()
        sourcesRow.show(landingIndex ?? shown.firstIndex(where: \.playing) ?? 0)
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        collectionView === episodesRow ? episodes.count : shown.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "card", for: indexPath)
        if let card = cell as? FixedFocusDestinationCell {
            let episode = episodes[indexPath.item]
            card.configure(episode.item, subtitle: episode.subtitle, index: indexPath.item, rowCell: nil,
                           card: Self.card, cardState: episode.state)
        } else if let card = cell as? SourceCard {
            let source = shown[indexPath.item]
            card.show(source.entry, style: sourcesRow.style, playing: source.playing, overFilm: true)
        }
        return cell
    }

    func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
        (collectionView === episodesRow ? episodes.firstIndex(where: \.playing)
                                        : landingIndex ?? shown.firstIndex(where: \.playing))
            .map { IndexPath(item: $0, section: 0) }
    }

    /// From the add-on beside it: its near card.
    private var landingIndex: Int? {
        guard let landing, !shown.isEmpty else { return nil }
        return landing == .first ? 0 : shown.count - 1
    }

    func collectionView(_ collectionView: UICollectionView, didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
                        with coordinator: UIFocusAnimationCoordinator) {
        if let next = context.nextFocusedIndexPath { (collectionView as? ShelfRow)?.follow(next.item) }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        if collectionView === episodesRow {
            episodes[indexPath.item].pick()
        } else {
            shown[indexPath.item].pick()
        }
    }
}
