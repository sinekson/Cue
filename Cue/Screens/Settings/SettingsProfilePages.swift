import SwiftUI
import Combine

/// A PIN's steps over everything (set, check the current, a new one),
/// gone when they are.
private struct ProfilePinFlow: View {
    let profile: UserProfile
    @State var step: ProfilePinStep?
    let onDone: () -> Void

    var body: some View {
        Group {
            if let step { ProfilePinEntry(profile: profile, current: step, step: $step) } else { Color.clear }
        }
        .onChange(of: step == nil) { _, done in if done { onDone() } }
    }
}

/// A profile: its top row (the avatar to press for its page, the name,
/// Switch and Delete), Name, the PIN, Use Primary's Add-ons; then Copy
/// Settings in place (from whom, which parts, Copy).
final class UIProfileEditPage: UISettingsPage {
    private let profileID: Int
    /// Over the gate: no Switch row (picking switches).
    private let fromGate: Bool
    private var copy: ProfileSetupCopy?
    private var copying = false

    init(host: CardSettingsController, profileID: Int, fromGate: Bool = false) {
        self.profileID = profileID
        self.fromGate = fromGate
        super.init(host: host)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var title: String? { "Edit Profile" }
    override func setUp() { watch(env.profiles) }

    override func appeared() {
        let profiles = env.profiles
        Task { await profiles.warmAvatarCatalog() }
    }

    override func sections() -> [UISettingsSection] {
        let profiles = env.profiles
        guard let profile = profiles.profiles.first(where: { $0.id == profileID }) else { return [] }
        let primary = profile.id == 1
        let active = profile.id == profiles.activeProfileID
        let notes = profiles.notes(for: profile)
        let env = env
        var actions: [SettingsAction] = []
        if !active, !fromGate {
            actions.append(SettingsAction(title: "Switch to This Profile", icon: "arrow.right.circle", key: "switch") { [weak self] in
                self?.switchTo(profile)
            })
        }
        let deleting = isHeld("delete")
        if deleting {
            actions = [Self.undoAction("delete") { [weak self] in self?.undo("delete") }]
        } else if !primary {
            actions.append(SettingsAction(title: "Delete Profile", icon: "trash", danger: true, key: "delete") { [weak self] in
                self?.hold("delete") { profiles.delete(id: profile.id) }
            })
        }
        var rows: [UISettingsRow] = [
            .profile(.init(id: "pe.header", key: "\(profile.avatarColorHex)|\(profile.avatarID ?? "")|\(profile.name)",
                           title: profile.name, detail: deleting ? "Deleted when you leave" : notes, dimmed: deleting,
                           avatar: { env.wrap(ProfileAvatarView(profile: profile, size: UISettingsAvatarButton.size)) },
                           onAvatar: { [weak self] in
                               guard let self, !self.isHeld("delete") else { return }
                               self.host.open(UIProfileAvatarPage(host: self.host, profileID: profile.id))
                           },
                           actions: actions)),
            .link(.init(id: "pe.name", title: "Name", value: profile.name, chevron: false) { [weak self] in
                self?.host.keyboard.ask(text: profile.name, placeholder: "Profile name") { name in
                    let name = name.trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty { profiles.rename(id: profile.id, to: name) }
                }
            }),
        ]
        // One PIN row, its actions spelled on it (two lit rows were before).
        if profiles.accountAvailable {
            rows.append(.actions(.init(
                id: "pe.pin", title: "PIN",
                detail: profile.pinEnabled ? "Asked before \(profile.name) opens." : "A 4-digit PIN before \(profile.name) opens.",
                actions: profile.pinEnabled ? [
                    SettingsAction(title: "Change", icon: "pencil", key: "pinChange", spelled: true) { [weak self] in
                        self?.pin(profile, .current(thenNew: true))
                    },
                    SettingsAction(title: "Remove", icon: "trash", key: "pinRemove", spelled: true) { [weak self] in
                        self?.pin(profile, .current(thenNew: false))
                    },
                ] : [
                    SettingsAction(title: "Set PIN", icon: "lock", key: "pinSet", spelled: true) { [weak self] in
                        self?.pin(profile, .set)
                    },
                ])))
        }
        if !primary {
            rows.append(.onOff(id: "pe.primaryAddons", title: "Use Primary's Add-ons",
                               description: "Its add-ons instead of its own, kept in step.",
                               isOn: profile.usesPrimaryAddons) { profiles.setUsesPrimaryAddons(id: profile.id, $0) })
        }
        var sections = [UISettingsSection(rows: rows)]
        if profiles.accountAvailable, profiles.profiles.count > 1 { sections.append(copySection(profile)) }
        return sections
    }

    /// Another profile's settings into this one, once: from whom (pills,
    /// a list past three, nothing with one), which parts (each On / Off), the
    /// keys' rule when keys go too, then Copy (Undo until the page is left).
    private func copySection(_ target: UserProfile) -> UISettingsSection {
        let profiles = env.profiles
        let sources = profiles.profiles.filter { $0.id != target.id }
        let copy = copy ?? ProfileSetupCopy(source: sources.first?.id ?? 1, target: target.id)
        let from = sources.first { $0.id == copy.source }?.name ?? ""
        let options = sources.map { SettingsOption(id: "\($0.id)", label: $0.name) }
        let pick: (String) -> Void = { [weak self] id in
            var next = copy
            next.source = Int(id) ?? next.source
            self?.copy = next
            self?.changed()
        }
        // One other profile: no choice to show (the Copy row names it).
        var rows: [UISettingsRow] = options.count < 2 ? [] : [
            options.count <= 3
                ? .choice(.init(id: "cp.from", title: "From", options: options, selection: "\(copy.source)", onPick: pick))
                : .link(.init(id: "cp.from", title: "From", value: from, dropdown: true) { [weak self] in
                    guard let view = self?.host.view else { return }
                    SettingsDropdown.open(from: view, options, selection: "\(copy.source)", onPick: pick)
                }),
        ]
        rows += [
            toggle("cp.tv", "TV Settings", "Cue's and NuvioTV's look, playback, subtitles and more.", copy, \.tv),
            toggle("cp.mobile", "Mobile Settings", "Nuvio Mobile's look, cards, playback and notifications.", copy, \.mobile),
            toggle("cp.desktop", "Desktop Settings", "Nuvio Desktop's look, cards, playback and notifications.", copy, \.desktop),
            toggle("cp.keys", "API Keys", "TMDB, MDBList, debrid, AnimeSkip and IntroDB; no sign-ins.", copy, \.keys),
        ]
        if copy.keys {
            rows.append(.onOff(id: "cp.replace", title: "Replace \(target.name)'s Keys",
                               description: "Keys only \(target.name) has are always kept.", isOn: copy.replaceKeys) { [weak self] on in
                var next = copy
                next.replaceKeys = on
                self?.copy = next
                self?.changed()
            })
        }
        let held = isHeld("copy")
        rows.insert(.actions(.init(
            id: "cp.copy",
            title: copying ? "Copying…" : "Copy from \(from) to \(target.name)",
            detail: held ? "Copied when you leave" : copy.isEmpty ? "Choose something to copy."
                : "Once: later changes stay separate.",
            actions: copying || (copy.isEmpty && !held) ? [] : [held
                ? Self.undoAction("copy", spelled: true) { [weak self] in self?.undo("copy") }
                : SettingsAction(title: "Copy", icon: "doc.on.doc", key: "copy", spelled: true) { [weak self] in
                    self?.hold("copy") { [weak self] in
                        guard let self else { return }
                        self.run(self.copy ?? copy)
                    }
                },
            ])), at: 0)
        return UISettingsSection(label: "Copy Settings", rows: rows)
    }

    private func toggle(_ id: String, _ title: String, _ description: String, _ copy: ProfileSetupCopy,
                        _ part: WritableKeyPath<ProfileSetupCopy, Bool>) -> UISettingsRow {
        .onOff(id: id, title: title, description: description, isOn: copy[keyPath: part]) { [weak self] on in
            var next = copy
            next[keyPath: part] = on
            self?.copy = next
            self?.changed()
        }
    }

    private func run(_ copy: ProfileSetupCopy) {
        copying = true
        changed()
        let profiles = env.profiles
        Task { [weak self] in
            let failure = await profiles.copySetup(copy)
            if let self {
                self.copying = false
                self.changed()
            }
            if let failure {
                ToastCenter.shared.show(failure, icon: "exclamationmark.triangle")
            } else {
                ToastCenter.shared.show("Settings copied", icon: "checkmark")
            }
        }
    }

    private func pin(_ profile: UserProfile, _ step: ProfilePinStep) {
        host.present(ProfilePinFlow(profile: profile, step: step) { [weak self] in self?.host.dismissPresented() })
    }

    private func switchTo(_ profile: UserProfile) {
        let profiles = env.profiles
        guard profile.pinEnabled else { profiles.setActive(profile.id); return }
        host.present(ProfilePinCheck(profile: profile) { [weak self] in
            self?.host.dismissPresented()
            profiles.setActive(profile.id)
        } onCancel: { [weak self] in self?.host.dismissPresented() })
    }
}

// MARK: - New Profile (single screen)

/// Single-screen profile creator: opens the name keyboard at once, then shows
/// a two-column screen with a live 180 pt preview + actions on the left and
/// category pills + round avatar grid on the right. Nothing is created on the
/// account until the user commits.
struct NewProfileScreen: UIViewControllerRepresentable {
    let fromGate: Bool
    let onCreated: (UserProfile, CGPoint?) -> Void
    let onCancel: () -> Void
    @EnvironmentObject private var profiles: ProfileStore

    func makeUIViewController(context: Context) -> NewProfileController {
        NewProfileController(profiles: profiles, fromGate: fromGate, onCreated: onCreated, onCancel: onCancel)
    }

    func updateUIViewController(_ controller: NewProfileController, context: Context) {
        controller.onCreated = onCreated
        controller.onCancel = onCancel
    }
}

@MainActor
final class NewProfileController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate, UIScrollViewDelegate {
    fileprivate enum AvatarChoice: Equatable {
        case colour(String)
        case avatar(id: String, name: String, url: String)
    }

    private struct Category {
        let id: String
        let title: String
        let choices: [AvatarChoice]
    }

    private let profiles: ProfileStore
    private let fromGate: Bool
    var onCreated: (UserProfile, CGPoint?) -> Void
    var onCancel: () -> Void

    private var name = ""
    private var avatarID: String?
    private var colorHex: String
    private var pin: String?
    private var creating = false
    private var askedName = false
    private var categories: [Category] = []
    private var activeCategoryIndex = 0
    private var previewOverride: AvatarChoice?
    private var lastHeroFace: AvatarChoice?

    private let contentView = UIView()
    private let keyboard = UISettingsKeyboard()
    private var bag = Set<AnyCancellable>()
    nonisolated(unsafe) private var gateBackToken: NSObjectProtocol?

    // Band 1 — Horizontal hero
    private let previewAvatar = UIView()
    private let previewDisc = UIView()
    private let previewImage = UIImageView()
    private let previewInitial = UILabel()
    private let previewRim = UIView()
    private let previewLock = UIView()
    private let previewLockIcon = UIImageView()
    private let nameLabel = EndFadeLabel()
    private let subtitleLabel = EndFadeLabel()

    // Band 2 — Gliding category capsule bar & single-row horizontal avatar strip
    private let categoryScroll = UIScrollView()
    private let categoryBar = NewProfileCategoryBar()
    private var categoryOffset: CGFloat = 0
    private let avatarLayout = UICollectionViewFlowLayout()
    private lazy var avatarCollection = UICollectionView(frame: .zero, collectionViewLayout: avatarLayout)
    private var lastFocusedIndexByCategory: [String: Int] = [:]

    // Band 3 — Bottom action strip
    private let actionStack = UIStackView()
    private let primaryButton = NewProfileActionButton(prominent: true)
    private var primaryWidthConstraint: NSLayoutConstraint!
    private let renameButton = NewProfileActionButton()
    private let setPinButton = NewProfileActionButton()
    private let changePinButton = NewProfileActionButton()
    private let removePinButton = NewProfileActionButton(danger: true)
    private let actionHintLabel = UISettings.label(22, .medium, TextLevel.tertiary)

    // Focus routing across the two vertical gaps
    private let categoriesToRowGuide = UIFocusGuide()
    private let rowToCategoriesGuide = UIFocusGuide()
    private let rowToActionsGuide = UIFocusGuide()
    private let actionsToRowGuide = UIFocusGuide()
    private weak var wantedFocus: UIView?

    private static let stageInset: CGFloat = FixedFocusMetrics.inset
    private static let stageWidth: CGFloat = 1920 - 2 * stageInset
    private static let previewSize: CGFloat = 160
    private static let heroY: CGFloat = 240
    private static let heroTextGap: CGFloat = 32
    private static let categoryY: CGFloat = 460
    private static let categoryHeight: CGFloat = 60
    private static let tileSize: CGFloat = 128
    private static let tileGap: CGFloat = 36
    private static let rowLiftRoom: CGFloat = 20
    private static let rowY: CGFloat = 536
    private static let rowHeight: CGFloat = tileSize + 2 * rowLiftRoom
    private static let actionBarY: CGFloat = 748
    private static let actionHeight: CGFloat = 56
    private static let actionSpacing: CGFloat = 16
    private static let actionHintY: CGFloat = 816

    init(profiles: ProfileStore, fromGate: Bool,
         onCreated: @escaping (UserProfile, CGPoint?) -> Void,
         onCancel: @escaping () -> Void) {
        self.profiles = profiles
        self.fromGate = fromGate
        self.onCreated = onCreated
        self.onCancel = onCancel
        let used = Set(profiles.profiles.map(\.id)).union(profiles.deletedProfileIDs)
        let slot = (1...ProfileStore.maxProfiles).first { !used.contains($0) } ?? 1
        self.colorHex = ProfileStore.avatarColors[(slot - 1) % ProfileStore.avatarColors.count]
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let gateBackToken { NotificationCenter.default.removeObserver(gateBackToken) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        keyboard.attach(to: view)

        contentView.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        contentView.alpha = 0
        view.addSubview(contentView)

        buildHero()
        buildPicker()
        buildActionBar()
        buildFocusGuides()
        rebuildCategories()
        updatePreview(animated: false)
        layoutHero()
        updateButtons()

        profiles.$avatarCatalog
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuildCategories()
                self?.updatePreview(animated: false)
                if let profiles = self?.profiles {
                    Task { await profiles.warmAvatarCatalog() }
                }
            }
            .store(in: &bag)

        Task { await profiles.warmAvatarCatalog() }

        profiles.$accountAvailable
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateButtons() }
            .store(in: &bag)

        gateBackToken = NotificationCenter.default.addObserver(forName: .gateEditorBack, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleBack() }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !askedName else { return }
        askedName = true
        askName(initial: true)
    }

    // MARK: - Build UI

    private func buildHero() {
        previewAvatar.frame = CGRect(x: 0, y: Self.heroY, width: Self.previewSize, height: Self.previewSize)
        previewDisc.frame = previewAvatar.bounds
        previewDisc.layer.cornerRadius = Self.previewSize / 2
        previewDisc.layer.shadowColor = UIColor.black.cgColor
        previewDisc.layer.shadowOpacity = 0.40
        previewDisc.layer.shadowRadius = 18
        previewDisc.layer.shadowOffset = CGSize(width: 0, height: 10)
        previewDisc.layer.shadowPath = UIBezierPath(ovalIn: previewDisc.bounds).cgPath

        previewImage.frame = previewDisc.bounds
        previewImage.contentMode = .scaleAspectFill
        previewImage.clipsToBounds = true
        previewImage.layer.cornerRadius = Self.previewSize / 2

        previewInitial.frame = previewDisc.bounds
        previewInitial.font = .systemFont(ofSize: Self.previewSize * 0.42, weight: .heavy)
        previewInitial.textColor = .white
        previewInitial.textAlignment = .center

        previewRim.frame = previewDisc.bounds
        previewRim.isUserInteractionEnabled = false
        previewRim.layer.cornerRadius = Self.previewSize / 2
        previewRim.layer.borderWidth = 2

        let lockSize: CGFloat = 40
        previewLock.frame = CGRect(x: Self.previewSize - lockSize, y: Self.previewSize - lockSize,
                                   width: lockSize, height: lockSize)
        previewLock.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        previewLock.layer.cornerRadius = lockSize / 2
        previewLock.isUserInteractionEnabled = false
        previewLock.alpha = 0

        previewLockIcon.frame = previewLock.bounds
        previewLockIcon.contentMode = .center
        previewLockIcon.image = UISettings.symbol("lock.fill", 20, .bold)?.withRenderingMode(.alwaysTemplate)
        previewLockIcon.tintColor = UIColor.white.withAlphaComponent(TextLevel.primary)
        previewLock.addSubview(previewLockIcon)

        previewAvatar.addSubview(previewDisc)
        previewDisc.addSubview(previewImage)
        previewDisc.addSubview(previewInitial)
        previewDisc.addSubview(previewRim)
        previewAvatar.addSubview(previewLock)
        contentView.addSubview(previewAvatar)

        nameLabel.font = .systemFont(ofSize: 42, weight: .semibold)
        nameLabel.textColor = CueInk.ui(TextLevel.primary)
        nameLabel.textAlignment = .left
        nameLabel.numberOfLines = 1
        contentView.addSubview(nameLabel)

        subtitleLabel.font = .systemFont(ofSize: 24, weight: .regular)
        subtitleLabel.textColor = CueInk.ui(TextLevel.secondary)
        subtitleLabel.textAlignment = .left
        subtitleLabel.numberOfLines = 1
        contentView.addSubview(subtitleLabel)
    }

    private func buildPicker() {
        categoryScroll.frame = CGRect(x: Self.stageInset, y: Self.categoryY,
                                      width: Self.stageWidth, height: Self.categoryHeight)
        categoryScroll.clipsToBounds = false
        categoryScroll.showsHorizontalScrollIndicator = false
        categoryScroll.contentInsetAdjustmentBehavior = .never
        categoryScroll.delegate = self
        contentView.addSubview(categoryScroll)

        categoryBar.onFocusCategory = { [weak self] index, item in
            guard let self else { return }
            self.selectCategory(index)
            self.scrollCategoryItemIntoView(item)
        }
        categoryScroll.addSubview(categoryBar)

        avatarLayout.scrollDirection = .horizontal
        avatarLayout.itemSize = CGSize(width: Self.tileSize, height: Self.tileSize)
        avatarLayout.minimumLineSpacing = Self.tileGap

        avatarCollection.frame = CGRect(x: 0, y: Self.rowY, width: 1920, height: Self.rowHeight)
        avatarCollection.backgroundColor = .clear
        avatarCollection.clipsToBounds = false
        avatarCollection.showsHorizontalScrollIndicator = false
        avatarCollection.contentInsetAdjustmentBehavior = .never
        avatarCollection.remembersLastFocusedIndexPath = false
        avatarCollection.dataSource = self
        avatarCollection.delegate = self
        avatarCollection.register(NewProfileAvatarCell.self, forCellWithReuseIdentifier: "avatar")
        contentView.addSubview(avatarCollection)
    }

    private func buildActionBar() {
        actionStack.axis = .horizontal
        actionStack.spacing = Self.actionSpacing
        actionStack.alignment = .center
        contentView.addSubview(actionStack)

        primaryButton.set(title: fromGate ? "Start Watching" : "Create Profile", icon: nil)
        primaryButton.onSelect = { [weak self] in self?.create() }

        renameButton.set(title: nil, icon: "pencil")
        renameButton.accessibilityLabel = "Rename"
        renameButton.onSelect = { [weak self] in self?.askName(initial: false) }

        setPinButton.set(title: nil, icon: "lock")
        setPinButton.accessibilityLabel = "Set PIN"
        setPinButton.onSelect = { [weak self] in self?.openPinFlow() }

        changePinButton.set(title: nil, icon: "lock.fill")
        changePinButton.accessibilityLabel = "Change PIN"
        changePinButton.onSelect = { [weak self] in self?.openPinFlow() }

        removePinButton.set(title: nil, icon: "trash")
        removePinButton.accessibilityLabel = "Remove PIN"
        removePinButton.onSelect = { [weak self] in
            guard let self else { return }
            self.pin = nil
            self.updateButtons()
            self.updatePreview(animated: true)
            self.focus(self.setPinButton)
        }

        primaryButton.translatesAutoresizingMaskIntoConstraints = false
        primaryWidthConstraint = primaryButton.widthAnchor.constraint(equalToConstant: 220)
        primaryWidthConstraint.isActive = true
        primaryButton.heightAnchor.constraint(equalToConstant: Self.actionHeight).isActive = true

        for iconButton in [renameButton, setPinButton, changePinButton, removePinButton] {
            iconButton.translatesAutoresizingMaskIntoConstraints = false
            iconButton.widthAnchor.constraint(equalToConstant: Self.actionHeight).isActive = true
            iconButton.heightAnchor.constraint(equalToConstant: Self.actionHeight).isActive = true
        }

        for button in [primaryButton, renameButton, setPinButton, changePinButton, removePinButton] {
            actionStack.addArrangedSubview(button)
        }

        actionHintLabel.textAlignment = .center
        actionHintLabel.alpha = 0
        contentView.addSubview(actionHintLabel)
    }

    private func layoutHero() {
        let nameWidth = ceil(nameLabel.intrinsicContentSize.width)
        let textWidth = min(560, max(260, nameWidth))
        let totalWidth = Self.previewSize + Self.heroTextGap + textWidth
        let heroX = (1920 - totalWidth) / 2
        previewAvatar.frame = CGRect(x: heroX, y: Self.heroY, width: Self.previewSize, height: Self.previewSize)

        let textX = previewAvatar.frame.maxX + Self.heroTextGap
        let textY = Self.heroY + (Self.previewSize - 84) / 2
        nameLabel.frame = CGRect(x: textX, y: textY, width: textWidth, height: 50)
        subtitleLabel.frame = CGRect(x: textX, y: textY + 54, width: textWidth, height: 30)
    }

    private func layoutActionBar() {
        let primaryWidth = primaryButton.preferredCapsuleWidth(minWidth: 220, horizontalPadding: 64)
        primaryWidthConstraint.constant = primaryWidth

        let visibleButtons = actionStack.arrangedSubviews.filter { !$0.isHidden }
        let iconCount = max(0, visibleButtons.count - 1)
        let totalWidth = primaryWidth + CGFloat(iconCount) * (Self.actionSpacing + Self.actionHeight)
        actionStack.frame = CGRect(x: (1920 - totalWidth) / 2, y: Self.actionBarY,
                                   width: totalWidth, height: Self.actionHeight)
        actionStack.layoutIfNeeded()
        updateActionHint(focused: UISettings.focusedView(in: view), animated: false)
    }

    private func buildFocusGuides() {
        for guide in [categoriesToRowGuide, rowToCategoriesGuide, rowToActionsGuide, actionsToRowGuide] {
            contentView.addLayoutGuide(guide)
        }
        let catToRowTop = Self.categoryY + Self.categoryHeight
        let rowToActionTop = Self.rowY + Self.rowHeight
        NSLayoutConstraint.activate([
            categoriesToRowGuide.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            categoriesToRowGuide.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            categoriesToRowGuide.topAnchor.constraint(equalTo: contentView.topAnchor, constant: catToRowTop),
            categoriesToRowGuide.bottomAnchor.constraint(equalTo: contentView.topAnchor, constant: Self.rowY),

            rowToCategoriesGuide.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            rowToCategoriesGuide.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            rowToCategoriesGuide.topAnchor.constraint(equalTo: contentView.topAnchor, constant: catToRowTop),
            rowToCategoriesGuide.bottomAnchor.constraint(equalTo: contentView.topAnchor, constant: Self.rowY),

            rowToActionsGuide.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            rowToActionsGuide.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            rowToActionsGuide.topAnchor.constraint(equalTo: contentView.topAnchor, constant: rowToActionTop),
            rowToActionsGuide.bottomAnchor.constraint(equalTo: contentView.topAnchor, constant: Self.actionBarY),

            actionsToRowGuide.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            actionsToRowGuide.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            actionsToRowGuide.topAnchor.constraint(equalTo: contentView.topAnchor, constant: rowToActionTop),
            actionsToRowGuide.bottomAnchor.constraint(equalTo: contentView.topAnchor, constant: Self.actionBarY),
        ])
    }

    // MARK: - Data & State

    private var activeChoices: [AvatarChoice] {
        guard categories.indices.contains(activeCategoryIndex) else { return [] }
        return categories[activeCategoryIndex].choices
    }

    private func rebuildCategories() {
        let previousID = categories.indices.contains(activeCategoryIndex) ? categories[activeCategoryIndex].id : nil
        var built: [Category] = [
            Category(id: "colours", title: "Colours", choices: ProfileStore.avatarColors.map { .colour($0) }),
        ]
        for group in AvatarChoices.groups(profiles.avatarCatalog) where !group.items.isEmpty {
            built.append(Category(
                id: "cat." + group.name.lowercased(),
                title: group.name,
                choices: group.items.map { .avatar(id: $0.id, name: $0.displayName, url: $0.imageURL) }
            ))
        }
        categories = built
        if let previousID, let idx = categories.firstIndex(where: { $0.id == previousID }) {
            activeCategoryIndex = idx
        } else {
            activeCategoryIndex = 0
        }
        layoutCategoryBar()
        reloadActiveCategory()
    }

    private func layoutCategoryBar() {
        categoryBar.configure(titles: categories.map(\.title), activeIndex: activeCategoryIndex)
        let barSize = categoryBar.preferredSize(height: Self.categoryHeight)
        let barX = barSize.width <= Self.stageWidth ? floor((Self.stageWidth - barSize.width) / 2) : 0
        categoryBar.frame = CGRect(x: barX, y: 0, width: barSize.width, height: Self.categoryHeight)
        categoryBar.layoutIfNeeded()
        categoryScroll.contentSize = CGSize(width: max(Self.stageWidth, barSize.width), height: Self.categoryHeight)
        categoryOffset = 0
        categoryScroll.contentOffset = .zero
        updateFocusGuides(focused: UISettings.focusedView(in: view))
    }

    private func selectCategory(_ index: Int) {
        guard categories.indices.contains(index), index != activeCategoryIndex else { return }
        activeCategoryIndex = index
        categoryBar.setActive(index, animated: true)
        reloadActiveCategory()
    }

    private func reloadActiveCategory() {
        UIView.performWithoutAnimation {
            let contentW = updateRowInsets()
            avatarLayout.invalidateLayout()
            avatarCollection.reloadData()
            avatarCollection.layoutIfNeeded()

            let count = activeChoices.count
            if count > 0, contentW > Self.stageWidth, let target = preferredAvatarIndex() {
                avatarCollection.scrollToItem(at: IndexPath(item: target, section: 0),
                                              at: .centeredHorizontally, animated: false)
            } else {
                avatarCollection.setContentOffset(.zero, animated: false)
            }
            avatarCollection.layoutIfNeeded()
        }
        updateFocusGuides(focused: UISettings.focusedView(in: view))
    }

    @discardableResult
    private func updateRowInsets() -> CGFloat {
        let count = activeChoices.count
        let contentW = CGFloat(count) * Self.tileSize + CGFloat(max(0, count - 1)) * Self.tileGap
        let side: CGFloat = contentW <= Self.stageWidth ? floor((1920 - contentW) / 2) : Self.stageInset
        avatarLayout.sectionInset = UIEdgeInsets(top: Self.rowLiftRoom, left: side,
                                                 bottom: Self.rowLiftRoom, right: side)
        return contentW
    }

    private func configure(cell: NewProfileAvatarCell, choice: AvatarChoice, initial: String) {
        switch choice {
        case .colour(let hex):
            cell.configure(colourHex: hex, initial: initial, chosen: isCommitted(choice))
        case .avatar(_, _, let url):
            cell.configure(avatarURL: url, chosen: isCommitted(choice))
        }
    }

    private func refreshVisibleCells() {
        let choices = activeChoices
        let initial = profileInitial
        for case let cell as NewProfileAvatarCell in avatarCollection.visibleCells {
            guard let ip = avatarCollection.indexPath(for: cell), choices.indices.contains(ip.item) else { continue }
            configure(cell: cell, choice: choices[ip.item], initial: initial)
        }
    }

    private func isCommitted(_ choice: AvatarChoice) -> Bool {
        switch choice {
        case .colour(let hex):
            return avatarID == nil && colorHex.uppercased() == hex.uppercased()
        case .avatar(let id, _, _):
            return avatarID == id
        }
    }

    private func commit(choice: AvatarChoice) {
        switch choice {
        case .colour(let hex):
            colorHex = hex
            avatarID = nil
        case .avatar(let id, _, _):
            avatarID = id
        }
        previewOverride = nil
        refreshVisibleCells()
        updatePreview(animated: true)
    }

    private var profileInitial: String {
        String(name.first ?? "?").uppercased()
    }

    private var activeChoice: AvatarChoice {
        if let previewOverride { return previewOverride }
        if let avatarID, let item = profiles.avatarCatalog.first(where: { $0.id == avatarID }) {
            return .avatar(id: avatarID, name: item.displayName, url: item.imageURL)
        }
        return .colour(colorHex)
    }

    private func updatePreview(animated: Bool) {
        nameLabel.text = name.isEmpty ? "New Profile" : name
        let outlines = FixedFocusRing.outlines
        previewRim.layer.borderColor = UIColor.white.withAlphaComponent(0.30).cgColor
        previewRim.alpha = outlines == .off ? 0 : 1

        let choice = activeChoice
        let faceChanged = choice != lastHeroFace
        lastHeroFace = choice
        let avatarTitle: String = switch choice {
        case .colour: "Initials"
        case .avatar(_, let displayName, _): displayName
        }
        let nextSubtitle = pin == nil ? avatarTitle : "\(avatarTitle) · PIN"

        let applyFace = { [self] in
            switch choice {
            case .colour(let hex):
                previewDisc.backgroundColor = UIColor(Color(profileHex: hex))
                previewImage.isHidden = true
                previewImage.image = nil
                previewImage.accessibilityIdentifier = nil
                previewInitial.isHidden = false
                previewInitial.text = profileInitial
            case .avatar(_, _, let url):
                previewDisc.backgroundColor = UIColor(Color(profileHex: colorHex))
                previewInitial.isHidden = true
                previewImage.isHidden = false
                UISettingsPicture.loadAvatar(url, into: previewImage, keepCurrent: true)
            }
        }
        let subtitleChanged = subtitleLabel.text != nextSubtitle
        if animated {
            if faceChanged {
                UIView.transition(with: previewDisc, duration: 0.15,
                                  options: [.transitionCrossDissolve, .beginFromCurrentState, .allowUserInteraction]) {
                    applyFace()
                }
            } else {
                applyFace()
            }
            if subtitleChanged {
                UIView.transition(with: subtitleLabel, duration: 0.15,
                                  options: [.transitionCrossDissolve, .beginFromCurrentState, .allowUserInteraction]) {
                    self.subtitleLabel.text = nextSubtitle
                }
            }
            UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.previewLock.alpha = self.pin != nil ? 1 : 0
            }
        } else {
            applyFace()
            subtitleLabel.text = nextSubtitle
            previewLock.alpha = pin != nil ? 1 : 0
        }
    }

    private func updateButtons() {
        primaryButton.set(title: creating ? "Creating…" : fromGate ? "Start Watching" : "Create Profile", icon: nil)
        let hasAccount = profiles.accountAvailable
        let hasPin = pin != nil
        setPinButton.isHidden = !hasAccount || hasPin
        changePinButton.isHidden = !hasAccount || !hasPin
        removePinButton.isHidden = !hasAccount || !hasPin
        layoutActionBar()
    }

    private func updateActionHint(focused: UIView?, animated: Bool) {
        let matched: (UIView, String)? = {
            if focused === renameButton { return (renameButton, "Rename") }
            if focused === setPinButton { return (setPinButton, "Set PIN") }
            if focused === changePinButton { return (changePinButton, "Change PIN") }
            if focused === removePinButton { return (removePinButton, "Remove PIN") }
            return nil
        }()
        let apply = {
            if let (button, text) = matched {
                let cx = button.convert(CGPoint(x: button.bounds.midX, y: 0), to: self.contentView).x
                self.actionHintLabel.text = text
                self.actionHintLabel.frame = CGRect(x: cx - 110, y: Self.actionHintY, width: 220, height: 28)
                self.actionHintLabel.alpha = 1
            } else {
                self.actionHintLabel.alpha = 0
            }
        }
        if animated {
            UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: apply)
        } else {
            apply()
        }
    }

    // MARK: - Actions

    private func askName(initial: Bool) {
        keyboard.ask(text: name, placeholder: "Profile name") { [weak self] text in
            guard let self else { return }
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if initial {
                    self.onCancel()
                } else {
                    self.focus(self.renameButton)
                }
                return
            }
            self.name = trimmed
            self.refreshVisibleCells()
            self.updatePreview(animated: !initial)
            self.layoutHero()
            if initial {
                self.contentView.alpha = 0.01
                UIView.animate(withDuration: Motion.fadeDuration) {
                    self.contentView.alpha = 1
                }
                self.focus(self.primaryButton)
            } else {
                self.focus(self.renameButton)
            }
        }
    }

    private func openPinFlow() {
        let displayName = name.isEmpty ? "New Profile" : name
        let flow = NewProfilePinFlow(name: displayName, onDone: { [weak self] newPin in
            guard let self else { return }
            self.pin = newPin
            self.dismiss(animated: true) {
                self.updateButtons()
                self.updatePreview(animated: true)
                self.focus(self.primaryButton)
            }
        }, onCancel: { [weak self] in
            guard let self else { return }
            self.dismiss(animated: true) {
                let target: UIView = self.pin == nil ? self.setPinButton : self.changePinButton
                self.focus(target)
            }
        })
        let host = UIHostingController(rootView: flow)
        host.modalPresentationStyle = .fullScreen
        present(host, animated: true)
    }

    private func create() {
        guard !creating else { return }
        guard !name.isEmpty else { askName(initial: false); return }
        guard let created = profiles.addProfile(name: name) else {
            ToastCenter.shared.show("Can't add a profile just yet — try again in a moment",
                                    icon: "person.crop.circle.badge.exclamationmark")
            return
        }
        creating = true
        updateButtons()
        if let avatarID {
            profiles.setAvatar(id: created.id, avatarID: avatarID)
        } else {
            profiles.setColor(id: created.id, hex: colorHex)
        }
        // Add-ons only supply streams: Primary's, until it picks its own.
        profiles.setUsesPrimaryAddons(id: created.id, true)
        let avatarCenter = previewAvatar.convert(CGPoint(x: previewAvatar.bounds.midX, y: previewAvatar.bounds.midY), to: nil)
        let pendingPin = pin
        Task { [weak self] in
            guard let self else { return }
            if let pendingPin,
               case .failure(let message) = await self.profiles.setPin(id: created.id, pin: pendingPin, currentPin: nil) {
                ToastCenter.shared.show("PIN not set — \(message)", icon: "lock.slash")
            }
            let finalProfile = self.profiles.profiles.first { $0.id == created.id } ?? created
            self.onCreated(finalProfile, avatarCenter)
        }
    }

    // MARK: - Collection View

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        activeChoices.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "avatar", for: indexPath) as! NewProfileAvatarCell
        configure(cell: cell, choice: activeChoices[indexPath.item], initial: profileInitial)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView,
                        indexPathForPreferredFocusedViewIn collectionViewAgain: UICollectionView) -> IndexPath? {
        guard let item = preferredAvatarIndex() else { return nil }
        return IndexPath(item: item, section: 0)
    }

    func collectionView(_ collectionView: UICollectionView, didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
                        with coordinator: UIFocusAnimationCoordinator) {
        guard let next = context.nextFocusedIndexPath,
              categories.indices.contains(activeCategoryIndex),
              activeChoices.indices.contains(next.item) else { return }
        let category = categories[activeCategoryIndex]
        lastFocusedIndexByCategory[category.id] = next.item
        previewOverride = activeChoices[next.item]
        updatePreview(animated: true)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard activeChoices.indices.contains(indexPath.item) else { return }
        commit(choice: activeChoices[indexPath.item])
    }

    // MARK: - Focus & Scroll

    private func focus(_ target: UIView?) {
        wantedFocus = target
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let wantedFocus, wantedFocus.window != nil, wantedFocus.canBecomeFocused {
            return [wantedFocus]
        }
        return [primaryButton]
    }

    private func preferredAvatarIndex() -> Int? {
        let choices = activeChoices
        guard !choices.isEmpty, categories.indices.contains(activeCategoryIndex) else { return nil }
        if let committed = choices.firstIndex(where: { isCommitted($0) }) { return committed }
        let catID = categories[activeCategoryIndex].id
        if let saved = lastFocusedIndexByCategory[catID], choices.indices.contains(saved) { return saved }
        return 0
    }

    private func updateFocusGuides(focused: UIView?) {
        let inCategories = focused?.isDescendant(of: categoryScroll) ?? false
        let inRow = focused?.isDescendant(of: avatarCollection) ?? false
        let inActions = focused?.isDescendant(of: actionStack) ?? false
        let hasChoices = !activeChoices.isEmpty
        let activeItem = categoryBar.activeItem

        categoriesToRowGuide.isEnabled = inCategories && hasChoices
        categoriesToRowGuide.preferredFocusEnvironments = hasChoices ? [avatarCollection] : []

        rowToCategoriesGuide.isEnabled = inRow && activeItem != nil
        rowToCategoriesGuide.preferredFocusEnvironments = activeItem.map { [$0] } ?? []

        rowToActionsGuide.isEnabled = inRow
        rowToActionsGuide.preferredFocusEnvironments = [primaryButton]

        actionsToRowGuide.isEnabled = inActions && hasChoices
        actionsToRowGuide.preferredFocusEnvironments = hasChoices ? [avatarCollection] : []
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        wantedFocus = nil
        let next = context.nextFocusedView
        let prev = context.previouslyFocusedView

        categoryBar.updateFocus(focused: next, animated: true)

        let wasInRow = prev?.isDescendant(of: avatarCollection) ?? false
        let isInRow = next?.isDescendant(of: avatarCollection) ?? false
        if wasInRow, !isInRow, previewOverride != nil {
            previewOverride = nil
            updatePreview(animated: true)
        }

        updateActionHint(focused: next, animated: true)
        updateFocusGuides(focused: next)
    }

    private func scrollCategoryItemIntoView(_ item: UIView) {
        let maxOffset = max(0, categoryScroll.contentSize.width - categoryScroll.bounds.width)
        guard maxOffset > 0 else { return }
        let frame = item.convert(item.bounds, to: categoryScroll)
        var target = categoryOffset
        let pad: CGFloat = 24
        if frame.maxX + pad > target + categoryScroll.bounds.width {
            target = frame.maxX + pad - categoryScroll.bounds.width
        }
        if frame.minX - pad < target {
            target = frame.minX - pad
        }
        target = min(max(0, target), maxOffset)
        guard abs(target - categoryOffset) > 0.5 else { return }
        categoryOffset = target
        FixedFocusMotion.run(duration: Motion.moveDuration, animations: {
            self.categoryScroll.contentOffset = CGPoint(x: target, y: 0)
        }) { _ in }
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        if scrollView === categoryScroll {
            targetContentOffset.pointee = scrollView.contentOffset
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView === categoryScroll, abs(scrollView.contentOffset.x - categoryOffset) > 0.5 {
            scrollView.contentOffset = CGPoint(x: categoryOffset, y: 0)
        }
    }

    // MARK: - Back

    private func handleBack() {
        guard !creating, presentedViewController == nil else { return }
        onCancel()
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { $0.type == .menu }) else { return super.pressesBegan(presses, with: event) }
        handleBack()
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { $0.type == .menu }) else { return super.pressesEnded(presses, with: event) }
    }
}

/// Flat action capsule (or 56×56 icon circle) matching Cue's flat controls.
private final class NewProfileActionButton: UISettingsPill {
    private let prominent: Bool
    private let danger: Bool
    private let stack = UIStackView()
    private let iconView = UIImageView()
    private let label = UISettings.label(24, .medium)

    init(prominent: Bool = false, danger: Bool = false) {
        self.prominent = prominent
        self.danger = danger
        super.init(frame: .zero)
        platter.backgroundColor = prominent ? UISettings.selectedFill : UISettings.restFill
        stack.axis = .horizontal
        stack.spacing = 10
        stack.alignment = .center
        stack.isUserInteractionEnabled = false
        iconView.contentMode = .center
        label.textAlignment = .center
        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(label)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
        ])
        styleContent(focused: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    func preferredCapsuleWidth(minWidth: CGFloat, horizontalPadding: CGFloat) -> CGFloat {
        let textWidth = ceil(label.intrinsicContentSize.width)
        return max(minWidth, textWidth + horizontalPadding)
    }

    func set(title: String?, icon: String?) {
        label.text = title
        label.isHidden = title == nil
        if let icon {
            iconView.image = UISettings.symbol(icon, 21)?.withRenderingMode(.alwaysTemplate)
            iconView.isHidden = false
        } else {
            iconView.image = nil
            iconView.isHidden = true
        }
        styleContent(focused: isFocused)
    }

    override func styleContent(focused: Bool) {
        let color: UIColor = danger ? .systemRed
            : focused ? .black
            : CueInk.ui(TextLevel.primary)
        label.textColor = color
        iconView.tintColor = color
    }
}

/// Gliding capsule category bar matching Cue's `ScopePill` look (`FlatControl.rest` track + gliding highlight).
private final class NewProfileCategoryBar: UIView {
    private let track = UIView()
    private let highlight = UIView()
    private var items: [NewProfileCategoryItem] = []
    private var activeIndex = 0
    private var barFocused = false

    var onFocusCategory: (Int, UIView) -> Void = { _, _ in }

    var activeItem: UIView? {
        items.indices.contains(activeIndex) ? items[activeIndex] : nil
    }

    private static let trackPadX: CGFloat = 6
    private static let itemY: CGFloat = 6
    private static let itemHeight: CGFloat = 48
    private static let itemPaddingX: CGFloat = 24

    override init(frame: CGRect) {
        super.init(frame: frame)
        track.backgroundColor = UISettings.restFill
        track.layer.borderWidth = 1
        addSubview(track)

        highlight.isUserInteractionEnabled = false
        track.addSubview(highlight)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(titles: [String], activeIndex: Int) {
        self.activeIndex = activeIndex
        items.forEach { $0.removeFromSuperview() }
        items = []

        var x = Self.trackPadX
        for (index, title) in titles.enumerated() {
            let item = NewProfileCategoryItem(title: title, paddingX: Self.itemPaddingX)
            item.reachable = { [weak self, index] in
                guard let self else { return false }
                return index == self.activeIndex || self.barFocused
            }
            item.onFocus = { [weak self, weak item] in
                guard let self, let item else { return }
                self.onFocusCategory(index, item)
            }
            let w = item.preferredWidth()
            item.frame = CGRect(x: x, y: Self.itemY, width: w, height: Self.itemHeight)
            track.addSubview(item)
            items.append(item)
            x += w
        }
        let width = x + Self.trackPadX
        track.frame = CGRect(x: 0, y: 0, width: width, height: Self.itemHeight + 2 * Self.itemY)
        applyHighlight(animated: false)
        setNeedsLayout()
    }

    func preferredSize(height: CGFloat) -> CGSize {
        let width = track.frame.width
        return CGSize(width: max(width, height), height: height)
    }

    func setActive(_ index: Int, animated: Bool) {
        guard items.indices.contains(index), index != activeIndex else { return }
        activeIndex = index
        applyHighlight(animated: animated)
    }

    func updateFocus(focused: UIView?, animated: Bool) {
        let nowFocused = focused?.isDescendant(of: self) ?? false
        guard nowFocused != barFocused else { return }
        barFocused = nowFocused
        applyHighlight(animated: animated)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        track.frame = bounds
        track.layer.cornerRadius = bounds.height / 2
        track.layer.borderColor = UISettings.hairline.resolvedColor(with: traitCollection).cgColor
        applyHighlightFrame()
    }

    private func applyHighlight(animated: Bool) {
        let update = {
            self.applyHighlightFrame()
            self.highlight.backgroundColor = self.barFocused ? .white : UISettings.selectedFill
            self.highlight.layer.shadowColor = UIColor.black.cgColor
            self.highlight.layer.shadowOpacity = self.barFocused ? 0.38 : 0
            self.highlight.layer.shadowRadius = 12
            self.highlight.layer.shadowOffset = CGSize(width: 0, height: 6)
            for (i, item) in self.items.enumerated() {
                item.style(active: i == self.activeIndex, barFocused: self.barFocused)
            }
        }
        if animated {
            UIView.animate(springDuration: 0.25, bounce: 0, initialSpringVelocity: 0, delay: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction], animations: update)
        } else {
            update()
        }
    }

    private func applyHighlightFrame() {
        guard items.indices.contains(activeIndex) else {
            highlight.isHidden = true
            return
        }
        highlight.isHidden = false
        let base = items[activeIndex].frame
        let target = barFocused ? base.insetBy(dx: -3, dy: -2) : base
        highlight.frame = target
        highlight.layer.cornerRadius = target.height / 2
    }
}

private final class NewProfileCategoryItem: UIView {
    private let label = UISettings.label(24, .semibold)
    var reachable: () -> Bool = { true }
    var onFocus: () -> Void = {}

    init(title: String, paddingX: CGFloat) {
        super.init(frame: .zero)
        label.text = title
        label.textAlignment = .center
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(label)
        let w = ceil(label.intrinsicContentSize.width) + 2 * paddingX
        frame = CGRect(x: 0, y: 0, width: w, height: 48)
        label.frame = bounds
    }

    required init?(coder: NSCoder) { fatalError() }

    func preferredWidth() -> CGFloat { frame.width }

    override var canBecomeFocused: Bool { reachable() }

    func style(active: Bool, barFocused: Bool) {
        if active && barFocused {
            label.textColor = .black
        } else if active {
            label.textColor = CueInk.ui(TextLevel.primary)
        } else {
            label.textColor = CueInk.ui(TextLevel.secondary)
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        if context.nextFocusedView === self { onFocus() }
    }
}

/// Round avatar cell matching `GateAvatarFace`, with a bottom-trailing checkmark badge when committed.
private final class NewProfileAvatarCell: UICollectionViewCell {
    static let side: CGFloat = 128

    private let disc = UIView()
    private let picture = UIImageView()
    private let initial = UILabel()
    private let rim = UIView()
    private let checkBadge = UIView()
    private let checkIcon = UIImageView()
    private let sheenLayer = FocusTilt.makeSheenLayer()
    private let tilt = FocusTilt()
    private var loadedURL: String?

    private static let focusScale: CGFloat = 1.08

    override init(frame: CGRect) {
        super.init(frame: frame)
        let s = Self.side
        let box = CGRect(origin: .zero, size: CGSize(width: s, height: s))

        disc.frame = box
        disc.layer.cornerRadius = s / 2
        disc.layer.shadowColor = UIColor.black.cgColor
        disc.layer.shadowOpacity = 0
        disc.layer.shadowRadius = 18
        disc.layer.shadowOffset = CGSize(width: 0, height: 10)
        disc.layer.shadowPath = UIBezierPath(ovalIn: box).cgPath

        picture.frame = box
        picture.clipsToBounds = true
        picture.contentMode = .scaleAspectFill
        picture.layer.cornerRadius = s / 2

        initial.frame = box
        initial.font = .systemFont(ofSize: s * 0.42, weight: .heavy)
        initial.textColor = .white
        initial.textAlignment = .center

        rim.frame = box
        rim.isUserInteractionEnabled = false
        rim.layer.cornerRadius = s / 2
        rim.layer.borderWidth = 2

        let badgeSize: CGFloat = 36
        checkBadge.frame = CGRect(x: s - badgeSize, y: s - badgeSize, width: badgeSize, height: badgeSize)
        checkBadge.backgroundColor = .white
        checkBadge.layer.cornerRadius = badgeSize / 2
        checkBadge.layer.shadowColor = UIColor.black.cgColor
        checkBadge.layer.shadowOpacity = 0.35
        checkBadge.layer.shadowRadius = 6
        checkBadge.layer.shadowOffset = CGSize(width: 0, height: 3)
        checkBadge.isUserInteractionEnabled = false
        checkBadge.isHidden = true

        checkIcon.frame = checkBadge.bounds
        checkIcon.contentMode = .center
        checkIcon.image = UISettings.symbol("checkmark", 17, .bold)?.withRenderingMode(.alwaysTemplate)
        checkIcon.tintColor = .black
        checkBadge.addSubview(checkIcon)

        contentView.addSubview(disc)
        for view in [picture, initial, rim] as [UIView] { disc.addSubview(view) }
        picture.layer.addSublayer(sheenLayer)
        FocusTilt.layoutSheen(sheenLayer, in: picture.bounds)
        disc.addSubview(checkBadge)
        style(animated: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        tilt.detach(from: self, reset: true)
        loadedURL = nil
        picture.image = nil
        picture.accessibilityIdentifier = nil
        checkBadge.isHidden = true
        disc.transform = .identity
        disc.layer.shadowOpacity = 0
        layer.zPosition = 0
    }

    func configure(colourHex: String, initial letter: String, chosen: Bool) {
        loadedURL = nil
        picture.backgroundColor = UIColor(Color(profileHex: colourHex))
        picture.image = nil
        picture.accessibilityIdentifier = nil
        initial.text = letter
        initial.isHidden = false
        checkBadge.isHidden = !chosen
        style(animated: false)
    }

    func configure(avatarURL: String, chosen: Bool) {
        initial.isHidden = true
        picture.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        if loadedURL != avatarURL {
            loadedURL = avatarURL
            UISettingsPicture.loadAvatar(avatarURL, into: picture)
        }
        checkBadge.isHidden = !chosen
        style(animated: false)
    }

    private func style(animated: Bool) {
        let focused = isFocused
        tilt.setActive(focused, on: self, target: contentView, sheen: sheenLayer, style: .card)
        let outlines = FixedFocusRing.outlines
        let change = {
            self.rim.layer.borderColor = UIColor.white.withAlphaComponent(focused && outlines == .high ? 0.75 : 0.30).cgColor
            self.rim.alpha = outlines == .off ? 0 : 1
            self.disc.layer.shadowOpacity = focused ? 0.45 : 0
        }
        let grow = {
            let scale = focused ? Self.focusScale : 1
            self.disc.transform = CGAffineTransform(scaleX: scale, y: scale)
        }
        guard animated else { change(); grow(); return }
        UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: change)
        FixedFocusMotion.run(duration: Motion.focusDuration, animations: grow) { _ in }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let saved = disc.transform
        disc.transform = .identity
        disc.frame = CGRect(origin: .zero, size: CGSize(width: Self.side, height: Self.side))
        disc.transform = saved
        for view in [picture, initial, rim] as [UIView] { view.frame = disc.bounds }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        guard context.nextFocusedView === self || context.previouslyFocusedView === self else { return }
        if context.nextFocusedView === self {
            layer.zPosition = 10
            superview?.bringSubviewToFront(self)
        } else {
            layer.zPosition = 0
        }
        style(animated: true)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .select }) {
            UIView.animate(withDuration: 0.1, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut]) {
                self.disc.transform = .identity
            }
        }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .select }) { settle() }
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .select }) { settle() }
        super.pressesCancelled(presses, with: event)
    }

    private func settle() {
        UIView.animate(withDuration: 0.1, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut]) {
            let scale = self.isFocused ? Self.focusScale : 1
            self.disc.transform = CGAffineTransform(scaleX: scale, y: scale)
        }
    }
}

/// A new profile's PIN: twice, then it's kept until Create.
private struct NewProfilePinFlow: View {
    let name: String
    let onDone: (String) -> Void
    let onCancel: () -> Void
    @State private var first: String?

    var body: some View {
        if let first {
            PinEntryView(title: "Enter it again", subtitle: name,
                         onSubmit: { value in
                             guard value == first else { return "The PINs didn't match." }
                             onDone(value)
                             return nil
                         },
                         onCancel: { self.first = nil })
                .id("again")
        } else {
            PinEntryView(title: "Choose a 4-digit PIN", subtitle: name,
                         onSubmit: { value in first = value; return nil },
                         onCancel: onCancel)
                .id("first")
        }
    }
}

/// A profile's avatar: the initials on a colour, or one of the avatars, in
/// one card under a preview that stays put (its top, in its colour) while
/// the grid scrolls inside, so a pick shows at once.
private final class UIProfileAvatarPage: UISettingsPage {
    private let profileID: Int
    private var preview: UISettingsHosted?
    private static let previewHeight: CGFloat = 156

    init(host: CardSettingsController, profileID: Int) {
        self.profileID = profileID
        super.init(host: host)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var title: String? { "Avatar" }
    override func setUp() { watch(env.profiles) }

    override func appeared() {
        let profiles = env.profiles
        Task { await profiles.warmAvatarCatalog() }
    }

    override func sections() -> [UISettingsSection] {
        let profiles = env.profiles
        guard let profile = profiles.profiles.first(where: { $0.id == profileID }) else { return [] }
        let header = env.wrap(ProfileEditHeader(profile: profile, notes: profiles.avatarName(for: profile),
                                                avatarSize: 100, topOnly: true)
            .frame(height: Self.previewHeight))
        if let preview { preview.set(header) } else {
            let view = UISettingsHosted(header)
            preview = view
            pin(view, height: Self.previewHeight)
        }
        // The initials on a colour, a group as the avatars' (picking one is
        // the initials on it), then every kind of avatar.
        let colours = ProfileStore.avatarColors.map { hex in
            UISettingsRow.Tile(id: "c." + hex, face: .colour(hex: hex, initial: profile.initial),
                               chosen: profile.avatarID == nil && profile.avatarColorHex.uppercased() == hex.uppercased()) {
                profiles.setColor(id: profile.id, hex: hex)
                profiles.setAvatar(id: profile.id, avatarID: nil)
            }
        }
        let kinds = AvatarChoices.groups(profiles.avatarCatalog).map { group in
            (name: group.name, tiles: group.items.map { item in
                UISettingsRow.Tile(id: "a." + item.id, face: .avatar(url: item.imageURL, name: item.displayName),
                                   chosen: profile.avatarID == item.id) {
                    profiles.setAvatar(id: profile.id, avatarID: item.id)
                }
            })
        }
        return [UISettingsSection(rows: [
            .tiles(.init(id: "pe.avatars", groups: [(name: "Colours", tiles: colours)] + kinds)),
        ])]
    }
}
