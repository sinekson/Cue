import Foundation

/// Cue's genres: one list for films and shows, read the same everywhere
/// (a title's traits, the facts line, the taste, Discover, Details' chips).
///
/// TMDB numbers genres per side, lumps a few for shows ("Sci-Fi &
/// Fantasy", "War & Politics") and has none for others (Romance). Cue's id
/// for a genre is the films' where films have it (a show's Romance is
/// 10749 as a film's), a show-only one keeps TMDB's (Reality, Talk). An
/// anime's genres are AniList's (`anime`, `AnimeGenres`: curated, nothing
/// lumped). Another show's part of a lumped genre is read from its
/// keywords; where they aren't known (a list's titles), or say neither
/// part, TMDB's lumped genre stays (`lumped`). Genres TMDB lacks for shows
/// (Romance, Horror, Thriller, History) are never read from keywords
/// (decided 2026-12-08: the rules for them fixed one title and broke
/// another); keywords only ask TMDB for them (Discover, the rows).
enum Genres {
    /// How shows find a genre on TMDB.
    enum OnShows {
        /// TMDB's own show genre.
        case own(Int)
        /// The part of a lumped show genre with one of these keywords;
        /// `whole`: Discover asks for all of the lumped genre (most of it
        /// is this part: Action & Adventure's neither are mostly action).
        case within(Int, keywords: String, whole: Bool = false)
        /// Asked for by keywords (TMDB has no such show genre), never read
        /// into a show's genres; `unless`: not a show in those genres
        /// (History: no period-set fantasy; Romance: TMDB's "romance"
        /// keyword is any love story, Better Call Saul's too).
        case keywords(String, unless: [Int] = [])
        /// Not for shows.
        case none
    }

    struct Genre {
        let id: Int
        let name: String
        let shows: OnShows
        /// A film genre too (false: shows only).
        var films = true
    }

    /// A show's fantasy in TMDB's Sci-Fi & Fantasy: magic, dragons,
    /// witches, myths, fairy tales, isekai, "fantasy" and its worlds,
    /// demons, sorcery, vampires, werewolves, mermaids, angels, devils,
    /// creatures, elves, fairies, curses. Checked 2026-12-08 against its
    /// sixty best-known shows: with the sci-fi list, 49 one clear side, 4
    /// both (Loki, Attack on Titan), 7 neither (horror, mostly).
    static let fantasyKeywords =
        "2343|12554|616|2035|3205|237451|177895|293198|170362|15001|5147|3133|12564|5938|290|14999|68646|603|2710|10541"
    /// Its sci-fi: "science fiction", aliens, time travel, space and its
    /// travel and operas, dystopias, AI, androids, robots, cyborgs,
    /// cyberpunk, post-apocalyptic futures, time machines, spacecraft, the
    /// future, mad scientists, genetic engineering, virtual reality, mecha,
    /// superheroes (TMDB's films put them in sci-fi), alternate timelines,
    /// multiverses, parallel worlds, alien technology.
    static let sciFiKeywords =
        "281358|9951|4379|9882|3801|161176|4565|310|803|14544|679|12190|4458|5455|1612|2964|10125|163561|4563|10046|9715|186760|336874|33465|1603"

    /// Romance, romcom, love triangle, first love… (not "love", "shoujo"
    /// or "harem", which say less).
    static let romanceKeywords = "9840|9799|128|157303|10048|3691|269719|239884|188237|212760|289844|280003|18425"

    /// Checked against TMDB's shows (2026-12-08: each list's best-known
    /// forty read through, and well-known shows of the genre): "horror",
    /// "supernatural horror", its anthologies and kinds.
    static let horrorKeywords = "315058|256183|250593|295907|12339|209568|215959|283085|325319|313454"
    /// "thriller", psychological, spy, crime, political, conspiracy,
    /// action, legal, paranoid, erotic.
    static let thrillerKeywords = "316362|12565|217282|355372|209817|298530|302132|254459|226769|207767"
    /// "historical drama", "historical", "historical epic", "british
    /// history" (not "historical fiction" or "history": fantasy K-dramas,
    /// Doctor Who, documentaries).
    static let historyKeywords = "192772|15126|278700|159862"

    /// A show's action in TMDB's Action & Adventure: "action", fights,
    /// martial arts and kung fu, battles, combat, tournaments, shootouts,
    /// gunfights, explosions, car chases, assassins, mercenaries, special
    /// forces, sword fights, heists, bounty hunters, vigilantes,
    /// superheroes and super powers. Checked 2026-12-08 against its eighty
    /// best-known shows: 38 action, 1 adventure, 14 both, 27 neither
    /// (TMDB tags adventure little).
    static let actionKeywords =
        "322496|10950|14601|12371|782|3070|15218|9725|779|14955|1721|14643|18543|12380|9715|10051|382327|188955|219404|780|801|7002|3436|155030|33637|235578"
    /// Its adventure: "adventure", quests, journeys, exploration, treasure
    /// hunts and treasure, pirates, expeditions, voyages, adventurers,
    /// sword and sorcery, swashbucklers, road trips.
    static let adventureKeywords = "322942|207372|189092|4759|6956|12988|1963|181240|175428|234213|157186|1454|188280|7312"

    static let all: [Genre] = [
        Genre(id: 28, name: "Action", shows: .within(10759, keywords: actionKeywords, whole: true)),
        Genre(id: 12, name: "Adventure", shows: .within(10759, keywords: adventureKeywords)),
        Genre(id: 16, name: "Animation", shows: .own(16)),
        Genre(id: 35, name: "Comedy", shows: .own(35)),
        Genre(id: 80, name: "Crime", shows: .own(80)),
        Genre(id: 99, name: "Documentary", shows: .own(99)),
        Genre(id: 18, name: "Drama", shows: .own(18)),
        Genre(id: 10751, name: "Family", shows: .own(10751)),
        Genre(id: 14, name: "Fantasy", shows: .within(10765, keywords: fantasyKeywords)),
        Genre(id: 36, name: "History", shows: .keywords(historyKeywords, unless: [10765])),
        Genre(id: 27, name: "Horror", shows: .keywords(horrorKeywords)),
        Genre(id: 10402, name: "Music", shows: .none),
        Genre(id: 9648, name: "Mystery", shows: .own(9648)),
        Genre(id: 10749, name: "Romance", shows: .keywords(romanceKeywords, unless: [80])),
        Genre(id: 878, name: "Science Fiction", shows: .within(10765, keywords: sciFiKeywords)),
        Genre(id: 10770, name: "TV Movie", shows: .none),
        Genre(id: 53, name: "Thriller", shows: .keywords(thrillerKeywords)),
        Genre(id: 10752, name: "War", shows: .own(10768)),
        Genre(id: 37, name: "Western", shows: .own(37)),
        Genre(id: 10762, name: "Kids", shows: .own(10762), films: false),
        Genre(id: 10763, name: "News", shows: .own(10763), films: false),
        Genre(id: 10764, name: "Reality", shows: .own(10764), films: false),
        Genre(id: 10766, name: "Soap", shows: .own(10766), films: false),
        Genre(id: 10767, name: "Talk", shows: .own(10767), films: false),
    ]

    /// TMDB's show genres standing for two of Cue's, kept where a show's
    /// keywords can't tell which: in the taste as both, never shown
    /// (`shown`).
    static let lumped: [Int: (name: String, ids: [Int])] = [
        10759: ("Action & Adventure", [28, 12]),
        10765: ("Sci-Fi & Fantasy", [878, 14]),
    ]

    private static let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

    static func genre(_ id: Int) -> Genre? { byID[id] }
    static func genre(named name: String) -> Genre? { all.first { $0.name == name } }

    /// A genre's name: Cue's, else a lumped one's ("Sci-Fi & Fantasy").
    static func name(_ id: Int) -> String? { byID[id]?.name ?? lumped[id]?.name }

    /// The genres a lumped one stands for (both); one of Cue's, itself.
    static func parts(_ id: Int) -> [Int] { lumped[id]?.ids ?? [id] }

    private static func ids(_ list: String) -> Set<Int> {
        Set(list.split(separator: "|").compactMap { Int($0) })
    }

    /// AniList's genres as Cue's (the rest, Slice of Life, Mecha, Sports,
    /// Supernatural…, aren't genres here: Discover's themes say some).
    static let aniList: [String: Int] = [
        "Action": 28, "Adventure": 12, "Comedy": 35, "Drama": 18, "Fantasy": 14, "Horror": 27,
        "Mystery": 9648, "Romance": 10749, "Sci-Fi": 878, "Thriller": 53,
    ]

    /// An anime's genres: Animation, then AniList's in TMDB's order where
    /// TMDB has them (a lumped one: its parts AniList has), then AniList's
    /// others. AniList decides which, TMDB what comes first.
    static func anime(_ tmdb: [Int], _ anilist: [String]) -> [Int] {
        let theirs = anilist.compactMap { aniList[$0] }
        var out = [16]
        for id in tmdb {
            for part in parts(id) where theirs.contains(part) && !out.contains(part) { out.append(part) }
        }
        for id in theirs where !out.contains(id) { out.append(id) }
        return out
    }

    /// TMDB's genres for a title as Cue's: an anime's AniList's (`anime`:
    /// given, else TMDB's as any other's); a film's as they are; a show's
    /// mapped onto Cue's ids, the lumped ones split by its keywords when
    /// known (nil: a list's title, none known). The same answer whether
    /// TMDB's or Cue's ids go in.
    static func cue(_ tmdb: [Int], isMovie: Bool, keywords: [Int]?, anime: [String]? = nil) -> [Int] {
        if let anime, anime.contains(where: { aniList[$0] != nil }) { return self.anime(tmdb, anime) }
        guard !isMovie else { return tmdb }
        let known = keywords.map(Set.init)
        var out: [Int] = []
        func add(_ id: Int) { if !out.contains(id) { out.append(id) } }
        for id in tmdb {
            let owners = all.filter { if case .own(id) = $0.shows { return true } else { return false } }
            if owners.count == 1 { add(owners[0].id); continue }
            // A lumped one: each part whose keywords it has; none, it stays.
            let parts = all.filter { genre in
                if case .within(id, _, _) = genre.shows { return true } else { return false }
            }
            guard !parts.isEmpty, let known else { add(id); continue }
            let found = parts.filter { genre in
                if case let .within(_, list, _) = genre.shows { return !ids(list).isDisjoint(with: known) }
                return false
            }
            if found.isEmpty { add(id) } else { found.forEach { add($0.id) } }
        }
        return out
    }

    /// Cue's genres as shown: never a double one. A lumped genre left
    /// unsplit goes where the title has another genre (FROM: Mystery,
    /// Horror, Drama, not Sci-Fi & Fantasy); alone, its first part
    /// (Action & Adventure: Action).
    static func shown(_ ids: [Int]) -> [Int] {
        let plain = ids.filter { lumped[$0] == nil }
        if !plain.isEmpty { return plain }
        return ids.compactMap { lumped[$0]?.ids.first }.reduce(into: []) { out, id in
            if !out.contains(id) { out.append(id) }
        }
    }

    /// Their names, Cue's way, as shown (nil for none).
    static func names(_ tmdb: [Int]?, isMovie: Bool, keywords: [Int]? = nil) -> [String]? {
        let names = shown(cue(tmdb ?? [], isMovie: isMovie, keywords: keywords)).compactMap(name)
        return names.isEmpty ? nil : names
    }

    /// A discover query for the genre on one side: `with_genres` and
    /// keywords as conditions (`,`: and; a list's own `|`: any). False: the
    /// side has no such genre.
    static func query(_ genre: Genre, isMovie: Bool, _ query: inout [String: String]) -> Bool {
        if isMovie {
            guard genre.films else { return false }
            add(String(genre.id), to: "with_genres", &query)
            return true
        }
        switch genre.shows {
        case let .own(id):
            add(String(id), to: "with_genres", &query)
        case let .within(id, list, whole):
            add(String(id), to: "with_genres", &query)
            if !whole { add(list, to: "with_keywords", &query) }
        case let .keywords(list, unless):
            add(list, to: "with_keywords", &query)
            if !unless.isEmpty { add(unless.map(String.init).joined(separator: ","), to: "without_genres", &query) }
        case .none:
            return false
        }
        return true
    }

    /// One more condition on a discover parameter (`,`: and).
    static func add(_ value: String, to key: String, _ query: inout [String: String]) {
        let parts = (query[key].map { [$0] } ?? []) + [value]
        query[key] = parts.joined(separator: ",")
    }
}
