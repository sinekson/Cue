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

/// A page over the "Who's watching?" gate: the settings' controller with
/// only a profile's page, centred (no categories, no Switch row: picking
/// switches); Back, or the profile deleted: out.
struct ProfileGateEditor: UIViewControllerRepresentable {
    let profileID: Int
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
        CardSettingsController(env: env, onBack: onBack, editProfileID: profileID)
    }

    func updateUIViewController(_ controller: CardSettingsController, context: Context) {
        controller.env = env
        controller.onBack = onBack
    }
}

final class CardSettingsController: UIViewController {
    var env: SettingsEnv
    var onBack: () -> Void
    /// The gate's profile page alone, centred.
    let editProfileID: Int?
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

    init(env: SettingsEnv, onBack: @escaping () -> Void, editProfileID: Int? = nil) {
        self.env = env
        self.onBack = onBack
        self.editProfileID = editProfileID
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

    private var rightColumn: CGRect {
        CGRect(x: editProfileID == nil ? FixedFocusMetrics.inset + Self.leftWidth + Self.columnGap : (1920 - Self.rightWidth) / 2,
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

        if let editProfileID {
            let page = UIProfileEditPage(host: self, profileID: editProfileID, fromGate: true)
            page.place(column: rightColumn)
            view.insertSubview(page, belowSubview: crumbs)
            page.visible = true
            editPage = page
            page.appeared()
            gateBackToken = NotificationCenter.default.addObserver(forName: .gateEditorBack, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.back() }
            }
            crumbs.frame.origin.x = rightColumn.minX + UISettings.textInset
            updateCrumbs()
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

    // MARK: Breadcrumbs

    /// Where you are, over both columns at the rows' words: the category,
    /// the pages opened from it — the last at primary. (The group was
    /// dropped 2026-11-23: its label is beside the category already.)
    private func updateCrumbs() {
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
    /// `over`: the page stays under it (About's panel blurs it), fading in.
    func present(_ content: some View, over: Bool = false) {
        let host = UIHostingController(rootView: env.wrap(content))
        host.modalPresentationStyle = over ? .overFullScreen : .fullScreen
        if over {
            host.modalTransitionStyle = .crossDissolve
            host.view.backgroundColor = .clear
        }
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
    func keyRow(_ service: ServiceKey, key: String, state: KeyState, fallbackDetail: String? = nil,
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
        else if key.isEmpty { detail = fallbackDetail ?? "Not added" }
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
