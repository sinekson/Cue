import SwiftUI
import Combine

/// Settings categories, each a pushed pane on the Settings screen.
enum SettingsCategory: String, CaseIterable, Identifiable {
    case account, tmdb, mdblist, appearance, homeContent, playback, storage, about, developer

    var id: String { rawValue }

    var title: String {
        switch self {
        case .account: return "Nuvio"
        case .tmdb: return "TMDB"
        case .mdblist: return "MDBList"
        case .appearance: return "Appearance"
        case .homeContent: return "Home & Details"
        case .playback: return "Playback"
        case .storage: return "Storage"
        case .about: return "About"
        case .developer: return "Developer"
        }
    }

    /// The accounts and keys, in their own section up top.
    static let accounts: [SettingsCategory] = [.account, .tmdb, .mdblist]
}

/// What Settings 2's pages read and change, and what the SwiftUI pages it
/// still opens (`SettingsNav`) need around them.
@MainActor
struct SettingsEnv {
    let account: NuvioAccountManager
    let watched: WatchedStore
    let progress: ProgressStore
    let library: LibraryStore
    let addons: AddonManager
    let profiles: ProfileStore
    let collections: CollectionsStore
    let home: HomeCatalogSettingsStore
    let tmdb: TMDBSettingsStore
    let mdblist: MDBListSettingsStore
    let player: PlayerSettingsStore
    let search: SearchViewModel
    var openTitle: ((MetaItem) -> Void)?

    func wrap(_ view: some View) -> AnyView {
        AnyView(view
            .environmentObject(account).environmentObject(watched).environmentObject(progress)
            .environmentObject(library).environmentObject(addons).environmentObject(profiles)
            .environmentObject(collections).environmentObject(home).environmentObject(tmdb)
            .environmentObject(mdblist).environmentObject(player).environmentObject(search)
            .environment(\.settingsOpenTitle, openTitle))
    }
}

/// SETTINGS 2: two columns of flat cards under the breadcrumbs — the
/// categories on the left (three groups), the focused one's settings on
/// the right; Right goes in, Left and Back come out. UIKit (2026-11-23:
/// the SwiftUI one dropped frames opening categories and needed its own
/// scroll), the pages its rows open too: over the category's, in the
/// column (Back takes them off).
struct CardSettingsRoot: UIViewControllerRepresentable {
    let onBack: () -> Void
    @EnvironmentObject private var account: NuvioAccountManager
    @EnvironmentObject private var watched: WatchedStore
    @EnvironmentObject private var progress: ProgressStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var addons: AddonManager
    @EnvironmentObject private var profiles: ProfileStore
    @EnvironmentObject private var collections: CollectionsStore
    @EnvironmentObject private var home: HomeCatalogSettingsStore
    @EnvironmentObject private var tmdb: TMDBSettingsStore
    @EnvironmentObject private var mdblist: MDBListSettingsStore
    @EnvironmentObject private var player: PlayerSettingsStore
    @EnvironmentObject private var search: SearchViewModel
    @Environment(\.settingsOpenTitle) private var openTitle

    private var env: SettingsEnv {
        SettingsEnv(account: account, watched: watched, progress: progress, library: library, addons: addons,
                    profiles: profiles, collections: collections, home: home, tmdb: tmdb, mdblist: mdblist,
                    player: player, search: search, openTitle: openTitle)
    }

    func makeUIViewController(context: Context) -> CardSettingsController {
        let controller = CardSettingsController(env: env, onBack: onBack)
        TopBar.shared.entries[AppTab.settings.rawValue] = { [weak controller] in controller?.barEntry }
        return controller
    }

    func updateUIViewController(_ controller: CardSettingsController, context: Context) {
        controller.env = env
        controller.onBack = onBack
    }
}

/// What the gate shows in the settings' controller: a held profile's page,
/// or a new profile's.
enum GateMode {
    case edit(Int)
    case create(done: (UserProfile) -> Void)
}

/// A page over the "Who's watching?" gate: the settings' controller with
/// only a profile's page, centred (no categories, no Switch row: picking
/// switches); Back, or the profile deleted: out.
struct ProfileGateEditor: UIViewControllerRepresentable {
    let mode: GateMode
    let onBack: () -> Void
    @EnvironmentObject private var account: NuvioAccountManager
    @EnvironmentObject private var watched: WatchedStore
    @EnvironmentObject private var progress: ProgressStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var addons: AddonManager
    @EnvironmentObject private var profiles: ProfileStore
    @EnvironmentObject private var collections: CollectionsStore
    @EnvironmentObject private var home: HomeCatalogSettingsStore
    @EnvironmentObject private var tmdb: TMDBSettingsStore
    @EnvironmentObject private var mdblist: MDBListSettingsStore
    @EnvironmentObject private var player: PlayerSettingsStore
    /// Not in the gate's environment, and the profile page never reads it.
    @StateObject private var search = SearchViewModel()

    private var env: SettingsEnv {
        SettingsEnv(account: account, watched: watched, progress: progress, library: library, addons: addons,
                    profiles: profiles, collections: collections, home: home, tmdb: tmdb, mdblist: mdblist,
                    player: player, search: search, openTitle: nil)
    }

    func makeUIViewController(context: Context) -> CardSettingsController {
        CardSettingsController(env: env, onBack: onBack, gateMode: mode)
    }

    func updateUIViewController(_ controller: CardSettingsController, context: Context) {
        controller.env = env
        controller.onBack = onBack
    }
}

final class CardSettingsController: UIViewController {
    var env: SettingsEnv
    var onBack: () -> Void
    /// The gate's page (a profile's, or a new one's) alone, centred.
    let gateMode: GateMode?
    private var editPage: UISettingsPage?
    nonisolated(unsafe) private var gateBackToken: NSObjectProtocol?
    let keyboard = UISettingsKeyboard()

    static let leftWidth: CGFloat = 480
    static let columnGap: CGFloat = 40
    static var rightWidth: CGFloat { 1920 - 2 * FixedFocusMetrics.inset - leftWidth - columnGap }
    static let crumbsSize: CGFloat = 29
    static let crumbsGap: CGFloat = 40
    private static let groups: [(String, [SettingsCategory])] = [
        ("Accounts", SettingsCategory.accounts),
        ("Watching", [.homeContent, .playback, .appearance]),
        ("This Apple TV", [.storage, .developer, .about]),
    ]

    private let crumbs = UILabel()
    private let menu = UIStackView()
    private var menuRows: [SettingsCategory: UISettingsLinkRow] = [:]
    private var pages: [SettingsCategory: UISettingsPage] = [:]
    /// The pages opened over the category's, the last on top.
    private var stack: [UISettingsPage] = []
    private let leftGuide = UIFocusGuide()
    private let rightGuide = UIFocusGuide()

    private(set) var shown = SettingsCategory.account
    /// Focus is in the settings (not on a category).
    private var inSettings = false
    /// Where a focus update asked for should land.
    private weak var wanted: UIView?
    /// The rows that opened each page in the column (Back lands on them).
    private var cameFrom: [UIView?] = []

    init(env: SettingsEnv, onBack: @escaping () -> Void, gateMode: GateMode? = nil) {
        self.env = env
        self.onBack = onBack
        self.gateMode = gateMode
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let gateBackToken { NotificationCenter.default.removeObserver(gateBackToken) }
    }

    private var columnsTop: CGFloat {
        StagePictureView.homeCard.minY + ceil(UIFont.systemFont(ofSize: Self.crumbsSize, weight: .semibold).lineHeight)
            + Self.crumbsGap
    }

    private var creating: Bool { if case .create = gateMode { return true } else { return false } }

    private var rightColumn: CGRect {
        if creating {
            // Under the wizard's heading, above its buttons, from the rows'
            // edge (a summary's card: Settings' column width).
            let top = Self.wizardTop
            let width = wizardLayout == .summary ? Self.summaryWidth : 1920 - 2 * FixedFocusMetrics.inset
            return CGRect(x: (1920 - width) / 2, y: top, width: width,
                          height: Self.wizardButtonsTop - 24 - top)
        }
        return CGRect(x: gateMode == nil ? FixedFocusMetrics.inset + Self.leftWidth + Self.columnGap : (1920 - Self.rightWidth) / 2,
               y: columnsTop,
               width: Self.rightWidth, height: 1080 - columnsTop)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        keyboard.attach(to: view)

        // As Upcoming's month (Home's row names): their font, line and drop;
        // at Settings' own text edge, over the categories' labels.
        crumbs.font = FixedFocusRowCell.titleFont
        crumbs.frame = CGRect(x: FixedFocusMetrics.inset + UISettings.textInset,
                              y: StagePictureView.homeCard.minY + FixedFocusMetrics.titleDrop,
                              width: 1920 - 2 * FixedFocusMetrics.inset, height: FixedFocusMetrics.titleLine)
        view.addSubview(crumbs)

        if let gateMode {
            let page: UISettingsPage = switch gateMode {
            case .edit(let id): UIProfileEditPage(host: self, profileID: id, fromGate: true)
            case .create(let done): UINewProfilePage(host: self, fromGate: true, onCreated: done)
            }
            page.fadesAtFoot = creating
            page.place(column: rightColumn)
            view.insertSubview(page, belowSubview: crumbs)
            page.visible = true
            editPage = page
            if creating { buildChrome() }
            page.appeared()
            gateBackToken = NotificationCenter.default.addObserver(forName: .gateEditorBack, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.back() }
            }
            crumbs.frame.origin.x = rightColumn.minX + UISettings.textInset
            if !creating { updateCrumbs() }
            return
        }

        // The categories: three groups, each its card under its label, 24
        // apart, the rows compact: all of it in view.
        menu.axis = .vertical
        menu.spacing = 24
        for (label, categories) in Self.groups {
            let section = UISettingsSectionView(compact: true)
            section.set(UISettingsSection(label: label, rows: categories.map { category in
                .link(.init(id: category.rawValue, title: category.title, chevron: false) {})
            }))
            for (category, row) in zip(categories, section.card.rows) {
                guard let row = row as? UISettingsLinkRow else { continue }
                row.reachable = { [weak self] in
                    guard let self else { return true }
                    return !self.inSettings || self.shown == category
                }
                menuRows[category] = row
            }
            menu.addArrangedSubview(section)
        }
        menu.frame = CGRect(x: FixedFocusMetrics.inset, y: columnsTop, width: Self.leftWidth, height: 0)
        let menuSize = menu.systemLayoutSizeFitting(CGSize(width: Self.leftWidth, height: 0),
                                                     withHorizontalFittingPriority: .required,
                                                     verticalFittingPriority: .fittingSizeLevel)
        menu.frame.size.height = menuSize.height
        view.addSubview(menu)

        // Left from the settings: the category shown; Right from the
        // categories: into its settings.
        for guide in [leftGuide, rightGuide] { view.addLayoutGuide(guide) }
        NSLayoutConstraint.activate([
            leftGuide.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: FixedFocusMetrics.inset),
            leftGuide.widthAnchor.constraint(equalToConstant: Self.leftWidth),
            leftGuide.topAnchor.constraint(equalTo: view.topAnchor, constant: columnsTop),
            leftGuide.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            rightGuide.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: rightColumn.minX),
            rightGuide.widthAnchor.constraint(equalToConstant: Self.rightWidth),
            rightGuide.topAnchor.constraint(equalTo: view.topAnchor, constant: columnsTop),
            rightGuide.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        show(.account)
        refreshFocusState(focused: nil)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        for page in stack.reversed() { page.leave() }
        base?.leave()
        TopBarLock.shared.locked = false
    }

    /// Down from the top bar: the category shown.
    /// Down from the top bar: back where Up left from (a row in the right
    /// column), while it's still there; else the shown category.
    var barEntry: UIView? {
        if let leftFrom, leftFrom.window != nil, leftFrom.canBecomeFocused,
           !sequence(first: leftFrom, next: { $0.superview }).contains(where: \.isHidden) { return leftFrom }
        return menuRows[shown]
    }
    private weak var leftFrom: UIView?

    /// The page under the opened ones: the category's, or the gate's profile.
    private var base: UISettingsPage? { editPage ?? pages[shown] }

    // MARK: Pages

    private func page(_ category: SettingsCategory) -> UISettingsPage {
        if let page = pages[category] { return page }
        let page: UISettingsPage = switch category {
        case .account: NuvioSettingsPage(host: self)
        case .tmdb: TMDBSettingsPage(host: self)
        case .mdblist: MDBListSettingsPage(host: self)
        case .appearance: AppearanceSettingsPage(host: self)
        case .homeContent: HomeSettingsPage(host: self)
        case .playback: PlaybackSettingsPage(host: self)
        case .storage: StorageSettingsPage(host: self)
        case .about: AboutSettingsPage(host: self)
        case .developer: DeveloperSettingsPage(host: self)
        }
        page.place(column: rightColumn)
        page.isHidden = true
        view.insertSubview(page, belowSubview: crumbs)
        pages[category] = page
        return page
    }

    /// A category's settings in the column: at its top, as it opens; the
    /// pages opened from the last one gone.
    private func show(_ category: SettingsCategory) {
        if category != shown || pages[category] == nil {
            if let old = pages[shown], category != shown {
                old.leave()
                old.isHidden = true
                old.visible = false
            }
            shown = category
        }
        for page in stack.reversed() {
            page.leave()
            page.removeFromSuperview()
        }
        stack = []
        cameFrom = []
        let page = page(category)
        page.reset()
        page.isHidden = false
        page.visible = true
        page.appeared()
        updateCrumbs()
    }

    /// A page a row opened, over the one it's on (hidden while covered; held
    /// changes on the parent stay pending until back/category switch/leaving
    /// Settings), fading in; focus on its first row.
    func open(_ page: UISettingsPage) {
        let below = stack.last ?? base
        cameFrom.append(UISettings.focusedView(in: view))
        below?.isHidden = true
        below?.visible = false
        page.place(column: rightColumn)
        page.alpha = 0
        view.insertSubview(page, belowSubview: crumbs)
        stack.append(page)
        page.visible = true
        page.appeared()
        UIView.animate(withDuration: Motion.fadeDuration) { page.alpha = 1 }
        focus(page)
        updateCrumbs()
    }

    /// Back a page: the one under it again, focus on the row that opened it.
    func close() {
        guard let page = stack.popLast() else { return }
        page.leave()
        page.visible = false
        page.removeFromSuperview()
        let below = stack.last ?? base
        below?.isHidden = false
        below?.visible = true
        below?.appeared()
        let back = cameFrom.popLast() ?? nil
        focus(back ?? below)
        updateCrumbs()
    }

    // MARK: The wizard's heading, preview and buttons

    /// A new profile's screens, centred (one question a screen; left-aligned
    /// was tried 2026-11-24: the right half sat empty, the preview lost in
    /// its corner): the step over the question, the profile so far small
    /// beside the step (large under the question looked bad), its line under
    /// it; the buttons bottom centre, the same spot on every step.
    enum WizardLayout { case plain, summary }
    static let headingSize: CGFloat = 57
    static var stepLineY: CGFloat { StagePictureView.homeCard.minY }
    static let stepLineHeight: CGFloat = 44
    static var wizardHeadingY: CGFloat { stepLineY + stepLineHeight + 12 }
    static var wizardTop: CGFloat { wizardHeadingY + 70 + 8 + 34 + 36 }
    static let summaryWidth: CGFloat = 1000
    static let wizardButtonsFoot: CGFloat = 1080 - 120
    static let wizardButtonHeight: CGFloat = 52
    static var wizardButtonsTop: CGFloat { wizardButtonsFoot - wizardButtonHeight }

    private let heading = UILabel()
    private let subheading = UILabel()
    private var wizardLayout = WizardLayout.plain
    private var stepLine: UISettingsHosted?
    private var stepKey = ""
    private var stepText = ""
    private var shownProfile: UserProfile?
    private let buttonStack = UIStackView()
    private var buttonViews: [String: UISettingsRoundButton] = [:]
    /// A strip the screen's width above the buttons: Down from the page to
    /// the buttons, Up from them back to the page.
    private let toButtons = UIFocusGuide()

    private func buildChrome() {
        heading.font = .systemFont(ofSize: Self.headingSize, weight: .semibold)
        heading.textColor = CueInk.ui(TextLevel.primary)
        heading.textAlignment = .center
        heading.frame = CGRect(x: 0, y: Self.wizardHeadingY, width: 1920, height: 70)
        subheading.font = .systemFont(ofSize: 24, weight: .regular)
        subheading.textColor = CueInk.ui(TextLevel.body)
        subheading.textAlignment = .center
        subheading.frame = CGRect(x: 0, y: heading.frame.maxY + 8, width: 1920, height: 34)
        for view in [heading, subheading] as [UIView] { self.view.addSubview(view) }
        crumbs.isHidden = true

        buttonStack.axis = .horizontal
        buttonStack.spacing = 24
        buttonStack.alignment = .center
        view.addSubview(buttonStack)
        view.addLayoutGuide(toButtons)
        NSLayoutConstraint.activate([
            toButtons.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            toButtons.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            toButtons.bottomAnchor.constraint(equalTo: view.topAnchor, constant: Self.wizardButtonsTop - 10),
            toButtons.heightAnchor.constraint(equalToConstant: 8),
        ])
    }

    func setChrome(_ title: String, _ subtitle: String?, step: Int, count: Int) {
        guard creating else { return }
        if heading.text != title || subheading.text != subtitle {
            UIView.transition(with: view, duration: Motion.fadeDuration, options: .transitionCrossDissolve) {
                self.heading.text = title
                self.subheading.text = subtitle
            }
        }
        stepText = "Step \(step + 1) of \(count)"
        drawStepLine()
    }

    /// The step, with the profile so far beside it once it has an avatar
    /// (not on the avatar's own step: it's large there).
    private func drawStepLine() {
        let small = shownProfile
        let key = stepText + "|" + (small.map { "\($0.avatarColorHex)|\($0.avatarID ?? "")|\($0.name)" } ?? "")
        guard key != stepKey else { return }
        stepKey = key
        let text = stepText
        let line = env.wrap(HStack(spacing: 14) {
            if let small {
                ProfileAvatarView(profile: small, size: Self.stepLineHeight)
                    .overlay { Circle().strokeBorder(Color.white.opacity(0.30), lineWidth: 1.5) }
                Text(small.name)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(CueInk.color(TextLevel.primary))
                    .lineLimit(1)
                Text("·").font(.system(size: 24, weight: .medium)).foregroundStyle(CueInk.color(TextLevel.tertiary))
            }
            Text(text)
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(CueInk.color(TextLevel.secondary))
        }.frame(width: 1920, height: Self.stepLineHeight))
        if let stepLine { stepLine.set(line) } else {
            let made = UISettingsHosted(line)
            made.frame = CGRect(x: 0, y: Self.stepLineY, width: 1920, height: Self.stepLineHeight)
            view.addSubview(made)
            stepLine = made
        }
    }

    /// The profile so far (nil: none yet, the name's step), small beside
    /// the step; on the avatar's step it follows focus.
    func setPreview(_ profile: UserProfile?) {
        guard creating else { return }
        shownProfile = profile
        drawStepLine()
    }

    /// The name's step while the keyboard is up: nothing of it shows under
    /// the keyboard coming in (it flashed before).
    func setChromeHidden(_ hidden: Bool) {
        guard creating else { return }
        let alpha: CGFloat = hidden ? 0 : 1
        let views = [heading, subheading, stepLine, buttonStack].compactMap { $0 as UIView? }
        guard views.contains(where: { $0.alpha != alpha }) else { return }
        if hidden {
            views.forEach { $0.alpha = 0 }
        } else {
            UIView.animate(withDuration: Motion.fadeDuration) { views.forEach { $0.alpha = 1 } }
        }
    }

    /// The step's buttons, bottom centre (none: Select on the page goes on).
    func setButtons(_ actions: [SettingsAction]) {
        guard creating else { return }
        var kept: [UISettingsRoundButton] = []
        for action in actions {
            let button = buttonViews[action.id] ?? UISettingsRoundButton()
            buttonViews[action.id] = button
            button.set(icon: action.icon, danger: action.danger, nudge: 0)
            button.set(words: action.title)
            button.accessibilityLabel = action.title
            button.onSelect = { action.action() }
            kept.append(button)
        }
        for (key, button) in buttonViews where !kept.contains(where: { $0 === button }) {
            button.removeFromSuperview()
            buttonViews[key] = nil
        }
        for (index, button) in kept.enumerated() where buttonStack.arrangedSubviews.firstIndex(of: button) != index {
            buttonStack.insertArrangedSubview(button, at: index)
        }
        let size = buttonStack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        buttonStack.frame = CGRect(x: (1920 - size.width) / 2, y: Self.wizardButtonsTop,
                                   width: size.width, height: Self.wizardButtonHeight)
        aimButtonsGuide(focused: UISettings.focusedView(in: view))
    }

    /// From the page the strip leads to the buttons; from them, back.
    private func aimButtonsGuide(focused: UIView?) {
        let inButtons = focused?.isDescendant(of: buttonStack) ?? false
        if inButtons {
            toButtons.preferredFocusEnvironments = editPage.map { [$0] } ?? []
            toButtons.isEnabled = editPage?.firstFocusable != nil
        } else {
            toButtons.preferredFocusEnvironments = buttonStack.arrangedSubviews.first.map { [$0] } ?? []
            toButtons.isEnabled = !buttonStack.arrangedSubviews.isEmpty
        }
    }

    /// Where the page sits: under the question, under the large preview
    /// (the avatar's step), or a card of Settings' rows' width (the summary).
    func setWizardLayout(_ layout: WizardLayout) {
        guard creating, layout != wizardLayout, let editPage else { return }
        wizardLayout = layout
        editPage.place(column: rightColumn)
    }

    /// Focus to the page's first row (a step changed); a step with nothing
    /// to press on the page, or `buttons`: to its first button.
    func refocusPage(buttons: Bool = false) {
        if creating, buttons || editPage?.firstFocusable == nil, let first = buttonStack.arrangedSubviews.first {
            focus(first)
        } else {
            focus(editPage)
        }
    }

    // MARK: Breadcrumbs

    /// Where you are, over both columns at the rows' words: the category,
    /// the pages opened from it — the last at primary. (The group was
    /// dropped 2026-11-23: its label is beside the category already.)
    private func updateCrumbs() {
        guard !creating else { return }
        let names = [editPage?.title ?? shown.title] + stack.compactMap(\.title)
        let text = NSMutableAttributedString()
        for (index, name) in names.enumerated() {
            let last = index == names.count - 1
            text.append(NSAttributedString(string: name + (last ? "" : "  ›  "), attributes: [
                .foregroundColor: CueInk.ui(last ? TextLevel.primary : TextLevel.tertiary),
            ]))
        }
        crumbs.attributedText = text
    }

    // MARK: Focus

    private func focus(_ target: UIView?) {
        wanted = target
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let wanted, wanted.window != nil { return [wanted] }
        if creating, editPage?.firstFocusable == nil, let first = buttonStack.arrangedSubviews.first { return [first] }
        if let editPage { return [stack.last ?? editPage] }
        return menuRows[shown].map { [$0] } ?? []
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        // Focus leaving Settings (Up to the bar): where from, unless the categories.
        if let from = context.previouslyFocusedView, from.isDescendant(of: view),
           !(context.nextFocusedView?.isDescendant(of: view) ?? false) {
            leftFrom = from.isDescendant(of: menu) ? nil : from
        }
        wanted = nil
        if creating { aimButtonsGuide(focused: context.nextFocusedView) }
        refreshFocusState(focused: context.nextFocusedView)
    }

    private func refreshFocusState(focused next: UIView?) {
        if editPage != nil { return }
        if let next, let category = menuRows.first(where: { $0.value === next })?.key {
            inSettings = false
            if category != shown { show(category) }
        } else if let next, next.isDescendant(of: view), !next.isDescendant(of: menu) {
            inSettings = true
        }
        for (category, row) in menuRows { row.selected = inSettings && category == shown }
        leftGuide.isEnabled = inSettings
        leftGuide.preferredFocusEnvironments = menuRows[shown].map { [$0] } ?? []
        rightGuide.isEnabled = !inSettings
        rightGuide.preferredFocusEnvironments = [stack.last ?? pages[shown]].compactMap { $0 }
    }

    // MARK: Back

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { $0.type == .menu }) else { return super.pressesBegan(presses, with: event) }
        back()
    }

    private func back() {
        if !stack.isEmpty { close() }
        else if let editPage {
            if editPage.handleBack() { return }
            editPage.leave()
            onBack()
        }
        else if inSettings { focus(menuRows[shown]) }
        else { onBack() }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { $0.type == .menu }) else { return super.pressesEnded(presses, with: event) }
    }

    // MARK: For the pages

    /// A screen over everything (sign-in, a new profile, a PIN).
    func present(_ content: some View) {
        let host = UIHostingController(rootView: env.wrap(content))
        host.modalPresentationStyle = .fullScreen
        present(host, animated: true)
    }

    func dismissPresented() { presentedViewController?.dismiss(animated: true) }
}

/// A category's page: its sections built from what it reads, again on
/// every change (the rows keep their views), only while it's shown.
@MainActor
class UISettingsPage: UISettingsPageView {
    unowned let host: CardSettingsController
    var env: SettingsEnv { host.env }
    /// A page a row opened: its name, for the breadcrumbs.
    var title: String? { nil }
    private var bag = Set<AnyCancellable>()
    private var queued = false
    private var dirty = true
    var visible = false { didSet { if visible, dirty { reload() } } }

    init(host: CardSettingsController) {
        self.host = host
        super.init()
        setUp()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Back on the page itself: true when it took a step back instead.
    func handleBack() -> Bool { false }

    /// What the page watches.
    func setUp() {}
    func sections() -> [UISettingsSection] { [] }
    func appeared() {}
    func disappeared() {}

    /// What waits for the page to be left (Remove, Delete, Sign Out: no
    /// confirmation, Undo in place until then), by key.
    private var held: [String: () -> Void] = [:]
    func hold(_ key: String, _ action: @escaping () -> Void) { held[key] = action; changed() }
    func undo(_ key: String) { held[key] = nil; changed() }
    func isHeld(_ key: String) -> Bool { held[key] != nil }

    /// Left (Back, another category, a page opened over it, the tab): what
    /// it held is done.
    func leave() {
        disappeared()
        let actions = held.values
        held = [:]
        actions.forEach { $0() }
    }

    /// Undo for what a page holds: one key both ways, so focus stays on it.
    static func undoAction(_ key: String, spelled: Bool = false, title: String = "Undo",
                           _ action: @escaping () -> Void) -> SettingsAction {
        SettingsAction(title: title, icon: "arrow.uturn.backward", key: key, spelled: spelled, action: action)
    }

    func watch<O: ObservableObject>(_ object: O) {
        object.objectWillChange.sink { [weak self] _ in self?.changed() }.store(in: &bag)
    }

    func watch<P: Publisher>(_ publisher: P) where P.Failure == Never {
        publisher.sink { [weak self] _ in self?.changed() }.store(in: &bag)
    }

    /// Built again after this runloop (`objectWillChange` comes before the change).
    func changed() {
        guard visible else { dirty = true; return }
        guard !queued else { return }
        queued = true
        DispatchQueue.main.async { [weak self] in
            self?.queued = false
            self?.reload()
        }
    }

    func reload() {
        dirty = false
        set(sections())
    }

    /// The defaults a page's settings live in (`@AppStorage`'s).
    func watchDefaults() { watch(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) }

    // MARK: A service's key

    /// The key's row's state: checking a new one, a failed one, whether
    /// the saved one works (nil until known).
    final class KeyState {
        var checking = false
        var failed = false
        var works: Bool?
        var checked: String?
    }

    /// "API Key" over the key (masked) and whether it works; Type, Send
    /// from Phone, Remove (Undo until the page is left). A new key is checked before it's
    /// saved.
    func keyRow(_ service: ServiceKey, key: String, state: KeyState,
                setKey: @escaping (String) -> Void) -> UISettingsRow {
        if state.checked != key {
            state.checked = key
            state.works = nil
            if !key.isEmpty {
                Task { [weak self] in
                    let works = await service.check(key)
                    guard state.checked == key else { return }
                    state.works = works
                    self?.changed()
                }
            }
        }
        let detail: String
        if state.checking { detail = "Checking the key…" }
        else if state.failed { detail = "That key didn't work. Check you copied all of it." }
        else if key.isEmpty { detail = "Not added" }
        else { detail = ServiceKey.masked(key) + (state.works == false ? " · Not working" : state.works == true ? " · Working" : "") }
        let check: (String) -> Void = { [weak self] text in
            let candidate = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !candidate.isEmpty else { return }
            state.checking = true
            state.failed = false
            self?.changed()
            Task { [weak self] in
                let valid = await service.validate(candidate)
                state.checking = false
                if valid { setKey(candidate) } else { state.failed = true }
                self?.changed()
            }
        }
        var actions = [
            SettingsAction(title: key.isEmpty ? "Type Key" : "Type a New Key", icon: "keyboard", key: "type") { [weak self] in
                self?.host.keyboard.ask(text: "", placeholder: "\(service.name) API key", commit: check)
            },
            SettingsAction(title: "Send from Phone", icon: "qrcode", key: "phone") { [weak self] in
                self?.host.present(KeyHandoffPage(service: service, save: setKey) { self?.host.dismissPresented() })
            },
        ]
        let held = "key." + service.name
        if isHeld(held) {
            return .actions(.init(id: "key.\(service.name)", title: "API Key", detail: "Removed", dimmed: true,
                                  actions: [Self.undoAction("remove") { [weak self] in self?.undo(held) }]))
        }
        if !key.isEmpty {
            actions.append(SettingsAction(title: "Remove Key", icon: "trash", danger: true, key: "remove") { [weak self] in
                self?.hold(held) { setKey("") }
            })
        }
        return .actions(.init(id: "key.\(service.name)", title: "API Key", detail: detail, actions: actions))
    }
}
