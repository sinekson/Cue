import SwiftUI

/// The subtitles' Style menu, one for the player (Subtitles → Style) and
/// Settings (Playback → Style, over a still: `SubtitleStyleScreen`): every
/// style to pick, then Manage Styles, a page of the same menu: Style (‹ any
/// style ›, its values and name loaded), Name, a sample, the look's values
/// in their groups (Left and Right, held runs on), then Update, Save as New
/// and Delete, always there, greyed where they don't apply (yours to update
/// or delete; Save as New under three). Nothing is kept but by those; the
/// lines on screen show the values as they change (`SubtitleStyles.preview`).
/// A delete waits, undoable in place, until the page is left.
@MainActor
final class SubtitleStyleMenu {
    /// The lines on screen to draw again: a pick, a value changed.
    var restyled: () -> Void = {}
    /// Manage Styles opened or left: the screen draws the sample where the
    /// lines sit, the film's own out of its way.
    var managing: (Bool) -> Void = { _ in }
    /// The panel showing it, drawn again when a typed name lands.
    weak var panel: MenuPanel?
    /// The tvOS keyboard, attached to the screen's view.
    let keyboard = UISettingsKeyboard()

    /// The track on and whether its file's own styling is used (the
    /// player's; none in Settings, where there's no track).
    struct FileStyling {
        enum Kind { case ass, text, picture }
        let kind: Kind
        let on: Bool
        let set: (Bool) -> Void
    }
    var fileStyling: () -> FileStyling? = { nil }

    private struct Draft {
        var id: String
        var look: SubtitleLook
        var name: String
        var sample = 0
    }
    private var draft: Draft?
    /// Deleted on the page, kept until it's left.
    private var deleted: Set<String> = []
    private var styles: SubtitleStyles { .shared }

    static let samples: [(String, [SubtitleText.Run])] = [
        ("Two Lines", SubtitleLayer.sampleLines),
        ("One Line", [.init(text: "Where were you last night?", italic: false)]),
        ("Long Line", [.init(text: "I told you we'd never make it across the border before nightfall, and you didn't listen.", italic: false)]),
        ("Italic", [.init(text: "Previously, on the show…", italic: true)]),
        ("Dashes", [.init(text: "- Did you hear that?\n- Hear what?", italic: false)]),
    ]

    /// The sample's lines: Manage Styles' choice, else the two lines.
    var sample: [SubtitleText.Run] { Self.samples[draft?.sample ?? 0].1 }

    // MARK: The list

    func list() -> MenuPanel.Menu {
        leave()
        let current = styles.current.id
        var rows: [MenuPanel.Row] = []
        // First, how much the file says: ASS all of it, dialogue too
        // (libass); SRT and WebVTT their colours and bold. Remembered per
        // show and who made the subtitles (`PlaybackMemory.fileStyling`).
        if let file = fileStyling() {
            let detail = switch file.kind {
            case .ass: file.on ? "Its fonts, colours and places, dialogue too." : "Signs as drawn, dialogue in your style."
            case .text: "Its colours and bold, over your style."
            case .picture: "Pictures are always as drawn."
            }
            rows.append(MenuPanel.Row(title: "File's Styling", detail: detail, stays: true,
                                      value: file.kind == .picture ? nil : file.on ? "On" : "Off",
                                      enabled: file.kind != .picture) { [weak self] in
                file.set(!file.on)
                self?.restyled()
            })
        }
        rows += styles.all.enumerated().map { index, style in
            MenuPanel.Row(title: style.name, active: style.id == current, separated: index == 0 && !rows.isEmpty,
                          stays: true) { [weak self] in
                self?.styles.use(style.id)
                self?.restyled()
            }
        }
        rows.append(MenuPanel.Row(title: "Manage Styles", icon: "slider.horizontal.3", separated: true,
                                  page: { [unowned self] in manage() }))
        return MenuPanel.Menu(title: "Style", rows: rows)
    }

    /// Manage Styles left (Back to the list, the menu closed): the deletes
    /// done, the lines back to the style in use.
    func leave() {
        guard draft != nil else { return }
        draft = nil
        for id in deleted { styles.delete(id) }
        deleted = []
        styles.preview = nil
        managing(false)
        restyled()
    }

    // MARK: Manage Styles

    private func manage() -> MenuPanel.Menu {
        if draft == nil {
            let current = styles.current
            draft = Draft(id: current.id, look: current.look, name: current.name)
            managing(true)
        }
        guard let draft else { return MenuPanel.Menu(rows: []) }
        styles.preview = draft.look
        restyled()

        let kept = styles.style(draft.id)
        let own = styles.isOwn(draft.id)
        let gone = deleted.contains(draft.id)
        let changed = kept.map { $0.look != draft.look || $0.name != draft.name } ?? false
        let room = styles.yours.count - deleted.count < SubtitleStyles.limit
        let file = fileStyling()
        let unused = file?.kind == .ass && file?.on == true

        var rows: [MenuPanel.Row] = [
            MenuPanel.Row(title: "Style", detail: unused ? "Not used by this track: the file's styling is on." : nil,
                          value: (kept?.name ?? draft.name) + (gone ? ", deleted" : changed ? ", changed" : ""),
                          step: { [weak self] in self?.loadStyle($0) }),
            MenuPanel.Row(title: "Name", stays: true, value: draft.name, enabled: own && !gone) { [weak self] in self?.askName() },
            MenuPanel.Row(title: "Sample", value: Self.samples[draft.sample].0, step: { [weak self] d in
                guard let self, var draft = self.draft else { return }
                draft.sample = (draft.sample + d + Self.samples.count) % Self.samples.count
                self.draft = draft
            }),
        ]
        for group in Self.groups {
            for (index, value) in group.rows.enumerated() {
                rows.append(MenuPanel.Row(title: value.name, separated: index == 0, header: index == 0 ? group.name : nil,
                                          value: value.value(draft.look), swatch: value.swatch?(draft.look),
                                          step: { [weak self] d in
                                              guard let self, self.draft != nil else { return }
                                              value.step(&self.draft!.look, d)
                                          },
                                          enabled: !gone))
            }
        }
        rows.append(MenuPanel.Row(title: own ? "Update \(kept?.name ?? draft.name)" : "Update", separated: true, stays: true,
                                  enabled: own && !gone && changed) { [weak self] in self?.update() })
        rows.append(MenuPanel.Row(title: "Save as New",
                                  detail: room ? nil : "\(SubtitleStyles.limit) of \(SubtitleStyles.limit) styles. Delete one to save a new one.",
                                  stays: true, enabled: room && !gone) { [weak self] in self?.saveNew() })
        rows.append(MenuPanel.Row(title: gone ? "Undo Delete" : "Delete", destructive: own && !gone, stays: true,
                                  enabled: own) { [weak self] in self?.toggleDelete() })
        var sizingRows: [MenuPanel.Row] = [
            MenuPanel.Row(title: "Colour", value: "Soft White", swatch: .white, step: { _ in }),
            MenuPanel.Row(title: "Letter Spacing", value: "-1.9 pt", step: { _ in }),
            MenuPanel.Row(title: "Line Spacing", value: "-10 pt", step: { _ in }),
            MenuPanel.Row(title: "Outline Width", value: "3.75 pt", step: { _ in }),
            MenuPanel.Row(title: "Height", value: "400 pt", step: { _ in }),
        ]
        for style in styles.all {
            sizingRows.append(MenuPanel.Row(title: "Style", value: style.name + ", changed", step: { _ in }))
            sizingRows.append(MenuPanel.Row(title: "Style", value: style.name + ", deleted", step: { _ in }))
            sizingRows.append(MenuPanel.Row(title: "Update \(style.name)"))
        }
        for (label, _) in Self.samples {
            sizingRows.append(MenuPanel.Row(title: "Sample", value: label, step: { _ in }))
        }
        return MenuPanel.Menu(title: "Manage Styles", rows: rows, checks: false, sizingRows: sizingRows)
    }

    /// Another style's values and name, any time.
    private func loadStyle(_ d: Int) {
        guard let draft else { return }
        let all = styles.all
        let i = all.firstIndex { $0.id == draft.id } ?? 0
        let next = all[(i + d + all.count) % all.count]
        self.draft = Draft(id: next.id, look: next.look, name: next.name, sample: draft.sample)
    }

    private func askName() {
        guard let draft else { return }
        keyboard.ask(text: draft.name, placeholder: "Name") { [weak self] text in
            guard let self, let name = SubtitleStyles.trimmed(text) else { return }
            self.draft?.name = name
            self.panel?.refresh()
        }
    }

    /// Yours, with these values and name; the Cue style it came from kept.
    private func update() {
        guard let draft else { return }
        styles.update(draft.id, draft.look, name: draft.name, from: nil)
        restyled()
    }

    /// A new one of yours with these values, named first; now in use.
    private func saveNew() {
        guard let draft else { return }
        let from = styles.style(draft.id).map { $0.from ?? $0.name }
        keyboard.ask(text: styles.nextName, placeholder: "Name") { [weak self] text in
            guard let self else { return }
            // Room made by a delete on the page counts now.
            for id in self.deleted { self.styles.delete(id) }
            self.deleted = []
            guard let style = self.styles.add(name: text, look: draft.look, from: from) else { return }
            self.draft = Draft(id: style.id, look: style.look, name: style.name, sample: draft.sample)
            self.restyled()
            self.panel?.refresh()
        }
    }

    private func toggleDelete() {
        guard let id = draft?.id else { return }
        if deleted.contains(id) { deleted.remove(id) } else { deleted.insert(id) }
    }

    // MARK: The values

    private struct Value {
        let name: String
        let value: (SubtitleLook) -> String
        var swatch: ((SubtitleLook) -> UIColor)? = nil
        /// One step either way (-1, +1).
        let step: (inout SubtitleLook, Int) -> Void
    }

    /// The look's values by what they change, each group under its name.
    private static let groups: [(name: String, rows: [Value])] = {
        func number(_ name: String, _ path: WritableKeyPath<SubtitleLook, CGFloat>, by step: CGFloat,
                    in range: ClosedRange<CGFloat>, unit: String = " pt") -> Value {
            Value(name: name, value: { look in
                let v = look[keyPath: path]
                return (v.rounded() == v ? String(format: "%.0f", v) : String(format: "%g", v)) + unit
            }, step: { look, d in
                let raw = look[keyPath: path] + step * CGFloat(d)
                let snapped = ((raw / step).rounded() * step * 1000).rounded() / 1000
                let clamped = min(range.upperBound, max(range.lowerBound, snapped))
                look[keyPath: path] = clamped == 0 ? 0 : clamped
            })
        }
        func whole(_ name: String, _ path: WritableKeyPath<SubtitleLook, Int>, by step: Int,
                   in range: ClosedRange<Int>, unit: String = "") -> Value {
            Value(name: name, value: { "\($0[keyPath: path])\(unit)" },
                  step: { look, d in look[keyPath: path] = min(range.upperBound, max(range.lowerBound, look[keyPath: path] + step * d)) })
        }
        let colour = Value(name: "Colour", value: { $0.colour?.name ?? "RGB \($0.red) \($0.green) \($0.blue)" },
                           swatch: { $0.color }, step: { look, d in
            let colours = SubtitleLook.colours
            let i = colours.firstIndex { $0.name == look.colour?.name } ?? (d > 0 ? -1 : 0)
            let next = colours[(i + d + colours.count) % colours.count]
            (look.red, look.green, look.blue) = (next.red, next.green, next.blue)
        })
        return [
            ("Text", [
                number("Size", \.size, by: 1, in: 32...64),
                whole("Weight", \.weight, by: 100, in: 100...900),
                colour,
                number("Letter Spacing", \.tracking, by: 0.1, in: -2...4),
                number("Line Spacing", \.lineSpacing, by: 1, in: -10...40),
            ]),
            ("Outline", [
                number("Width", \.outline, by: 0.25, in: 0...4),
                whole("Opacity", \.outlineOpacity, by: 5, in: 0...100, unit: " %"),
            ]),
            ("Shadow", [
                whole("Opacity", \.shadowOpacity, by: 5, in: 0...100, unit: " %"),
                number("Blur", \.shadowBlur, by: 1, in: 0...12),
            ]),
            ("Bar", [whole("Opacity", \.bar, by: 5, in: 0...100, unit: " %")]),
            ("Position", [number("Height", \.bottom, by: 5, in: 20...400)]),
        ]
    }()
}

/// Settings → Playback → Style: the Style menu where the player has it, on
/// an episode's still (Continue Watching's, then Home's titles' backdrops:
/// the stills alone were one or none; Play/Pause another), the sample at
/// the lines' real size and place. Back steps back a page, then leaves.
@MainActor
final class SubtitleStyleScreen: UIViewController {
    private let picture = UIImageView()
    private let line = SubtitleText()
    private let panel: MenuPanel = {
        let menu = MenuPanel()
        menu.minWidth = 400
        menu.maxWidth = 620
        return menu
    }()
    private let menu = SubtitleStyleMenu()
    private var stills: [String] = []
    private var still = 0
    /// Home's titles not yet asked for their backdrop.
    private var backdrops: [MetaItem] = []
    private var fetching = false
    private let onClose: () -> Void

    init(onClose: @escaping () -> Void = {}) {
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black
        picture.frame = view.bounds
        picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        picture.contentMode = .scaleAspectFill
        picture.clipsToBounds = true
        view.addSubview(picture)
        view.addSubview(line)
        view.addSubview(panel)
        menu.panel = panel
        menu.keyboard.attach(to: view)
        menu.restyled = { [weak self] in self?.drawLine() }
        panel.picked = {}
        panel.load { [unowned self] in menu.list() }

        stills = Array(Set(EpisodePictures.shared.stills.values.filter { !$0.isEmpty })).shuffled()
        if stills.isEmpty, let backdrop = BackgroundStore.shared.shown?.url { stills = [backdrop] }
        showStill()
        backdrops = BackgroundPicks.shared.pool.shuffled()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Where the player's opens: out of its bottom right corner, over its buttons.
        panel.layer.anchorPoint = CGPoint(x: 1, y: 1)
        panel.center = CGPoint(x: view.bounds.width - 80,
                               y: view.bounds.height - PlayerPrompt.bottom - PlayerButton.size - 24)
        drawLine()
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [panel] }

    /// The sample as the player draws its lines at rest.
    private func drawLine() {
        let width = view.bounds.width * CGFloat(SubtitleStyles.shared.look.width) / 100
        if !line.show(menu.sample, within: width) { line.render(within: width) }
        let size = line.fitted
        line.frame = CGRect(x: (view.bounds.width - size.width) / 2,
                            y: view.bounds.height - SubtitleStyles.shared.look.bottom - size.height,
                            width: size.width, height: size.height)
    }

    /// The next picture: the stills, then a Home title's backdrop, fetched
    /// as it's asked for; round again when there are no more.
    private func nextPicture() {
        if still + 1 < stills.count {
            still += 1
            showStill()
            return
        }
        guard !fetching else { return }
        fetching = true
        Task {
            defer { fetching = false }
            while let item = backdrops.popLast() {
                guard let url = await TMDBService.backdrop(id: item.id, type: item.type), !stills.contains(url) else { continue }
                stills.append(url)
                still = stills.count - 1
                showStill()
                return
            }
            guard stills.count > 1 else { return }
            still = 0
            showStill()
        }
    }

    private func showStill() {
        guard stills.indices.contains(still) else { return }
        UISettingsPicture.load(stills[still], size: view.bounds.width, into: picture)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        switch presses.first?.remote {
        case .menu:
            guard !panel.back() else { return }
            menu.leave()
            dismiss(animated: true) { [onClose] in onClose() }
        case .playPause:
            nextPicture()
        default:
            super.pressesBegan(presses, with: event)
        }
    }
}
