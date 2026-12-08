import Foundation

// MARK: - Themes and tags (what a title is about)

/// Cue's one list of themes, each one or more TMDB keywords (any of them):
/// the catalogue's rows about them (`CueRows.catalogue`), Discover's "about"
/// word (`discover`, its picks and words), Details' tags (`Tags`, themes
/// first). A new theme goes here, never into a screen. Keyword ids checked
/// against TMDB (2026-11-11, 2026-12-08).
enum Themes {
    enum Media: Sendable { case both, films, shows }

    struct Theme: Sendable {
        let id: String
        let name: String
        /// Its catalogue row's kind (rows of a kind kept apart); nil: no
        /// row of its own (Slice of Life: an anime row of its own).
        let group: String?
        /// TMDB keyword ids, "|" between: any of them.
        let keywords: String
        var media: Media = .both

        init(_ id: String, _ name: String, _ group: String?, _ keywords: String, media: Media = .both) {
            self.id = id; self.name = name; self.group = group; self.keywords = keywords; self.media = media
        }

        var keywordIDs: [Int] { keywords.split(separator: "|").compactMap { Int($0) } }
    }

    static let all: [Theme] = [
        Theme("isekai", "Isekai", "anime", "237451", media: .shows),
        Theme("shounen", "Shōnen Anime", "anime", "207826", media: .shows),
        Theme("seinen", "Seinen Anime", "anime", "195668", media: .shows),
        Theme("shoujo", "Shōjo Anime", "anime", "206437", media: .shows),
        Theme("mecha", "Mecha", "anime", "10046"),
        Theme("iyashikei", "Iyashikei: Gentle Anime", "anime", "291483", media: .shows),
        Theme("sliceoflife", "Slice of Life", nil, "9914"),
        Theme("timetravel", "Time Travel", "scifi.k", "4379"),
        Theme("heists", "Heists", "crime.k", "10051", media: .films),
        Theme("truestory", "Based on a True Story", "true", "9672"),
        Theme("books", "Based on a Book", "book", "818"),
        Theme("superheroes", "Superheroes", "superhero", "9715"),
        Theme("zombies", "Zombies", "horror.k", "12377"),
        Theme("vampires", "Vampires", "horror.k", "3133"),
        Theme("space", "Set in Space", "scifi.k", "9882"),
        Theme("aliens", "Aliens", "scifi.k", "9951"),
        Theme("dystopia", "Dystopian Futures", "scifi.k", "4565"),
        Theme("apocalypse", "After the Apocalypse", "scifi.k", "4458|359337|12332"),
        Theme("survival", "Survival Stories", "survival", "10349"),
        Theme("serialkillers", "Serial Killers", "crime.k", "10714"),
        Theme("spies", "Spies", "spy", "470|383851"),
        Theme("martialarts", "Martial Arts", "action.k", "779", media: .films),
        Theme("revenge", "Revenge", "action.k", "9748", media: .films),
        Theme("comingofage", "Coming of Age", "youth", "10683"),
        Theme("roadtrips", "Road Trips", "adventure.k", "7312", media: .films),
        Theme("twists", "Twist Endings", "thriller.k", "326438", media: .films),
        Theme("cyberpunk", "Cyberpunk", "scifi.k", "12190"),
        Theme("ai", "Artificial Intelligence", "scifi.k", "310"),
        Theme("robots", "Robots", "scifi.k", "14544"),
        Theme("dinosaurs", "Dinosaurs", "creature", "12616", media: .films),
        Theme("sharks", "Sharks", "creature", "15097", media: .films),
        Theme("monsters", "Monsters", "creature", "1299|11100|161791", media: .films),
        Theme("ghosts", "Ghost Stories", "horror.k", "162846"),
        Theme("haunted", "Haunted Houses", "horror.k", "3358", media: .films),
        Theme("witches", "Witches", "fantasy.k", "616"),
        Theme("magic", "Magic", "fantasy.k", "2343"),
        Theme("dragons", "Dragons", "fantasy.k", "12554"),
        Theme("pirates", "Pirates", "adventure.k", "12988"),
        Theme("samurai", "Samurai", "action.k", "1462"),
        Theme("gangsters", "Gangsters", "crime.k", "3149|10391", media: .films),
        Theme("organisedcrime", "Organised Crime", "crime.k", "10291|10391", media: .shows),
        Theme("courtroom", "Courtroom Dramas", "legal", "33519"),
        Theme("lawyers", "Legal Dramas", "legal", "10909", media: .shows),
        Theme("hospital", "Medical Dramas", "medical", "11612", media: .shows),
        Theme("cops", "Cops", "crime.k", "6149", media: .shows),
        Theme("detectives", "Detectives", "crime.k", "703"),
        Theme("sports", "Sports Stories", "sports", "333328"),
        Theme("boxing", "Boxing", "sports", "209476", media: .films),
        Theme("racing", "Racing", "sports", "830", media: .films),
        Theme("cooking", "Cooking", "food", "1918|18293", media: .shows),
        Theme("musicals", "Musicals", "music", "4344", media: .films),
        Theme("videogames", "Based on Video Games", "adaptation", "41645"),
        Theme("comics", "Based on Comics", "adaptation", "9717"),
        Theme("fairytales", "Fairy Tales", "fantasy.k", "3205", media: .films),
        Theme("mythology", "Myths & Legends", "fantasy.k", "2035"),
        Theme("rome", "Ancient Rome", "history.k", "5049"),
        Theme("ww2", "World War II", "war.k", "1956"),
        Theme("coldwar", "The Cold War", "war.k", "2106"),
        Theme("smalltowns", "Small Towns", "place", "1415"),
        Theme("conspiracies", "Conspiracies", "thriller.k", "10410"),
        Theme("cults", "Cults", "thriller.k", "6158"),
        Theme("hackers", "Hackers", "thriller.k", "2157"),
        Theme("prison", "Prison", "crime.k", "378"),
        Theme("disasters", "Disasters", "action.k", "10617", media: .films),
        Theme("foundfootage", "Found Footage", "horror.k", "163053", media: .films),
        Theme("slashers", "Slashers", "horror.k", "12339", media: .films),
        Theme("folkhorror", "Folk Horror", "horror.k", "209568", media: .films),
        Theme("supernatural", "Supernatural", "horror.k", "6152"),
        Theme("parallelworlds", "Parallel Worlds", "scifi.k", "33465|336874"),
        Theme("timeloops", "Time Loops", "scifi.k", "10854"),
        Theme("satire", "Satire", "comedy.k", "8201"),
        Theme("parodies", "Parodies", "comedy.k", "9755", media: .films),
        Theme("mockumentaries", "Mockumentaries", "comedy.k", "11800"),
        Theme("sitcoms", "Sitcoms", "comedy.k", "193171", media: .shows),
        Theme("darkcomedies", "Dark Comedies", "comedy.k", "10123"),
        Theme("workplace", "Workplace Comedies", "comedy.k", "210605", media: .shows),
        Theme("psychological", "Psychological Thrillers", "thriller.k", "12565"),
        Theme("political", "Political Thrillers", "thriller.k", "209817"),
        Theme("truecrime", "True Crime", "true", "33722"),
        Theme("biopics", "Biopics", "true", "5565", media: .films),
        Theme("nature", "The Natural World", "docs", "18330"),
        Theme("spaceoperas", "Space Operas", "scifi.k", "161176"),
        Theme("swordsorcery", "Sword & Sorcery", "fantasy.k", "234213"),
        Theme("assassins", "Assassins", "action.k", "782", media: .films),
        Theme("conartists", "Con Artists", "crime.k", "10453"),
        Theme("whodunits", "Whodunits", "mystery.k", "12570|207046"),
        Theme("perioddramas", "Period Dramas", "history.k", "15060"),
        Theme("neonoir", "Neo-Noir", "crime.k", "207268", media: .films),
        Theme("noir", "Film Noir", "classic", "9807", media: .films),
        Theme("cosmichorror", "Cosmic Horror", "horror.k", "215959", media: .films),
        Theme("werewolves", "Werewolves", "horror.k", "12564", media: .films),
        Theme("possession", "Possessions & Exorcisms", "horror.k", "2626|9712", media: .films),
        Theme("bodyhorror", "Body Horror", "horror.k", "283085", media: .films),
        Theme("vigilantes", "Vigilantes", "action.k", "7002"),
        Theme("cartels", "Cartels", "crime.k", "10175"),
        Theme("undercover", "Undercover", "crime.k", "1568"),
        Theme("deathgames", "Death Games", "thriller.k", "295702|285633|227620"),
        Theme("virtualworlds", "Virtual Worlds", "scifi.k", "4563"),
        Theme("invasions", "Alien Invasions", "scifi.k", "14909"),
        Theme("anthologies", "Anthologies", "format", "9706", media: .shows),
        Theme("friendship", "Friendship", "youth", "6054"),
        Theme("highschool", "High School", "youth", "6270"),
        Theme("families", "Family Stories", "drama.k", "10235"),
    ]

    /// Discover's "about" word: its themes in its order, each its word in
    /// the sentence ("about time travel").
    static let discover: [(id: String, word: String)] = [
        ("isekai", "isekai"),
        ("mecha", "mecha"),
        ("sliceoflife", "slice of life"),
        ("iyashikei", "gentle things"),
        ("timetravel", "time travel"),
        ("timeloops", "time loops"),
        ("parallelworlds", "parallel worlds"),
        ("space", "space"),
        ("dystopia", "dystopias"),
        ("apocalypse", "the apocalypse"),
        ("cyberpunk", "cyberpunk"),
        ("magic", "magic"),
        ("dragons", "dragons"),
        ("witches", "witches"),
        ("mythology", "myths & legends"),
        ("superheroes", "superheroes"),
        ("zombies", "zombies"),
        ("vampires", "vampires"),
        ("ghosts", "ghosts"),
        ("heists", "heists"),
        ("spies", "spies"),
        ("serialkillers", "serial killers"),
        ("revenge", "revenge"),
        ("samurai", "samurai"),
        ("martialarts", "martial arts"),
        ("comingofage", "growing up"),
        ("survival", "survival"),
        ("truestory", "true stories"),
        ("books", "books"),
        ("twists", "twist endings"),
    ]

    static func theme(_ id: String) -> Theme? { all.first { $0.id == id } }

    /// Every keyword some theme is about.
    static let keywordIDs: Set<Int> = Set(all.flatMap(\.keywordIDs))
}

/// Details' tags: TMDB's keywords, curated. Out: TMDB's mood words ("dark",
/// "thoughtful", "amused"), one of the title's genre chips said again
/// ("thriller" beside Thriller; "romance" stays where Romance isn't a
/// chip: it opens its titles), bookkeeping
/// ("sequel", "aftercreditsstinger"), a place's city beside the place
/// ("albuquerque, new mexico" by "new mexico"). Cue's themes first, then
/// TMDB's order; 16 at most (decided 2026-12-08: up to 33 before).
enum Tags {
    static let limit = 16

    /// TMDB's mood keywords (2023), found by name 2026-12-08.
    static let moods: Set<Int> = [
        2803, 4232, 10224, 33424, 164246, 191446, 192973, 193897, 194998, 197521,
        197582, 199524, 200234, 200918, 201864, 202371, 202621, 202760, 208156, 208327,
        209673, 209792, 210162, 210434, 211659, 225219, 230556, 230747, 232076, 235196,
        239797, 249136, 251667, 254167, 256330, 259094, 259376, 261264, 263959, 266753,
        267876, 269808, 270813, 276222, 276605, 281585, 281659, 288816, 292593, 293649,
        295282, 303310, 303942, 309974, 311315, 314730, 315053, 315323, 315460, 316832,
        319319, 319357, 319397, 319837, 319857, 320420, 321464, 323809, 324429, 324713,
        324886, 325761, 325762, 325763, 325765, 325766, 325767, 325769, 325770, 325771,
        325772, 325773, 325775, 325776, 325777, 325778, 325780, 325781, 325782, 325784,
        325786, 325787, 325789, 325790, 325791, 325795, 325797, 325798, 325799, 325804,
        325805, 325806, 325808, 325809, 325810, 325811, 325812, 325813, 325814, 325817,
        325818, 325819, 325820, 325822, 325823, 325824, 325825, 325828, 325830, 325832,
        325835, 325839, 325840, 325841, 325842, 325843, 325845, 325846, 325849, 325850,
        325851, 325853, 325855, 326774, 331952, 334465, 342828, 348133, 365424, 368612,
        369941, 374476, 377365, 385522,
    ]

    /// Bookkeeping: sequel, prequel, remake, reboot, spin off, the credits
    /// stingers, woman director, live action and animation, non-traditional
    /// casting, 3d, short film, anime, miniseries, directorial debut,
    /// independent film.
    static let bookkeeping: Set<Int> = [
        9663, 9675, 9714, 161184, 15285, 179431, 179430, 187056, 209220, 299608,
        314698, 263548, 210024, 11162, 354950, 281237,
    ]

    /// A genre's name and the tags that say it ("sci-fi" for Science
    /// Fiction).
    private static let sayings: [String: Set<String>] = [
        "science fiction": ["sci-fi", "scifi"], "history": ["historical"],
    ]

    /// `genres`: the title's genre chips' names.
    static func curated(_ keywords: [TMDBService.Keyword], genres: [String]) -> [TMDBService.Keyword] {
        let names = Set(keywords.map { $0.name.lowercased() })
        let genreNames = genres.reduce(into: Set<String>()) { out, genre in
            let name = genre.lowercased()
            out.insert(name)
            out.formUnion(sayings[name] ?? [])
        }
        let kept = keywords.filter { keyword in
            let name = keyword.name.lowercased()
            if moods.contains(keyword.id) || bookkeeping.contains(keyword.id) || genreNames.contains(name) {
                return false
            }
            // "albuquerque, new mexico" beside "new mexico".
            if let comma = name.range(of: ", ", options: .backwards),
               names.contains(String(name[comma.upperBound...])) { return false }
            return true
        }
        let themes = kept.filter { Themes.keywordIDs.contains($0.id) }
        let rest = kept.filter { !Themes.keywordIDs.contains($0.id) }
        return Array((themes + rest).prefix(limit))
    }
}
