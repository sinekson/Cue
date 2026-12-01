import SwiftUI
import Combine

/// For You: what Cue reads from your watching (the taste's columns, See
/// Everything), why Home's rows are there (See Everything, Rebuild Rows),
/// what's left out or rated (their pages).
final class ForYouSettingsPage: UISettingsPage {
    override var title: String? { "For You" }
    private var saved: CueRows.Saved?
    private var loaded = false
    private var rebuild = CueRows.rebuildRequested

    override func appeared() {
        Task { [weak self] in
            self?.saved = await CueRows.saved()
            self?.loaded = true
            self?.changed()
        }
    }

    /// From Your Watching (Your Taste, Your Ratings, Dropped:
    /// their pages), Home's Rows (Rebuild on top, each row: why, its page).
    /// Nothing full screen.
    override func sections() -> [UISettingsSection] {
        guard let saved else {
            return loaded ? [UISettingsSection(rows: [.note("Not built yet. Open Home and Cue builds its rows.")])] : []
        }
        var sections: [UISettingsSection] = []
        // Your Taste its own page (with the rest below it, its columns
        // never fit with what's to press: a page only read can't scroll).
        var left: [UISettingsRow] = [
            .link(.init(id: "taste", title: "Your Taste", description: "What Cue has learned from what you watch and save.",
                        value: saved.taste.isEmpty ? nil : saved.titles == 1 ? "1 title" : "\(saved.titles) titles") { [weak self] in
                guard let self else { return }
                self.host.open(UIYourTastePage(host: self.host, saved: saved))
            }),
        ]
        let ratings = TitleRatings.shared.shown()
        let dropped = saved.droppedTitles?.count ?? saved.dropped?.count ?? 0
        if !ratings.isEmpty {
            left.append(.link(.init(id: "why.ratings", title: "Your Ratings",
                                    description: "Not for Me is never in Cue's rows; earlier Likes still count.",
                                    value: "\(ratings.count)") { [weak self] in
                guard let self else { return }
                self.host.open(UIWhyRatingsPage(host: self.host))
            }))
        }
        if dropped > 0 {
            left.append(.link(.init(id: "why.dropped", title: "Dropped",
                                    description: "Stopped early and left: out of Cue's rows, not counted in your taste.",
                                    value: "\(dropped)") { [weak self] in
                guard let self else { return }
                self.host.open(UIWhyDroppedPage(host: self.host, saved: saved))
            }))
        }
        sections.append(UISettingsSection(label: "From Your Watching", rows: left))
        // Last: it's long.
        let whys = saved.why.filter { $0.tab == "home" }
        let built = DateFormatter.settingsWhen.string(from: saved.builtAt)
        let header: UISettingsRow = .actions(.init(
            id: "why.rebuild", title: whys.count == 1 ? "1 Row" : "\(whys.count) Rows",
            detail: rebuild ? "New rows when Home opens" : "Built \(built) from \(saved.titles == 1 ? "1 title" : "\(saved.titles) titles") of yours.",
            actions: [rebuild
                ? Self.undoAction("rebuild", spelled: true) { [weak self] in
                    CueRows.rebuildRequested = false
                    self?.rebuild = false
                    self?.changed()
                }
                : SettingsAction(title: "Rebuild", icon: "arrow.clockwise", key: "rebuild", spelled: true) { [weak self] in
                    CueRows.rebuildRequested = true
                    self?.rebuild = true
                    self?.changed()
                }]))
        let how: UISettingsRow = .note("Each spot on Home keeps its kind of row; what's in it changes every day. "
            + "About two in three picks follow your taste, the rest come from outside it, so there's always something new.")
        sections.append(UISettingsSection(label: "Home's Rows", rows: [header, how] + whys.enumerated().map { index, why in
            .link(.init(id: "why.row.\(index)", title: why.title, description: why.reason) { [weak self] in
                guard let self else { return }
                let row = saved.rows.first { $0.title == why.title && ($0.tabs?.contains("home") ?? true) }
                self.host.open(UIWhyRowPage(host: self.host, why: why, row: row))
            })
        }))
        return sections
    }
}

/// Your Taste, only to read and on one screen: what it's read from, then
/// its columns (each kind's top six, a line each for languages, countries,
/// decades).
private final class UIYourTastePage: UISettingsPage {
    private let saved: CueRows.Saved

    init(host: CardSettingsController, saved: CueRows.Saved) {
        self.saved = saved
        super.init(host: host)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var title: String? { "Your Taste" }

    override func sections() -> [UISettingsSection] {
        guard !saved.taste.isEmpty else {
            return [UISettingsSection(rows: [.note("Nothing read yet. Watch something and Cue learns your taste.")])]
        }
        let saved = saved
        return [UISettingsSection(rows: [
            .info(title: saved.titles == 1 ? "From 1 title" : "From \(saved.titles) titles",
                  value: "Watched, started or saved; newer ones count more"),
            .hosted(.init(id: "taste.grid", key: "\(saved.builtAt.timeIntervalSince1970)", readOnly: true) {
                AnyView(WhyTasteGrid(saved: saved))
            }),
        ])]
    }
}

/// A row of Home's, why it's there: how many titles and the reason on top
/// (what else went into it under that), then its titles, each with why
/// it's in the row, Open.
private final class UIWhyRowPage: UISettingsPage {
    private let why: CueRows.Why
    private let row: CueRows.Row?

    init(host: CardSettingsController, why: CueRows.Why, row: CueRows.Row?) {
        self.why = why
        self.row = row
        super.init(host: host)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var title: String? { why.title }

    override func sections() -> [UISettingsSection] {
        let items = row?.items ?? []
        var rows: [UISettingsRow] = [.actions(.init(
            id: "row.top", title: items.count == 1 ? "1 Title" : "\(items.count) Titles", detail: why.reason, actions: []))]
        if let notes = why.notes, !notes.isEmpty { rows.append(.note(notes.joined(separator: " "))) }
        let open = env.openTitle
        let ranked = row?.shape == .ranked
        rows += items.enumerated().map { index, item in
            .actions(.init(
                id: "row.\(item.id)", leading: .poster(item.poster),
                title: ranked ? "\(index + 1). \(item.name)" : item.name,
                detail: row?.whys?[item.id] ?? "",
                actions: open == nil ? [] : [SettingsAction(title: "Open", icon: "info.circle", key: "open") { open?(item) }]))
        }
        return [UISettingsSection(rows: rows)]
    }
}

/// Your ratings by rating, newest first: Open, Remove (undone in place,
/// gone as the page goes).
private final class UIWhyRatingsPage: UISettingsPage {
    /// What a rating does, under its count.
    private static func ratingDetail(_ rating: TitleRatings.Rating) -> String {
        switch rating {
        case .love: "Count twice in your taste, and seed Because You Watched."
        case .like: "Count one and a half times in your taste."
        case .notForMe: "Never in Cue's rows or the billboard."
        case .starter: ""
        }
    }

    private let ratings = TitleRatings.shared.shown()
    private var pending: Set<String> = [] { didSet { changed() } }

    override var title: String? { "Your Ratings" }

    override func disappeared() {
        if !pending.isEmpty { TitleRatings.shared.clear(Array(pending)) }
        pending = []
    }

    override func sections() -> [UISettingsSection] {
        let open = env.openTitle
        return TitleRatings.Rating.allCases.reversed().compactMap { rating in
            let entries = ratings.filter { $0.value.rating == rating }.sorted { $0.value.at > $1.value.at }
            guard !entries.isEmpty else { return nil }
            let keys = entries.map(\.key)
            let leftCount = keys.filter { !pending.contains($0) }.count
            let all = leftCount == 0
            let header: UISettingsRow = .actions(.init(
                id: "why.rating.all.\(rating.rawValue)", title: leftCount == 1 ? "1 Title" : "\(leftCount) Titles",
                detail: Self.ratingDetail(rating), actions: [all
                    ? Self.undoAction("all", spelled: true, title: "Undo All") { [weak self] in self?.pending.subtract(keys) }
                    : SettingsAction(title: "Remove All", icon: "trash", danger: true, key: "all", spelled: true) { [weak self] in
                        self?.pending.formUnion(keys)
                    }]))
            return UISettingsSection(label: rating.name, rows: [header] + entries.map { id, entry in
                let gone = pending.contains(id)
                return .actions(.init(
                    id: "why.rating.\(id)", title: entry.name,
                    detail: gone ? "Removed" : "Rated " + DateFormatter.settingsWhen.string(from: entry.at),
                    dimmed: gone,
                    actions: [
                        SettingsAction(title: "Open", icon: "info.circle", key: "open") {
                            open?(MetaItem(id: id, type: entry.type, name: entry.name))
                        },
                        gone
                            ? SettingsAction(title: "Undo", icon: "arrow.uturn.backward", key: "remove") { [weak self] in self?.pending.remove(id) }
                            : SettingsAction(title: "Remove", icon: "trash", danger: true, key: "remove") { [weak self] in self?.pending.insert(id) },
                    ]))
            })
        }
    }
}

/// Dropped: each with how far you got; Open (watching on is what changes it).
private final class UIWhyDroppedPage: UISettingsPage {
    private let saved: CueRows.Saved

    init(host: CardSettingsController, saved: CueRows.Saved) {
        self.saved = saved
        super.init(host: host)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var title: String? { "Dropped" }

    override func sections() -> [UISettingsSection] {
        guard let titles = saved.droppedTitles else {
            return [UISettingsSection(rows: [.note("Rebuild Rows to see these titles here.")])]
        }
        let open = env.openTitle
        let header: UISettingsRow = .actions(.init(
            id: "why.dropped.all", title: "\(titles.count) Dropped",
            detail: "Stopped early and left: out of Cue's rows until you watch on.", actions: []))
        return [UISettingsSection(rows: [header] + titles.map { title in
            .actions(.init(id: "why.dropped.\(title.id)", title: title.name, detail: title.note ?? "",
                           actions: [SettingsAction(title: "Open", icon: "info.circle", key: "open") {
                               open?(MetaItem(id: title.id, type: title.type, name: title.name))
                           }]))
        })]
    }
}
