import SwiftUI

/// One row: its name and a horizontal collection view of posters.
final class FixedFocusRowCell: UICollectionViewCell, UICollectionViewDataSource,
                               UICollectionViewDelegateFlowLayout {
    private(set) var rowIndex = 0
    private weak var controller: FixedFocusRowsController?
    private let title = UILabel()
    private let strip: UICollectionView
    private var row: HomeRow? {
        guard let controller, controller.rows.indices.contains(rowIndex) else { return nil }
        return controller.rows[rowIndex]
    }
    private var selectedIndex: Int { row.flatMap { controller?.selected[$0.id] } ?? 0 }
    /// Focus kept at the first card's spot (`FixedFocusRows.anchoredRowIDs`).
    var isAnchored: Bool { row.map { controller?.anchoredRowIDs.contains($0.id) == true } ?? false }
    /// Only the focused row has a grown cell; the others are all posters.
    private var isFocusRow: Bool { controller?.focusedRow == rowIndex }

    /// A moving-focus row's captions only while it has focus: rows above
    /// and below show only their cards (`hasCaptions`).
    private var captionsShown: Bool { isFocusRow && controller?.hasCaptions(rowIndex) == true }
    func applyCaptions() {
        guard let destinationStrip else { return }
        for case let card as FixedFocusDestinationCell in destinationStrip.visibleCells {
            card.setCaptionShown(captionsShown)
            card.setDetailsShown(isFocusRow, animated: true)
        }
        // The cards' badges, rating and facts only in the focused row.
        for case let card as FixedFocusShowcaseCell in destinationStrip.visibleCells {
            card.setDetailsShown(isFocusRow, animated: true)
        }
        box?.setDetailsShown(isFocusRow, animated: true)
    }

    /// Landscape cards (Continue Watching's, Search's rows).
    var isLandscape: Bool { controller?.isLandscape(rowIndex) == true }
    /// Its box at the posters' size (no wide card).
    /// A destination row: its own strip (native scrolling, system lift).
    var isDestination: Bool { controller?.isDestination(rowIndex) == true }
    private var destinationStrip: UICollectionView?
    /// The cards' size.
    var cardHeight: CGFloat { controller?.cardHeight(rowIndex) ?? FixedFocusMetrics.height }
    var cardWidth: CGFloat {
        isLandscape ? FixedFocusMetrics.landscapeWidth(height: cardHeight) : FixedFocusMetrics.posterWidth
    }
    /// The billboard: no name, invisible cells (focus targets only).
    var isFeatured: Bool { controller?.isFeatured(rowIndex) == true }
    /// A header button takes focus while the row has it: from the cards
    /// only the selected one (Up lands on the row's season), along the
    /// header any.
    func headerFocusable(_ button: FixedFocusHeaderButton) -> Bool {
        guard controller?.headerShown(rowIndex) == true else { return false }
        if button.selected { return true }
        let focused = UIFocusSystem.focusSystem(for: self)?.focusedItem
        return (focused as? FixedFocusHeaderButton)?.rowCell === self
    }

    /// The header's selected button (nil: no header showing).
    var headerFocusTarget: UIView? {
        guard controller?.headerShown(rowIndex) == true, let header = controller?.header(rowIndex),
              headerButtons.indices.contains(header.selected) else { return nil }
        return headerButtons[header.selected]
    }
    /// The cards' top: under the name (and its line, if any).
    var cardsTop: CGFloat { FixedFocusMetrics.titleHeight + (controller?.titleExtra(rowIndex) ?? 0) }
    /// A row's name.
    static let titleFont = UIFont.systemFont(ofSize: Spotlight.headerTitleSize, weight: .semibold)
    /// Waiting under the billboard: the row's cards don't show (they stay
    /// focusable).
    var concealed = false {
        didSet {
            // (A destination row's list through a mask, not its alpha: the
            // focus engine skips everything in a fully transparent view, and
            // Down from the billboard went past the row.)
            if concealed, !oldValue, let travel = concealTravel, stripHost.mask == nil {
                UIView.performWithoutAnimation {
                    applyConcealMask(concealed: false, travel: travel)
                }
            }
            applyConcealMask()
        }
    }
    /// RIGID billboard (Details): concealed, the cards are cut off by a LINE
    /// at their top instead of hidden whole; shown, the line is this much
    /// lower (past them). Changed inside the scroll it moves with the row's
    /// curve against the row's own move — so it stays put on the screen and
    /// the cards rise out from under it (no fade, no pop).
    var concealTravel: CGFloat? {
        didSet { if concealTravel != oldValue { applyConcealMask() } }
    }

    private func applyConcealMask() {
        guard let travel = concealTravel else {
            if concealed {
                let over = FixedFocusStripLayout.overscan
                concealMask.alpha = 0
                concealMask.frame = stripHost.bounds.insetBy(dx: -2 * over, dy: -200)
                stripHost.mask = concealMask
            } else {
                stripHost.mask = nil
            }
            return
        }
        guard concealed || stripHost.mask != nil else { return }
        applyConcealMask(concealed: concealed, travel: travel)
    }

    private func applyConcealMask(concealed: Bool, travel: CGFloat) {
        let over = FixedFocusStripLayout.overscan
        let base = stripHost.bounds.insetBy(dx: -2 * over, dy: -200)
        concealMask.alpha = 1
        // (Stretched to the cards' top, or past them by the travel.)
        // (Shown: past the cards' end however tall they are — a Top 10's
        // grid is taller than the travel.)
        let line = cardsTop - stripHost.frame.minY + (concealed ? 0 : max(travel, cardHeight + 200))
        concealMask.frame = CGRect(x: base.minX, y: base.minY, width: base.width, height: line - base.minY)
        stripHost.mask = concealMask
    }

    /// Drops the offscreen mask once a billboard reveal scroll settles.
    func releaseConcealMaskIfOpen() {
        guard !concealed else { return }
        stripHost.mask = nil
    }
    /// Hides a destination row's list while it waits under the billboard.
    private let concealMask = UIView()
    /// The name's brightness (see the controller's `titleAlpha`).
    var titleAlpha: CGFloat = 1 {
        didSet { applyHeader() }
    }
    /// How far the name sits above its usual place over the cards (the next
    /// row's, waiting under the billboard: up on the billboard).
    var titleLift: CGFloat = 0 {
        didSet {
            // (Unchanged: a move under way stays — a Left/Right mid-scroll.)
            guard titleLift != oldValue else { return }
            titleHolder.layer.removeAnimation(forKey: "lift")
            titleHolder.transform = CGAffineTransform(translationX: 0, y: -titleLift)
        }
    }
    private let titleHolder = UIView()
    /// The name stepping up out of a focused card's way, as the captions
    /// step down (inside the holder, apart from its lift).
    private let titleRoomView = UIView()
    /// How far the name has stepped up (see `applyNameRoom`).
    private var nameRoom: CGFloat = 0
    /// The name makes room for the focused card when that card grows
    /// under it: a fixed row's box while the row has focus; a moving-focus
    /// row's card while it's under the name (the row's first cards).
    /// Inside the surrounding animation (the row's move).
    func applyNameRoom(focusing index: Int? = nil) {
        var room: CGFloat = 0
        if isFocusRow, !isFeatured, controller?.custom(rowIndex) == nil {
            if let cv = destinationStrip, let controller {
                let focused = index ?? (UIFocusSystem.focusSystem(for: self)?.focusedItem as? UICollectionViewCell)
                    .flatMap { $0.superview === cv ? cv.indexPath(for: $0)?.item : nil }
                if let focused, let frame = cv.layoutAttributesForItem(at: IndexPath(item: focused, section: 0))?.frame,
                   frame.minY < 1 {
                    let card = controller.destinationCard(rowIndex)
                    let lift = FixedFocusMetrics.focusLift(card)
                    let centre = frame.midX - cv.contentOffset.x + cv.frame.minX + stripHost.frame.minX
                    let half = card.width * (1 + lift) / 2
                    let nameEnd = FixedFocusMetrics.titleInset + title.intrinsicContentSize.width
                    if centre - half < nameEnd, centre + half > FixedFocusMetrics.titleInset {
                        room = card.height * lift / 2
                    }
                }
            }
        }
        guard room != nameRoom else { return }
        nameRoom = room
        // On the card's own timing (it grows on the move's spring, also
        // inside Up/Down's longer one): on the row's, the card rose ahead
        // of the name and the gap between them closed up mid-move.
        // (Core Animation: a nested UIView animation takes the outer spring.)
        let layer = titleRoomView.layer
        let from = layer.presentation()?.transform ?? layer.transform
        layer.transform = CATransform3DMakeTranslation(0, -room, 0)
        guard UIView.inheritedAnimationDuration > 0 else { layer.removeAnimation(forKey: "room"); return }
        let move = CASpringAnimation(perceptualDuration: Motion.moveDuration, bounce: 0)
        move.duration = move.settlingDuration
        move.keyPath = "transform"
        move.fromValue = from
        layer.add(move, forKey: "room")
    }
    /// A placeholder row's name still to come (`FixedFocusRows.placeholderRows`).
    private let titleBar = FixedFocusPlaceholder()

    /// The row's name accessory (see `FixedFocusRows.rowTitleAccessories`):
    /// on its own line under the name, shown while the row has focus.
    private var accessory: UIHostingController<AnyView>?

    func showAccessory() {
        guard let controller, let row else { return }
        guard let view = controller.rowTitleAccessories[row.id] else {
            accessory?.view.isHidden = true
            return
        }
        if let accessory {
            accessory.rootView = view
            accessory.view.isHidden = false
        } else {
            let host = UIHostingController(rootView: view)
            host.view.backgroundColor = .clear
            host.view.isUserInteractionEnabled = false
            host.safeAreaRegions = []
            accessory = host
        }
        // (Under a header: in its block — they move as one.)
        if let host = accessory?.view {
            let parent = controller.header(rowIndex) != nil ? headerBlock : contentView
            if host.superview !== parent { parent.addSubview(host) }
        }
        setNeedsLayout()
        placeAccessory()
        applyAccessory()
    }

    func applyAccessory() { accessory?.view.alpha = isFocusRow ? 1 : 0 }

    private func placeAccessory() {
        if let host = accessory?.view {
            // Its own line: under the name, centred in the extra room (above
            // the usual gap to the cards) — or under the header, in its room.
            let size = host.sizeThatFits(CGSize(width: 1920, height: 200))
            let y: CGFloat
            if controller?.header(rowIndex) != nil {
                let room = FixedFocusRowsController.headerAccessoryHeight
                y = FixedFocusHeaderButton.height + FixedFocusRowsController.headerAccessoryGap + (room - size.height) / 2
            } else {
                let room = FixedFocusRowsController.titleAccessoryHeight
                y = FixedFocusMetrics.titleLine + (room - size.height) / 2 + 4
            }
            host.frame = CGRect(x: FixedFocusMetrics.titleInset, y: y, width: size.width, height: size.height)
        }
    }

    /// A custom row's view (see `FixedFocusRows.customRows`), where the
    /// cards would be — over them, so its focusable parts aren't covered.
    private var customHost: UIHostingController<AnyView>?

    func showCustom() {
        guard let controller else { return }
        guard let custom = controller.custom(rowIndex) else {
            customHost?.view.isHidden = true
            return
        }
        let view = controller.environment(custom.view)
        if let customHost {
            customHost.rootView = view
            customHost.view.isHidden = false
        } else {
            let host = UIHostingController(rootView: view)
            host.view.backgroundColor = .clear
            host.safeAreaRegions = []
            // (A child of the rows: focus and the environment reach it. Under
            // the row's name: what it draws may reach up behind it.)
            controller.addChild(host)
            contentView.insertSubview(host.view, belowSubview: titleHolder)
            host.didMove(toParent: controller)
            customHost = host
        }
        setNeedsLayout()
    }

    /// The row's header (see `FixedFocusRows.rowHeaders`): season buttons in
    /// the name's place while the row has focus — the name gives way.
    private var headerButtons: [FixedFocusHeaderButton] = []
    private let headerStack = UIStackView()
    /// The header scrolls along: tvOS keeps the focused button in view; from
    /// the cards, the row's season is brought in (`revealSelected`).
    private let headerScroll = UIScrollView()
    /// The header and the line under it (the row's accessory), shown and
    /// hidden as one (see `moveHeader`).
    private let headerBlock = UIView()
    private var revealedSelection: Int?

    /// Focus back to the row's current card (Select on the header).
    func focusCards() {
        controller?.run(FixedFocusRowsCommand(action: .focusRow(rowID: row?.id ?? "")))
    }

    func showHeader() {
        guard let controller else { return }
        let labels = controller.header(rowIndex)?.labels ?? []
        if headerButtons.map(\.label) != labels {
            headerButtons.forEach { $0.removeFromSuperview() }
            headerButtons = labels.enumerated().map { index, label in
                let button = FixedFocusHeaderButton(label: label, index: index)
                button.rowCell = self
                headerStack.addArrangedSubview(button)
                return button
            }
        }
        applyHeader(animated: false)
        // (The line under it moves into / out of its block.)
        showAccessory()
    }

    /// The header or the name, whichever the row's state says; the selected
    /// button marked.
    func applyHeader(animated: Bool = true) {
        let header = controller?.header(rowIndex)
        let shown = controller?.headerShown(rowIndex) == true
        for button in headerButtons { button.selected = button.index == header?.selected }
        if let selected = header?.selected, selected != revealedSelection {
            revealedSelection = selected
            revealSelected(animated: animated && shown)
        }
        // (Hidden by Up's `moveHeader`; shown again with the header.)
        if shown, headerBlock.alpha != 1 { UIView.performWithoutAnimation { headerBlock.alpha = 1 } }
        let trading = shown || headerStack.alpha != 0
        let apply = {
            self.headerStack.alpha = shown ? 1 : 0
            // (Never a fade where the name and the header trade places in
            // the billboard's move — `moveHeader`. Otherwise the name
            // brightens with the row's move, as the row itself does.)
            if trading {
                UIView.performWithoutAnimation { self.title.alpha = shown ? 0 : self.titleAlpha }
            } else {
                self.title.alpha = self.titleAlpha
            }
        }
        if animated, headerStack.alpha != (shown ? 1 : 0) {
            UIView.animate(withDuration: Motion.fadeDuration, delay: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction], animations: apply)
        } else {
            apply()
        }
    }

    /// Down from the billboard (`entering`) / Up to it, on the row's move
    /// (its timing over even steps of its progress, or — `timing` nil — a
    /// spring's sampled progress): the header's offset below its place
    /// along `fade`; the name's lift and opacity along `lift` and
    /// `titleOpacity` at `scale` (its ⌄ with it); then the end state.
    /// The name alone moving (`lift` along the move) — a row without a
    /// header (Details' one season).
    func moveTitle(lift: [CGFloat], timing: CAMediaTimingFunction?, duration: Double) {
        UIView.performWithoutAnimation { titleLift = lift.last ?? 0 }
        let animation = CAKeyframeAnimation(keyPath: "transform.translation.y")
        animation.values = lift.map { NSNumber(value: Double(-$0)) }
        animation.keyTimes = lift.indices.map { NSNumber(value: Double($0) / Double(max(lift.count - 1, 1))) }
        animation.calculationMode = .linear
        animation.timingFunction = timing
        animation.duration = duration
        titleHolder.layer.add(animation, forKey: "lift")
    }

    func moveHeader(fade: [CGFloat], lift: [CGFloat], titleOpacity: [CGFloat], scale: CGFloat,
                    timing: CAMediaTimingFunction?, duration: Double, entering: Bool) {
        let times = fade.indices.map { NSNumber(value: Double($0) / Double(max(fade.count - 1, 1))) }
        func keyframes(_ keyPath: String, _ values: [CGFloat]) -> CAKeyframeAnimation {
            let animation = CAKeyframeAnimation(keyPath: keyPath)
            animation.values = values.map { NSNumber(value: Double($0)) }
            animation.keyTimes = times
            animation.calculationMode = .linear
            animation.timingFunction = timing
            animation.duration = duration
            return animation
        }
        UIView.performWithoutAnimation {
            // (The block's own value at its end too: a move hurried —
            // `hurryMoves` — runs from what's shown to it; left shown, the
            // map flashed back after Up.)
            headerBlock.alpha = entering ? 1 : 0
            accessory?.view.alpha = entering ? 1 : 0
            headerStack.alpha = entering ? 1 : 0
            title.alpha = entering ? 0 : titleAlpha
            titleLift = lift.last ?? 0
            titleScale = scale
        }
        let ones = [CGFloat](repeating: 1, count: fade.count)
        // (The block fades; inside it both are shown throughout.)
        headerBlock.layer.add(keyframes("opacity", fade), forKey: "opacity")
        accessory?.view.layer.add(keyframes("opacity", ones), forKey: "opacity")
        headerStack.layer.add(keyframes("opacity", ones), forKey: "opacity")
        titleHolder.layer.add(keyframes("transform.translation.y", lift.map { -$0 }), forKey: "lift")
        title.layer.add(keyframes("opacity", titleOpacity), forKey: "opacity")
    }

    /// The row's season in view (a step across a season seam, opening on
    /// a later season) — not while focus is on the header: tvOS scrolls it.
    private func revealSelected(animated: Bool) {
        guard let index = revealedSelection, headerButtons.indices.contains(index),
              !headerButtons.contains(where: \.isFocused) else { return }
        layoutIfNeeded()
        let frame = headerButtons[index].frame.offsetBy(dx: headerStack.frame.minX, dy: 0)
        let inset = FixedFocusMetrics.inset
        let width = headerScroll.bounds.width
        let maxX = max(headerScroll.contentSize.width - width, 0)
        var x = headerScroll.contentOffset.x
        if frame.maxX + inset > x + width { x = frame.maxX + inset - width }
        if frame.minX - inset < x { x = frame.minX - inset }
        x = min(max(x, 0), maxX)
        guard x != headerScroll.contentOffset.x else { return }
        let move = { self.headerScroll.contentOffset.x = x }
        if animated {
            UIView.animate(withDuration: Motion.moveDuration, delay: 0,
                           usingSpringWithDamping: 1, initialSpringVelocity: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction], animations: move)
        } else {
            move()
        }
    }

    /// The name's size (the next row's, on the billboard: smaller).
    var titleScale: CGFloat = 1 {
        didSet {
            guard titleScale != oldValue else { return }
            title.layer.removeAnimation(forKey: "scale")
            title.transform = CGAffineTransform(scaleX: titleScale, y: titleScale)
        }
    }
    private let layout = FixedFocusStripLayout()

    override init(frame: CGRect) {
        strip = FixedFocusStripView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: frame)
        // The billboard's invisible cards: not while its focus is outside
        // (Details' buttons) — neither they nor the list in their place.
        (strip as? FixedFocusStripView)?.selfFocus = { [weak self] in !(self?.billboardCardsOff ?? false) }
        layout.cardWidth = { [weak self] in self?.cardWidth ?? FixedFocusMetrics.posterWidth }
        layout.cardHeight = { [weak self] in self?.cardHeight ?? FixedFocusMetrics.height }
        clipsToBounds = false
        contentView.clipsToBounds = false
        title.font = Self.titleFont
        // Secondary: Apple TV's are ~50 %, primary read too bright.
        title.textColor = CueInk.ui(TextLevel.secondary)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: FixedFocusRowCell, _) in
            cell.setTitle(cell.row?.title)
        }
        // The name in a holder: the holder lifts (`titleLift`), the name in
        // it scales from its left edge (`titleScale`).
        title.layer.anchorPoint = CGPoint(x: 0, y: 0.5)
        titleRoomView.addSubview(title)
        titleBar.isHidden = true
        titleRoomView.addSubview(titleBar)
        titleHolder.addSubview(titleRoomView)
        contentView.addSubview(titleHolder)
        headerStack.axis = .horizontal
        headerStack.spacing = FixedFocusHeaderButton.spacing
        headerStack.alpha = 0
        headerScroll.clipsToBounds = false
        headerScroll.hideScrollBars()
        headerScroll.contentInsetAdjustmentBehavior = .never
        headerScroll.addSubview(headerStack)
        headerBlock.addSubview(headerScroll)
        contentView.addSubview(headerBlock)
        strip.backgroundColor = .clear
        strip.clipsToBounds = false
        strip.isScrollEnabled = false
        strip.showsHorizontalScrollIndicator = false
        strip.contentInsetAdjustmentBehavior = .never
        strip.remembersLastFocusedIndexPath = true
        strip.dataSource = self
        strip.delegate = self
        strip.register(FixedFocusPosterCell.self, forCellWithReuseIdentifier: "poster")
        stripHost.addSubview(strip)
        contentView.addSubview(stripHost)
        // The header over the cards' host (it spans the cell): it must not
        // be covered, or tvOS won't focus it.
        // (The name too: as a control it must not be covered either.)
        contentView.bringSubviewToFront(titleHolder)
        contentView.bringSubviewToFront(headerBlock)

    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        // (Last: once the strip has its size.)
        defer { applyPendingAim() }
        // (Bounds and centre: the name may be lifted — a transform.)
        // (Wide: as a control, Up from any card finds it.)
        titleHolder.bounds = CGRect(x: 0, y: 0, width: 1700, height: FixedFocusMetrics.titleLine)
        titleHolder.center = CGPoint(x: FixedFocusMetrics.titleInset + 850,
                                     y: FixedFocusMetrics.titleLine / 2 + FixedFocusMetrics.titleDrop)
        titleRoomView.bounds = titleHolder.bounds
        titleRoomView.center = CGPoint(x: titleHolder.bounds.midX, y: titleHolder.bounds.midY)
        title.bounds = CGRect(x: 0, y: 0, width: 1200, height: FixedFocusMetrics.titleLine)
        title.center = CGPoint(x: 0, y: FixedFocusMetrics.titleLine / 2)
        let barHeight = (Self.titleFont.pointSize * 0.72).rounded()
        titleBar.layer.cornerRadius = barHeight / 2
        titleBar.frame = CGRect(x: 0, y: (FixedFocusMetrics.titleLine - barHeight) / 2, width: 300, height: barHeight)
        placeAccessory()
        customHost?.view.frame = CGRect(x: 0, y: cardsTop, width: bounds.width, height: cardHeight)
        let headerSize = headerStack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        headerBlock.frame = CGRect(x: 0, y: 0, width: bounds.width, height: cardsTop)
        headerScroll.bounds.size = CGSize(width: bounds.width, height: FixedFocusHeaderButton.height)
        headerScroll.center = CGPoint(x: bounds.width / 2, y: FixedFocusHeaderButton.height / 2)
        headerStack.frame = CGRect(x: FixedFocusMetrics.inset, y: 0,
                                   width: headerSize.width, height: FixedFocusHeaderButton.height)
        headerScroll.contentSize = CGSize(width: headerSize.width + 2 * FixedFocusMetrics.inset,
                                          height: FixedFocusHeaderButton.height)
        // Wider than the screen on both sides: posters sliding in or out at
        // the edges keep their cells and SLIDE (outside the visible area
        // UIKit creates / drops them with a fade, in place).
        let over = FixedFocusStripLayout.overscan
        strip.frame = CGRect(x: -over, y: cardsTop,
                             width: 1920 + 2 * over, height: cardHeight)
        // The billboard's picture: the whole screen while this row is at the
        // focus spot (its edge below).
        stage?.frame = CGRect(x: 0, y: -FixedFocusMetrics.rowTop, width: 1920,
                              height: StagePictureView.pictureSize.height)
        stripHost.frame = bounds
        destinationStrip?.frame = stripFrame
        // Covers the list wherever its cards (and their lift) reach.
        UIView.performWithoutAnimation { applyConcealMask() }
        // The box at the spot (made before the strip had its place).
        if let box, box.frame.origin != boxFrame.origin {
            UIView.performWithoutAnimation { box.frame = boxFrame }
        }
    }

    /// Holds the strip.
    private let stripHost = UIView()

    /// The Featured row: the billboard's picture (see `StagePictureView`).
    private var stage: StagePictureView?

    func showStage(_ item: MetaItem, direction: CGFloat, animated: Bool) {
        // Full screen: TMDB's ORIGINAL file, whatever size the pick came
        // with (a saved pick or cached catalog may still carry a smaller
        // rendition — soft on a 4K TV).
        placeStage(TMDBService.originalSize(item.background) ?? item.poster, item: item,
                   direction: direction, animated: animated)
    }

    private func placeStage(_ url: String?, item: MetaItem, direction: CGFloat, animated: Bool) {
        guard isFeatured else { return }
        let url = controller?.billboardPicture ?? url
        // Pinned: the controller's, not part of this row.
        if let pinned = controller?.pinnedStage {
            stage?.removeFromSuperview()
            stage = nil
            pinned.show(url, item: item, direction: direction, animated: animated)
            return
        }
        if stage == nil {
            let view = StagePictureView()
            contentView.insertSubview(view, at: 0)
            stage = view
            setNeedsLayout()
            layoutIfNeeded()
        }
        stage?.show(url, item: item, direction: direction, animated: animated)
    }

    /// The catalog (and its titles and art) this cell last showed.
    private var shownRow: (id: String, content: [String])?

    /// The name coming down into place (see the controller's
    /// `revealNextNameIfNew`).
    func revealTitle() {
        let alpha = title.alpha
        title.alpha = 0
        UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            self.title.alpha = alpha
        }
        let drop = CABasicAnimation(keyPath: "transform.translation.y")
        drop.fromValue = -ModeSwap.lift
        drop.toValue = 0
        drop.isAdditive = true
        drop.duration = 0.45
        drop.timingFunction = CAMediaTimingFunction(controlPoints: 0.15, 0.85, 0.25, 1)
        title.layer.add(drop, forKey: "reveal")
    }

    /// A new name, crossfaded (the row itself unchanged).
    func showTitle(_ text: String) {
        guard title.text != text else { return }
        UIView.transition(with: title, duration: Motion.fadeDuration,
                          options: [.transitionCrossDissolve, .allowUserInteraction],
                          animations: { self.setTitle(text) })
        setNeedsLayout()
    }

    /// The row's name; a Discover sentence on Home has the Discover
    /// compass before it, in the name's ink (no colour).
    private func setTitle(_ text: String?) {
        guard let text, row?.id.hasPrefix(DiscoverPins.rowPrefix) == true, let font = title.font else {
            title.text = text
            return
        }
        let symbol = UIImage(systemName: "safari.fill",
                             withConfiguration: UIImage.SymbolConfiguration(font: font.withSize(font.pointSize * 0.85)))?
            .withTintColor(title.textColor, renderingMode: .alwaysOriginal)
        let attachment = NSTextAttachment()
        attachment.image = symbol
        if let size = symbol?.size {
            attachment.bounds = CGRect(x: 0, y: (font.capHeight - size.height) / 2, width: size.width, height: size.height)
        }
        let line = NSMutableAttributedString(attachment: attachment)
        line.append(NSAttributedString(string: "  " + text))
        title.attributedText = line
    }

    func configure(rowIndex: Int, controller: FixedFocusRowsController) {
        self.rowIndex = rowIndex
        self.controller = controller
        // Reused after letting its pictures go: they and the box come back
        // (after this configure has set the row up).
        if !artHeld { DispatchQueue.main.async { [weak self] in self?.setArtHeld(true) } }
        setTitle(row?.title)
        title.isHidden = isFeatured
        titleBar.isHidden = row?.id.hasPrefix("placeholder-") != true
        setNeedsLayout()
        showAccessory()
        showHeader()
        showCustom()
        if isFeatured, let row, row.items.indices.contains(selectedIndex) {
            showStage(row.items[selectedIndex], direction: 1, animated: false)
        }
        strip.isHidden = isDestination
        if isDestination, destinationStrip == nil { makeDestinationStrip() }
        destinationStrip?.isHidden = !isDestination
        if let cv = destinationStrip {
            // A Top 10: all ten at once, two lines of five (no scrolling).
            let ranked = controller.isGrid(rowIndex)
            if ranked {
                let card = controller.destinationCard(rowIndex)
                gridLayout.cell = card
                gridLayout.columns = controller.gridColumns(rowIndex)
                gridLayout.lineHeight = controller.gridLine(rowIndex)
            }
            let feature = controller.isFeature(rowIndex)
            if feature { featureLayout.focused = selectedIndex }
            let layout: UICollectionViewLayout = ranked ? gridLayout : feature ? featureLayout : flowLayout
            if cv.collectionViewLayout !== layout {
                cv.setCollectionViewLayout(layout, animated: false)
                shownRow = nil
            }
        }
        // The same catalog coming back (it keeps its own cell): leave its
        // posters, scroll position and focus memory as they are — a reload
        // would erase exactly that. Only new content reloads.
        if let row, let shown = shownRow, shown.id == row.id, shown.content == row.contentKey {
            return
        }
        shownRow = row.map { ($0.id, $0.contentKey) }
        widen(left: 0, right: 0)
        dropBox()
        if isDestination {
            // Scrolled by their own rule (see `windowOffset`).
            destinationStrip?.isScrollEnabled = false
            windowStart = 0
            // The cards on screen let their pictures go first: a reload puts
            // them back in the pool without `didEndDisplaying`, and parked
            // there they kept them (226 MB once Home had sat open through
            // its rows' refreshes). The ones shown again fill from memory.
            releaseVisibleArt()
            destinationStrip?.reloadData()
            destinationStrip?.contentOffset = .zero
            // (Aimed before its cell was made: there at once — and again once
            // the strip has its size: a page built in one go (Details with
            // its data) made this cell before layout, the offset set then
            // was lost, and the row sat at its first card while the engine
            // took it to be at the aimed one — Down then found nothing.)
            if selectedIndex > 0 {
                destinationStrip?.layoutIfNeeded()
                aim(selectedIndex, animated: false)
                pendingAim = selectedIndex
                setNeedsLayout()
            }
            // A large row: its box again.
            if controller.isFeature(rowIndex) {
                destinationStrip?.layoutIfNeeded()
                UIView.performWithoutAnimation { syncBox(animated: false) }
            }
            return
        }
        strip.reloadData()
        strip.layoutIfNeeded()
        strip.contentOffset = CGPoint(x: offset(for: selectedIndex), y: 0)
    }

    /// Its cards' pictures held, or let go while the row is out of view:
    /// let go, the cards drop them and the box goes; held again, the cards
    /// are configured anew (from the image cache, which the preload keeps
    /// warm for the rows within reach) and the box comes back.
    private(set) var artHeld = true
    func setArtHeld(_ held: Bool) {
        guard held != artHeld else { return }
        artHeld = held
        if held {
            refreshArt()
            UIView.performWithoutAnimation { syncBox(animated: false) }
            return
        }
        dropBox()
        releaseVisibleArt()
    }

    private func releaseVisibleArt() {
        for cv in [strip, destinationStrip].compactMap({ $0 }) {
            for cell in cv.visibleCells {
                (cell as? FixedFocusShowcaseCell)?.releaseArt()
                (cell as? FixedFocusDestinationCell)?.releaseArt()
            }
        }
    }

    /// The same titles with new pictures: the cards on screen reconfigured
    /// in place (focus, scroll and cells kept), the rest as they come.
    func refreshArt() {
        guard let row, let controller else { return }
        let shown = [strip, destinationStrip].compactMap { $0 }.filter { !$0.isHidden }
        // The row got more or fewer titles since its cards were loaded (one
        // coming back takes its pictures a turn later, `configure`): loaded
        // anew. Reconfigured, UIKit found the counts apart and crashed.
        guard shown.allSatisfy({ $0.numberOfItems(inSection: 0) == row.items.count }) else {
            shownRow = nil
            configure(rowIndex: rowIndex, controller: controller)
            return
        }
        shownRow = (row.id, row.contentKey)
        for cv in shown { cv.reconfigureItems(at: cv.indexPathsForVisibleItems) }
    }

    /// The same row with titles taken out or put in (Saved for Later, a
    /// hold menu's pick): only those cards go or come, the rest keeping
    /// their pictures and sliding into place on the move's spring (Home
    /// reloaded every row for it: every card on screen flashed). False:
    /// not such a change here, the row reloads.
    func applyInsertsAndRemovals(from old: HomeRow) -> Bool {
        guard isDestination, let cv = destinationStrip, let controller, let row,
              old.id == row.id, shownRow?.id == row.id,
              !controller.isGrid(rowIndex), !controller.isFeature(rowIndex),
              cv.numberOfItems(inSection: 0) == old.items.count else { return false }
        let diff = row.items.map(\.id).difference(from: old.items.map(\.id))
        guard !diff.isEmpty else { return false }
        var removed: [IndexPath] = [], inserted: [IndexPath] = []
        for change in diff {
            switch change {
            case .remove(let at, _, _): removed.append(IndexPath(item: at, section: 0))
            case .insert(let at, _, _): inserted.append(IndexPath(item: at, section: 0))
            }
        }
        shownRow = (row.id, row.contentKey)
        widen(left: 0, right: 0)
        let index = min(selectedIndex, max(row.items.count - 1, 0))
        // The cards that stay but show something new (a picture, a
        // Continue Watching entry): redrawn in place after the slide.
        let was = Dictionary(zip(old.items.map(\.id), old.contentKey), uniquingKeysWith: { a, _ in a })
        let redraw = zip(row.items.indices, row.contentKey).compactMap { index, key -> IndexPath? in
            let id = row.items[index].id
            guard let before = was[id], before != key else { return nil }
            return IndexPath(item: index, section: 0)
        }
        FixedFocusMotion.run(duration: Motion.moveDuration, animations: { [weak self] in
            cv.performBatchUpdates {
                cv.deleteItems(at: removed)
                cv.insertItems(at: inserted)
            }
            self?.aim(index, animated: false)
            cv.layoutIfNeeded()
        }, completion: { _ in })
        let visible = Set(cv.indexPathsForVisibleItems)
        let shown = redraw.filter(visible.contains)
        if !shown.isEmpty { cv.reconfigureItems(at: shown) }
        return true
    }

    /// This row's first card on screen, at rest (see the controller).
    func restingCardOrigin() -> CGPoint? { controller?.restingCardOrigin(rowIndex) }
    /// SwiftUI for a card, with the app's stores.
    func hosted(_ view: some View) -> AnyView { controller?.environment(AnyView(view)) ?? AnyView(view) }

    func posterCell(at index: Int) -> UIView? {
        let shown = destinationStrip.flatMap { isDestination ? $0 : nil } ?? strip
        shown.layoutIfNeeded()
        let path = IndexPath(item: index, section: 0)
        if let cell = shown.cellForItem(at: path) { return cell }
        // Out of view (a title you acted on moved to the front): the row
        // brought to it, so focus can land there.
        guard index < shown.numberOfItems(inSection: 0) else { return nil }
        shown.scrollToItem(at: path, at: .left, animated: false)
        shown.layoutIfNeeded()
        return shown.cellForItem(at: path)
    }

    /// A destination row's strip: the system's horizontal scrolling — focus
    /// moves along, the row follows only near its edge.
    private let flowLayout = UICollectionViewFlowLayout()
    private let gridLayout = FixedFocusGridLayout()
    private let featureLayout = FixedFocusFeatureLayout()
    private func makeDestinationStrip() {
        let flow = flowLayout
        flow.scrollDirection = .horizontal
        flow.minimumLineSpacing = FixedFocusMetrics.gap
        // Wider than the screen by the strips' overscan (positions shifted
        // by it): cards scrolling out keep their cells and SLIDE away —
        // outside its bounds UIKit drops them at once.
        let over = FixedFocusStripLayout.overscan
        flow.sectionInset = UIEdgeInsets(top: 0, left: over + FixedFocusMetrics.inset, bottom: 0,
                                         right: over + FixedFocusMetrics.inset)
        gridLayout.left = over + FixedFocusMetrics.inset
        featureLayout.left = over + FixedFocusMetrics.inset
        let view = UICollectionView(frame: .zero, collectionViewLayout: flow)
        view.backgroundColor = .clear
        view.clipsToBounds = false
        view.hideScrollBars()
        view.contentInsetAdjustmentBehavior = .never
        // No memory: the way in is always the row's current card (see
        // `indexPathForPreferredFocusedView`). A remembered card that's no
        // longer current (aimed elsewhere — Details' seasons) can't take
        // focus, and the strip itself took it instead: a dead end.
        view.remembersLastFocusedIndexPath = false
        view.dataSource = self
        view.delegate = self
        view.register(FixedFocusDestinationCell.self, forCellWithReuseIdentifier: "destination")
        view.register(FixedFocusBannerCell.self, forCellWithReuseIdentifier: "banner")
        view.register(FixedFocusShowcaseCell.self, forCellWithReuseIdentifier: "showcase")
        stripHost.addSubview(view)
        destinationStrip = view
        concealMask.backgroundColor = .black
        applyConcealMask()
        setNeedsLayout()
    }

    /// Inside the controller's animation: the strip moves so the title
    /// sits at the spot.
    func focus(index: Int) {
        guard !isDestination else { return }
        relayout()
        strip.contentOffset = CGPoint(x: offset(for: index), y: 0)
    }

    /// Re-lay out the strip.
    func relayout() {
        guard !isDestination else { return }
        strip.collectionViewLayout.invalidateLayout()
        strip.layoutIfNeeded()
        if !isFocusRow { strip.contentOffset = CGPoint(x: offset(for: selectedIndex), y: 0) }
    }

    /// The row offset that puts title `index` at the spot.
    private func offset(for index: Int) -> CGFloat {
        CGFloat(index) * (cardWidth + FixedFocusMetrics.gap)
    }

    func collectionView(_ cv: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        row?.items.count ?? 0
    }

    func collectionView(_ cv: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        if cv === destinationStrip, controller?.isBanner(rowIndex) == true {
            let cell = cv.dequeueReusableCell(withReuseIdentifier: "banner", for: indexPath) as! FixedFocusBannerCell
            if let row, row.items.indices.contains(indexPath.item) {
                cell.configure(row.items[indexPath.item], index: indexPath.item, rowCell: self)
            }
            return cell
        }
        if cv === destinationStrip, let controller,
           controller.isShowcase(rowIndex) || controller.isRanked(rowIndex)
            || controller.isFeature(rowIndex) {
            let cell = cv.dequeueReusableCell(withReuseIdentifier: "showcase", for: indexPath) as! FixedFocusShowcaseCell
            fill(cell, at: indexPath)
            return cell
        }
        if cv === destinationStrip {
            let cell = cv.dequeueReusableCell(withReuseIdentifier: "destination", for: indexPath)
                as! FixedFocusDestinationCell
            fill(cell, at: indexPath)
            return cell
        }
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "poster", for: indexPath) as! FixedFocusPosterCell
        cell.configure(index: indexPath.item, rowCell: self)
        return cell
    }

    /// A card coming into view whose pictures were let go (`releaseArt`)
    /// while it stayed the row's: shown again without being dequeued (the
    /// collection view keeps cells just out of view), it's filled anew —
    /// else it came back empty.
    func collectionView(_ cv: UICollectionView, willDisplay cell: UICollectionViewCell,
                        forItemAt indexPath: IndexPath) {
        guard cv === destinationStrip else { return }
        if let showcase = cell as? FixedFocusShowcaseCell, showcase.isReleased {
            fill(showcase, at: indexPath)
        } else if let card = cell as? FixedFocusDestinationCell, card.isReleased {
            fill(card, at: indexPath)
        }
    }

    private func fill(_ cell: FixedFocusShowcaseCell, at indexPath: IndexPath) {
        guard let controller else { return }
        if let row, row.items.indices.contains(indexPath.item) {
            configureShowcase(cell, row.items[indexPath.item], index: indexPath.item)
            cell.setDetailsShown(isFocusRow, animated: false)
            if controller.isFeature(rowIndex) {
                showFeature(cell, animated: false)
                // The focused one under the box.
                let under = box != nil && indexPath.item == featureLayout.focused
                cell.mirror = under ? box : nil
                cell.hiddenUnderBox = under
            }
        }
    }

    private func fill(_ cell: FixedFocusDestinationCell, at indexPath: IndexPath) {
        if let row, let controller, row.items.indices.contains(indexPath.item) {
            let item = row.items[indexPath.item]
            cell.configure(item, subtitle: row.subtitles[item.id], index: indexPath.item, rowCell: self,
                           card: controller.destinationCard(rowIndex),
                           progress: controller.isContinue(rowIndex) ? row.progress[item.id] : nil,
                           // The episode rows' state by title: not Continue Watching's (its own progress).
                           cardState: controller.isLandscape(rowIndex) && !controller.isContinue(rowIndex)
                               ? row.states[item.id] : nil,
                           art: row.art[item.id],
                           isLogo: controller.isLogo(rowIndex),
                           captionOnCard: controller.captionsOnCards(rowIndex))
            cell.setCaptionShown(captionsShown)
            cell.setDetailsShown(isFocusRow, animated: false)
        }
    }

    private var billboardCardsOff: Bool { isFeatured && controller?.billboardFocusOutside == true }

    /// A card gone from the row's view (parked for reuse) lets its
    /// pictures go; shown again, it's configured anew.
    func collectionView(_ cv: UICollectionView, didEndDisplaying cell: UICollectionViewCell,
                        forItemAt indexPath: IndexPath) {
        (cell as? FixedFocusShowcaseCell)?.releaseArt()
        (cell as? FixedFocusDestinationCell)?.releaseArt()
    }

    func collectionView(_ cv: UICollectionView, canFocusItemAt indexPath: IndexPath) -> Bool {
        if cv === strip && billboardCardsOff { return false }
        // Into a moving-focus row from outside: only its current card. The
        // nearest by position is often the sliver of the one before (an
        // aimed row — Details' episodes), and redirecting from there fails
        // when focus comes from outside the rows (SwiftUI's Play, the
        // season name).
        // (SwiftUI's focused item isn't always a UIView: anything but a
        // view inside this row counts as outside.)
        if cv === destinationStrip,
           (UIFocusSystem.focusSystem(for: cv)?.focusedItem as? UIView)?.isDescendant(of: cv) != true {
            return indexPath.item == selectedIndex
        }
        // A fixed row, from outside the rows altogether (Details' Play down
        // into a row last left further along): its current card too, not
        // the sliver of the one before. (Between rows the box's own move
        // decides.)
        if cv === strip, !isFeatured, let rows = superview,
           (UIFocusSystem.focusSystem(for: cv)?.focusedItem as? UIView)?.isDescendant(of: rows) != true {
            return indexPath.item == selectedIndex
        }
        return true
    }

    func indexPathForPreferredFocusedView(in cv: UICollectionView) -> IndexPath? {
        guard cv === destinationStrip, let row, row.items.indices.contains(selectedIndex) else { return nil }
        return IndexPath(item: selectedIndex, section: 0)
    }

    func collectionView(_ cv: UICollectionView, layout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        if cv === destinationStrip, let controller {
            return CGSize(width: controller.destinationCard(rowIndex).width, height: cardHeight)
        }
        return CGSize(width: isFocusRow && !isLandscape && indexPath.item == selectedIndex
                        ? FixedFocusMetrics.boxWidth : cardWidth,
                      height: cardHeight)
    }

    func collectionView(_ cv: UICollectionView, layout: UICollectionViewLayout,
                        minimumLineSpacingForSectionAt section: Int) -> CGFloat {
        FixedFocusMetrics.gap
    }

    func collectionView(_ cv: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let row, row.items.indices.contains(indexPath.item) else { return }
        controller?.select(row.items[indexPath.item], rowIndex: rowIndex)
    }

    /// A destination row: moves to its window for the focused card, on
    /// Home's curve and timing.
    func collectionView(_ cv: UICollectionView, didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
                        with coordinator: UIFocusAnimationCoordinator) {
        guard cv === destinationStrip, let controller, let row else { return }
        guard let index = context.nextFocusedIndexPath?.item else { return }
        let feature = controller.isFeature(rowIndex)
        let card = controller.destinationCard(rowIndex)
        let offset = windowOffset(focusing: index, card: card.width, count: row.items.count)
        let relayout = feature && featureLayout.focused != index
        if feature { featureLayout.focused = index }
        rowMoves += 1
        let move = rowMoves
        // The billboard's slide is long enough to press in: a move, so a
        // press finishes it first.
        let slide = controller.isBillboard(rowIndex) && offset != cv.contentOffset.x + widened.left ? controller.beginSlide() : nil
        keepCards(slidingTo: offset, in: cv)
        let target = offset - widened.left
        FixedFocusMotion.run(duration: controller.isBillboard(rowIndex) ? FixedFocusMotion.billboardSlide
                                : Motion.moveDuration) {
            if relayout { self.applyFeature(in: cv) }
            if target != cv.contentOffset.x { cv.contentOffset = CGPoint(x: target, y: 0) }
            self.applyNameRoom(focusing: index)
        } completion: { [weak controller] _ in
            self.boxMoveEnded(move)
            self.letCardsGo(after: move)
            if let slide { controller?.endSlide(slide) }
        }
    }

    /// A destination strip's place: the screen plus the overscan on both
    /// sides, and what a slide needs past it (`widened`).
    private var stripFrame: CGRect {
        let over = FixedFocusStripLayout.overscan
        return CGRect(x: -over - widened.left, y: cardsTop,
                      width: 1920 + 2 * over + widened.left + widened.right, height: cardHeight)
    }
    /// How much wider the strip is than its overscan, for a slide's length:
    /// a card outside its bounds is dropped at once, and the billboard's step
    /// is wider than the overscan (on a second quick press the first card
    /// vanished in the middle of its way out). Always this wide, it would
    /// hold two more full pictures each side. Its scroll offset is the row's
    /// less the left part.
    private var widened: (left: CGFloat, right: CGFloat) = (0, 0)
    /// (Nothing seen moves: the running slide adds to where the strip is.)
    private func widen(left: CGFloat, right: CGFloat) {
        guard let cv = destinationStrip, widened != (left, right) else { return }
        let offset = cv.contentOffset.x + widened.left - left
        widened = (left, right)
        UIView.performWithoutAnimation {
            cv.frame = stripFrame
            cv.contentOffset = CGPoint(x: offset, y: 0)
        }
    }

    /// Wide enough for the cards between what's on screen now and where the
    /// row lands.
    private func keepCards(slidingTo offset: CGFloat, in cv: UICollectionView) {
        guard cv.collectionViewLayout === flowLayout else { return }
        let over = FixedFocusStripLayout.overscan
        let end = CGRect(x: offset, y: 0, width: 1920 + 2 * over, height: cardHeight)
        let now = (cv.layer.presentation() ?? cv.layer).bounds.minX + widened.left
        let way = CGRect(x: now + over, y: 0, width: 1920, height: cardHeight).union(end)
        let frames = cv.indexPathsForVisibleItems
            .compactMap { flowLayout.layoutAttributesForItem(at: $0)?.frame }
            .filter { $0.intersects(way) && !$0.intersects(end) }
        widen(left: frames.map { end.minX - $0.minX }.max().map { max(0, $0) } ?? 0,
              right: frames.map { $0.maxX - end.maxX }.max().map { max(0, $0) } ?? 0)
    }

    /// The slide over, the strip its own width again. (A hurried move's
    /// completion comes at its start: once that has ended too.)
    private func letCardsGo(after move: Int) {
        guard widened != (0, 0) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2 * FixedFocusRowsController.hurryDuration) { [weak self] in
            guard let self, move == self.rowMoves else { return }
            self.widen(left: 0, right: 0)
        }
    }

    /// A showcase card (a row's cell, or a large row's box): the title, its
    /// badges — New & Notable and Coming Soon for You their own one alone,
    /// the others the row's (`HomeRow.badges(for:)`) — and its look.
    private func configureShowcase(_ cell: FixedFocusShowcaseCell, _ item: MetaItem, index: Int) {
        guard let row, let controller else { return }
        let ranked = controller.isRanked(rowIndex)
        let badges = ranked ? [] : row.id.hasSuffix(".newnotable") || row.id.hasSuffix(".comingsoon")
            ? row.badges[item.id].map { [$0] } ?? [] : row.badges(for: item)
        cell.configure(item, index: index, rowCell: self, art: row.art[item.id],
                       badges: badges, rank: ranked ? index + 1 : nil,
                       feature: controller.isFeature(rowIndex),
                       spotlight: controller.isSpotlight(rowIndex) || controller.isBillboard(rowIndex),
                       billboard: controller.isBillboard(rowIndex) ? { [weak controller] item in
                           guard let controller, let logo = controller.billboardPageText,
                                 let details = controller.billboardPageDetails else { return nil }
                           return (controller.environment(logo(item)), controller.environment(details(item)))
                       } : nil)
    }

    /// The billboard as a row: its details, in the caller's animation.
    func setBillboardDetails(_ shown: Bool) {
        for case let card as FixedFocusShowcaseCell in destinationStrip?.visibleCells ?? [] {
            card.setDetailsShown(shown, animated: true)
        }
    }

    /// A large row: the cards to their new frames and the box to its title
    /// (in the caller's animation).
    private func applyFeature(in cv: UICollectionView, animated: Bool = true) {
        featureLayout.invalidateLayout()
        cv.layoutIfNeeded()
        for case let card as FixedFocusShowcaseCell in cv.visibleCells { showFeature(card, animated: animated) }
        syncBox(animated: animated)
    }

    /// A large row's card: a poster; the backdrops near the spot loaded
    /// ahead (the focused card and the next two: the box finds them cached).
    private func showFeature(_ card: FixedFocusShowcaseCell, animated: Bool) {
        let focused = featureLayout.focused
        if (focused...focused + 2).contains(card.itemIndex) { card.wantBackdrop() }
        card.setOpen(false)
    }

    // MARK: The large rows' box

    /// The open card at the spot, Netflix's way: one card above the posters
    /// that stands still, in focus or not (Up/Down only grows it by focus).
    /// Left/Right: the next title dissolves in over it, the posters sliding
    /// one step under it. The poster under it keeps focus, press and hold;
    /// the box shows them and plays its trailer
    /// (`FixedFocusShowcaseCell.mirror`).
    private var box: FixedFocusShowcaseCell?
    private var boxItem: String?

    private var boxFrame: CGRect {
        guard let cv = destinationStrip else { return .zero }
        return CGRect(origin: CGPoint(x: cv.frame.minX + featureLayout.left, y: cv.frame.minY),
                      size: FixedFocusFeatureLayout.large)
    }

    private func underBox(_ index: Int) -> FixedFocusShowcaseCell? {
        destinationStrip?.cellForItem(at: IndexPath(item: index, section: 0)) as? FixedFocusShowcaseCell
    }

    /// The box to the row's state, in the caller's animation (`animated`).
    private func syncBox(animated: Bool) {
        guard let controller, controller.isFeature(rowIndex), let row,
              row.items.indices.contains(featureLayout.focused) else { return dropBox() }
        let index = featureLayout.focused, item = row.items[index]
        let frame = boxFrame
        let under = underBox(index)
        if let box, boxItem == item.id {
            under?.mirror = box
            under?.hiddenUnderBox = true
            return
        }
        // The row's box, at once (the row shown, or its titles changed).
        guard let old = box else {
            let new = makeBox(item, index: index)
            // (Without animation: a reused box's logo, let go to nothing at its
            // corner, grew from there in the press's move.)
            if let under { UIView.performWithoutAnimation { new.adoptPictures(from: under) } }
            UIView.performWithoutAnimation {
                new.frame = frame
                new.setOpen(true)
                new.reflect(focused: under?.isFocused ?? false, pressed: false, held: false)
                under?.mirror = new
                new.layoutIfNeeded()
            }
            under?.hiddenUnderBox = true
            box = new
            boxItem = item.id
            return
        }
        let new = makeBox(item, index: index)
        // Before it opens (it chooses the poster or the backdrop by what it has).
        if let under { UIView.performWithoutAnimation { new.adoptPictures(from: under) } }
        // Along the row: the new title over the old, fading in (the old
        // stays whole under it: no dip), the posters sliding under.
        // Only the picture and words fade in: the outline and its shadow
        // are there at once, the old one's gone in the same frame (both
        // drawn, the shadow doubled dark under the card, then dropped).
        // The old one goes when the new one has covered it.
        if animated {
            new.dissolveIn { [weak self] in
                guard let self else { return old.removeFromSuperview() }
                // (Taken again for a newer box meanwhile: it stays.)
                if old !== self.box { self.retire(old) }
            }
        } else {
            retire(old)
        }
        if let cv = destinationStrip {
            for case let cell as FixedFocusShowcaseCell in cv.visibleCells where cell.mirror === old {
                cell.mirror = nil
                cell.hiddenUnderBox = false
            }
        }
        // (The old one stays as it is, grown, until the new one covers it:
        // easing it back drew its outline shrinking under. The card that
        // was under it leaves it as it is: `passesFocusAlong`.)
        old.dropOutline()
        // The box itself back to its resting size and up again (a press
        // on a focused card's way), the old and the new as one: outline
        // and shadow with it.
        // Held, the presses come faster than the dip: it goes on from
        // where the box is (restarted from full size it jumped), and every
        // box still fading out takes the same one (one left on its own dip
        // showed its edges past the others, flickering).
        if animated, old.isFocusedLook {
            let rest = 1 / (1 + FixedFocusMetrics.focusLift(FixedFocusMetrics.featureCard))
            let now = (old.layer.presentation()?.value(forKeyPath: "transform.scale") as? CGFloat) ?? 1
            let down = 0.4 * max(0, min(1, (now - rest) / (1 - rest)))
            let dip = CAKeyframeAnimation(keyPath: "transform.scale")
            dip.values = [now, rest, 1]
            dip.keyTimes = [0, NSNumber(value: Double(down)), 1]
            dip.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut)]
            dip.duration = Motion.moveDuration
            let start = CACurrentMediaTime()
            for case let view as FixedFocusShowcaseCell in stripHost.subviews where !view.isHidden {
                dip.beginTime = view.layer.convertTime(start, from: nil)
                view.layer.add(dip, forKey: "dip")
            }
        }
        // Already grown and outlined, as the old one: only the picture
        // changes. Laid out whole here, the outline's shadow too: laid
        // out late, in the move's spring, it grew in from a stale size
        // (a pale box larger than the card, shrinking).
        UIView.performWithoutAnimation {
            new.frame = frame
            new.setOpen(true)
            // Focused already (the card under it may hear of its focus
            // only after this).
            new.reflect(focused: under?.isFocused ?? false, pressed: false, held: false)
            under?.mirror = new
            new.layoutIfNeeded()
        }
        // Hidden once it has slid in under the box (until then, it
        // shows): at the end of the row's move (`boxMoveEnded`).
        if animated {
            slidingUnder = (under, new)
        } else {
            under?.hiddenUnderBox = true
        }
        box = new
        boxItem = item.id
    }

    /// A box for `item` above the row's posters. Made outside the
    /// move's spring: made in it, its setup was animated too (the shadow
    /// growing in from nothing over the card).
    private func makeBox(_ item: MetaItem, index: Int) -> FixedFocusShowcaseCell {
        var made: FixedFocusShowcaseCell!
        UIView.performWithoutAnimation {
            let new: FixedFocusShowcaseCell
            if let spare = spareBox {
                spareBox = nil
                spare.isHidden = false
                stripHost.bringSubviewToFront(spare)
                new = spare
            } else {
                new = FixedFocusShowcaseCell()
                new.isUserInteractionEnabled = false
                stripHost.addSubview(new)
            }
            configureShowcase(new, item, index: index)
            new.setDetailsShown(isFocusRow, animated: false)
            made = new
        }
        return made
    }

    /// A box gone, kept hidden for the next one: taken out of the window,
    /// a box cost UIKit ~20 ms each time (its autofill check walks the
    /// loaded libraries), and a row leaving the list drops its box in a
    /// press. One kept per row; any more go.
    private var spareBox: FixedFocusShowcaseCell?

    private func retire(_ old: FixedFocusShowcaseCell) {
        guard spareBox == nil, old.superview === stripHost else { return old.removeFromSuperview() }
        UIView.performWithoutAnimation {
            old.isHidden = true
            old.layer.removeAllAnimations()
            old.resetForSpare()
        }
        spareBox = old
    }

    /// The card sliding in under the box along the row, hidden once there.
    private var slidingUnder: (cell: FixedFocusShowcaseCell?, box: FixedFocusShowcaseCell)?
    /// Counts the row's moves: only the last one's end hides it (held, an
    /// earlier move's end came while the next card was still sliding in).
    private var rowMoves = 0

    /// The row's move has ended (the last one, `move` its count).
    private func boxMoveEnded(_ move: Int) {
        guard move == rowMoves, let sliding = slidingUnder else { return }
        slidingUnder = nil
        if box === sliding.box, sliding.cell?.mirror === sliding.box { sliding.cell?.hiddenUnderBox = true }
    }

    private func dropBox() {
        slidingUnder = nil
        if let box { retire(box) }
        box = nil
        boxItem = nil
        guard let cv = destinationStrip else { return }
        for case let cell as FixedFocusShowcaseCell in cv.visibleCells where cell.mirror != nil || cell.hiddenUnderBox {
            cell.mirror = nil
            cell.hiddenUnderBox = false
        }
    }

    /// The first card a destination row shows in full.
    private var windowStart = 0
    /// An aim's scroll: very fast, and at most this far (a longer way starts
    /// this far short of it).
    static let aimDuration: Double = 0.3
    static let aimLead: CGFloat = 1100
    /// An aim made before the strip had its size (see `configure`).
    private var pendingAim: Int?

    private func applyPendingAim() {
        guard let index = pendingAim, let cv = destinationStrip, cv.bounds.width > 0 else { return }
        pendingAim = nil
        guard index == selectedIndex else { return }
        cv.layoutIfNeeded()
        aim(index, animated: false)
    }

    /// Shows `index` first in view (aimed from outside — see
    /// `FixedFocusRowsCommand.aim`): a very fast scroll (Details' season
    /// buttons). A long way: from just short of it — the cards between
    /// were never drawn.
    /// A fixed-focus row (the billboard's) straight at `index` — its card
    /// there, for focus to land on (the billboard paging by itself, the
    /// last title to the first). Destination rows: `aim`.
    func jump(to index: Int) {
        guard !isDestination, let row, row.items.indices.contains(index) else { return }
        strip.contentOffset = CGPoint(x: offset(for: index), y: 0)
        strip.layoutIfNeeded()
    }

    func aim(_ index: Int, animated: Bool = true) {
        guard isDestination, let cv = destinationStrip, let controller, let row,
              row.items.indices.contains(index) else { return }
        widen(left: 0, right: 0)
        let card = controller.destinationCard(rowIndex)
        windowStart = index
        if controller.isFeature(rowIndex), featureLayout.focused != index {
            featureLayout.focused = index
            UIView.performWithoutAnimation { applyFeature(in: cv, animated: false) }
        }
        let offset = windowOffset(focusing: index, card: card.width, count: row.items.count)
        let distance = abs(offset - cv.contentOffset.x)
        guard distance > 0.5 else { return }
        guard animated else {
            cv.contentOffset = CGPoint(x: offset, y: 0)
            return
        }
        if distance > Self.aimLead {
            let lead = offset > cv.contentOffset.x ? Self.aimLead : -Self.aimLead
            UIView.performWithoutAnimation {
                cv.contentOffset = CGPoint(x: offset - lead, y: 0)
                cv.layoutIfNeeded()
            }
        }
        UIView.animate(withDuration: Self.aimDuration, delay: 0,
                       options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
            cv.contentOffset = CGPoint(x: offset, y: 0)
        }
    }

    /// Destination rows scroll by a rule, not the system's: as many cards in
    /// full as the screen holds, with, once
    /// the row has moved, a sliver of the one before and the one after split
    /// evenly — always a hint when there's more. At the start: the cards from
    /// the usual inset, the next one's sliver at the right.
    private func windowOffset(focusing index: Int, card: CGFloat, count: Int) -> CGFloat {
        let gap = FixedFocusMetrics.gap
        let pitch = card + gap
        // A Top 10's grid shows all its cards: never moves.
        if controller?.isGrid(rowIndex) == true { return 0 }
        // A large landscape row: the focused card large at the spot.
        if controller?.isFeature(rowIndex) == true { return featureLayout.offset(for: index) }
        // Focus stays in place (`FixedFocusRows.anchoredRowIDs`): the
        // focused card always at the first card's spot — to the last one,
        // the row's end left open.
        if let row, controller?.anchoredRowIDs.contains(row.id) == true {
            windowStart = index
            return CGFloat(index) * pitch
        }
        // Room for the slivers (and their gaps) on both sides.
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
}
