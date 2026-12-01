import AetherEngine
import SwiftAssRenderer
import SwiftUI
import UIKit

/// An ASS track, sorted: dialogue goes to `SubtitleText`, in Cue's one style;
/// whatever depends on its place or motion (signs, karaoke) stays as its authors
/// drew it, through libass, in a layer of its own.
final class AssTrack {
    private struct Key: Hashable {
        let id: Int
        let start: Double
    }

    private struct Line {
        let runs: [SubtitleText.Run]
        let top: Bool
    }

    private struct Style {
        var italic = false
        var top = false
    }

    /// In an override block: placed, moved, clipped, turned, sheared, drawn, animated or karaoke.
    private static let signTags = "\\{[^}]*\\\\(pos|move|org|i?clip|fr[xyz]?-?[0-9.]|fa[xy]|t\\(|p[1-9]|k[fo]?[0-9]|K[0-9])[^}]*\\}"
    /// A style's name, for signs and songs that need no tag.
    private static let signStyles = ["sign", "song", "kara", "lyric", "romaji", "typeset", "title", "opening", "ending"]

    let trackID: Int
    private let builder: ASSScriptBuilder
    private let styles: [String: Style]
    private let fonts: [FontAttachment]
    private let host: UIView
    private let time: () -> Double
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("cue-ass-fonts", isDirectory: true)
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var lines: [Key: [Line]] = [:]
    private var renderer: AssSubtitlesRenderer?
    private let picture = UIImageView()
    private var link: CADisplayLink?
    private var starting = false
    private var stopped = false
    private var dirty = false
    private var busy = false

    init(trackID: Int, header: String, fonts: [FontAttachment], host: UIView, time: @escaping () -> Double) {
        self.trackID = trackID
        self.fonts = fonts
        self.host = host
        self.time = time
        builder = ASSScriptBuilder(header: header)
        styles = Self.styles(in: header)
    }

    func stop() {
        stopped = true
        link?.invalidate()
        link = nil
        renderer = nil
        picture.removeFromSuperview()
        let folder = folder
        DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: folder) }
    }

    /// What's dialogue right now, at the bottom and at the top. Signs among
    /// new cues go to libass on the way.
    func dialogue(in cues: [SubtitleCue], at time: Double) -> (bottom: [SubtitleText.Run], top: [SubtitleText.Run]) {
        var bottom: [[SubtitleText.Run]] = []
        var top: [[SubtitleText.Run]] = []
        for cue in cues {
            let key = Key(id: cue.id, start: cue.startTime)
            let found = lines[key] ?? sort(cue)
            lines[key] = found
            guard cue.startTime <= time, time < cue.endTime else { continue }
            for line in found where !(bottom + top).contains(line.runs) {
                if line.top { top.append(line.runs) } else { bottom.append(line.runs) }
            }
        }
        if dirty { load() }
        return (SubtitleText.joined(bottom), SubtitleText.joined(top))
    }

    private func sort(_ cue: SubtitleCue) -> [Line] {
        guard case .text(let raw) = cue.body else { return [] }
        var out: [Line] = []
        for event in raw.split(separator: "\n", omittingEmptySubsequences: true) {
            // ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text
            let fields = event.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
            guard fields.count == 9 else { continue }
            let name = fields[2].replacingOccurrences(of: "*", with: "")
            let text = String(fields[8])
            if Self.isSign(style: name, effect: fields[7], text: text) {
                if builder.add(rawEventText: String(event), start: cue.startTime, end: cue.endTime) { dirty = true }
            } else {
                let line = Self.dialogue(text, style: styles[name] ?? Style())
                if !line.runs.isEmpty { out.append(line) }
            }
        }
        return out
    }

    private static func isSign(style: String, effect: Substring, text: String) -> Bool {
        if !effect.isEmpty || text.range(of: signTags, options: .regularExpression) != nil { return true }
        let name = style.lowercased().replacingOccurrences(of: "subtitle", with: "")
        return name == "op" || name == "ed" || signStyles.contains { name.contains($0) }
    }

    /// The text without its tags, keeping what `SubtitleText` keeps: italics,
    /// and a line asking for the top.
    private static func dialogue(_ text: String, style: Style) -> Line {
        var italic = style.italic
        var top = style.top
        var runs: [SubtitleText.Run] = []
        func add(_ part: Substring) {
            let plain = part.replacingOccurrences(of: "\\N", with: "\n")
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\h", with: " ")
            if !plain.isEmpty { runs.append(.init(text: plain, italic: italic)) }
        }
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            add(rest[..<open])
            let tags = rest[open...close]
            if tags.contains("\\r") { italic = style.italic }
            if let flag = tags.range(of: "\\\\i[01]", options: .regularExpression) { italic = tags[flag].last == "1" }
            if let place = tags.range(of: "\\\\an[1-9]", options: .regularExpression) { top = tags[place].last! >= "7" }
            rest = rest[rest.index(after: close)...]
        }
        add(rest)
        return Line(runs: runs, top: top)
    }

    /// Italic and Alignment of each style, by the header's own Format line.
    private static func styles(in header: String) -> [String: Style] {
        var columns: [String] = []
        var out: [String: Style] = [:]
        for line in header.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("Format:"), line.contains("Alignment") {
                columns = line.dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            } else if line.hasPrefix("Style:") {
                let values = line.dropFirst(6).split(separator: ",", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                func value(_ name: String) -> String? {
                    columns.firstIndex(of: name).flatMap { $0 < values.count ? values[$0] : nil }
                }
                guard let name = value("Name") else { continue }
                out[name.replacingOccurrences(of: "*", with: "")] = Style(italic: value("Italic") == "-1",
                                                                          top: (value("Alignment").flatMap(Int.init) ?? 2) >= 7)
            }
        }
        return out
    }

    /// Only a track with signs pays for libass; the fonts go to disk off the
    /// main thread. The whole script again on each new sign: libass parses it
    /// in milliseconds, and the package has no way to add a line.
    private func load() {
        guard !starting, !busy, !stopped else { return }
        guard let renderer else {
            starting = true
            let (fonts, folder) = (fonts, folder)
            DispatchQueue.global(qos: .userInitiated).async {
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                for font in fonts {
                    try? font.data.write(to: folder.appendingPathComponent((font.filename as NSString).lastPathComponent))
                }
                DispatchQueue.main.async { [weak self] in self?.start() }
            }
            return
        }
        dirty = false
        renderer.loadTrack(content: builder.script())
        draw()
    }

    private func start() {
        starting = false
        guard !stopped else { return }
        let renderer = AssSubtitlesRenderer(fontConfig: FontConfig(fontsPath: folder, fontProvider: .coreText))
        renderer.setCanvasSize(host.bounds.size, scale: UIScreen.main.scale)
        self.renderer = renderer
        host.insertSubview(picture, at: 0)
        let link = CADisplayLink(target: self, selector: #selector(draw))
        link.add(to: .main, forMode: .common)
        self.link = link
        load()
    }

    /// From the frame's completion, not the package's publisher: a load empties
    /// that first, and the sign on screen would blink.
    @objc private func draw() {
        guard !busy, let renderer else { return }
        busy = true
        renderer.loadFrame(offset: time()) { [weak self] frame in
            DispatchQueue.main.async { self?.show(frame) }
        }
    }

    private func show(_ frame: ProcessedImage?) {
        busy = false
        guard !stopped else { return }
        if picture.image?.cgImage !== frame?.image {
            picture.image = frame.map { UIImage(cgImage: $0.image) }
        }
        picture.frame = frame?.imageRect ?? .zero
    }
}

/// One setting of a subtitle's look, under Style: a few named options, the
/// viewer's own, kept across launches.
protocol SubtitleChoice: AnyObject {
    var title: String { get }
    var names: [String] { get }
    var name: String { get set }
    var isStandard: Bool { get }
}

final class SubtitleOption<Value>: SubtitleChoice {
    let title: String
    private let key: String
    private let options: [(name: String, value: Value)]
    private let standard: String

    init(_ title: String, key: String, standard: String, _ options: [(name: String, value: Value)]) {
        self.title = title
        self.key = "cue.subtitle." + key
        self.standard = standard
        self.options = options
    }

    var names: [String] { options.map(\.name) }

    var name: String {
        get {
            let saved = UserDefaults.standard.string(forKey: key)
            return names.contains { $0 == saved } ? saved ?? standard : standard
        }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    var isStandard: Bool { name == standard }

    var value: Value {
        let name = name
        return options.first { $0.name == name }?.value ?? options[0].value
    }
}

/// A subtitle's text: a solid edge drawn under the fill so the letters keep
/// their weight, a bar behind each line if asked for. The colours are content,
/// not interface. Dialogue only: signs stay as drawn.
final class SubtitleText: UIView {
    struct Run: Equatable {
        let text: String
        let italic: Bool
    }

    private static let face = SubtitleOption("Font", key: "font", standard: "SF Pro", [
        ("SF Pro", false), ("Inter", true)
    ])
    /// With Inter's name for each.
    private static let weight = SubtitleOption("Weight", key: "weight", standard: "Medium", [
        ("Regular", (UIFont.Weight.regular, "Regular")), ("Medium", (.medium, "Medium")),
        ("Semibold", (.semibold, "SemiBold")), ("Bold", (.bold, "Bold"))
    ])
    private static let size = SubtitleOption<CGFloat>("Size", key: "size", standard: "Medium", [
        ("Small", 40), ("Medium", 48), ("Large", 56), ("Largest", 64)
    ])
    private static let color = SubtitleOption("Colour", key: "color", standard: "Warm", [
        ("Pure", UIColor.white),
        ("Soft", UIColor(red: 242 / 255, green: 240 / 255, blue: 239 / 255, alpha: 1)),
        ("Warm", UIColor(red: 1, green: 249 / 255, blue: 230 / 255, alpha: 1))
    ])
    /// What shows of the edge: as much again is under the fill.
    private static let edge = SubtitleOption<CGFloat>("Outline", key: "outline", standard: "Thick", [
        ("Off", 0), ("Thin", 1.5), ("Medium", 2.5), ("Thick", 3.5), ("Heavy", 4)
    ])
    private static let edgeOpacity = SubtitleOption<CGFloat>("Outline Opacity", key: "outlineOpacity", standard: "Solid", [
        ("Light", 0.5), ("Medium", 0.75), ("Solid", 1)
    ])
    private static let background = SubtitleOption<CGFloat>("Background", key: "background", standard: "Off", [
        ("Off", 0), ("Light", 0.5), ("Medium", 0.65), ("Dark", 0.8)
    ])

    /// Style's page, in order; no opacity for an outline that's off.
    static var choices: [any SubtitleChoice] {
        [face, weight, size, color, edge] + (edge.value > 0 ? [edgeOpacity] : []) + [background]
    }

    static var isStandard: Bool {
        ([face, weight, size, color, edge, edgeOpacity, background] as [any SubtitleChoice]).allSatisfy(\.isStandard)
    }

    private static var font: UIFont {
        let (system, inter) = weight.value
        return face.value ? UIFont(name: "Inter-\(inter)", size: size.value) ?? .systemFont(ofSize: size.value, weight: system)
                          : .systemFont(ofSize: size.value, weight: system)
    }

    private static var hasBox: Bool { background.value > 0 }
    /// How far a bar reaches past its line: as much above the capitals as
    /// under the baseline, with room left for g, p and y.
    private static let boxTop: CGFloat = 2
    private static let boxBottom: CGFloat = 4
    private static let boxSide: CGFloat = 10
    /// What leaves 4 pt between two bars.
    private static let boxLineSpacing: CGFloat = 10
    private static let boxRadius: CGFloat = 10
    /// Room for the edge and an italic's overhang, and the box's padding.
    private static var inset: CGSize {
        let edged = edge.value + 2
        return hasBox ? CGSize(width: max(boxSide, edged), height: max(boxBottom + 2, edged)) : CGSize(width: edged, height: edged)
    }
    private static let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    /// Lines on screen together, each on its own.
    static func joined(_ lines: [[Run]]) -> [Run] {
        var out: [Run] = []
        for (index, line) in lines.enumerated() {
            if index > 0 { out.append(Run(text: "\n", italic: false)) }
            out += line
        }
        return out
    }

    private var runs: [Run] = []
    private var fill = NSAttributedString()
    private var outline = NSAttributedString()
    private(set) var fitted = CGSize.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// False when it's what already shows.
    func show(_ new: [Run], within width: CGFloat) -> Bool {
        guard new != runs else { return false }
        runs = new
        isHidden = new.isEmpty
        render(within: width)
        return true
    }

    func render(within width: CGFloat) {
        fill = text(.foregroundColor, Self.color.value)
        let edged = NSMutableAttributedString(attributedString: fill)
        edged.addAttributes([.strokeColor: UIColor.black.withAlphaComponent(Self.edgeOpacity.value),
                             .strokeWidth: Self.edge.value * 2 / Self.font.pointSize * 100],
                            range: NSRange(location: 0, length: edged.length))
        outline = edged
        fitted = balanced(within: width)
        setNeedsDisplay()
    }

    private func text(_ key: NSAttributedString.Key, _ value: Any) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = Self.hasBox ? Self.boxLineSpacing : 0
        let upright = Self.font
        let out = NSMutableAttributedString()
        for run in runs {
            // With the upright's traits, or a bold line loses its weight.
            let slanted = upright.fontDescriptor.withSymbolicTraits(upright.fontDescriptor.symbolicTraits.union(.traitItalic))
                .map { UIFont(descriptor: $0, size: upright.pointSize) }
            out.append(NSAttributedString(string: run.text, attributes: [
                key: value, .paragraphStyle: paragraph, .font: run.italic ? slanted ?? upright : upright
            ]))
        }
        return out
    }

    /// The narrowest width with the same number of lines: a long line wraps
    /// into even ones, never one word alone.
    private func balanced(within width: CGFloat) -> CGSize {
        func measure(_ width: CGFloat) -> CGSize {
            fill.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                              options: Self.options, context: nil).size
        }
        let height = measure(width).height
        var (low, high) = (CGFloat(0), width)
        while high - low > 4 {
            let middle = (low + high) / 2
            if measure(middle).height > height { low = middle } else { high = middle }
        }
        let size = measure(high)
        return CGSize(width: ceil(size.width) + Self.inset.width * 2, height: ceil(size.height) + Self.inset.height * 2)
    }

    override func draw(_ rect: CGRect) {
        let area = bounds.insetBy(dx: Self.inset.width, dy: Self.inset.height)
        guard let context = UIGraphicsGetCurrentContext() else { return }
        if Self.hasBox {
            drawBox(in: area, context)
        } else {
            context.setLineJoin(.round)
            if Self.edge.value > 0 { outline.draw(with: area, options: Self.options, context: nil) }
            fill.draw(with: area, options: Self.options, context: nil)
        }
    }

    /// Through TextKit, so the bars and the text share one layout.
    private func drawBox(in area: CGRect, _ context: CGContext) {
        let storage = NSTextStorage(attributedString: fill)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: area.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let glyphs = layout.glyphRange(for: container)
        let string = fill.string as NSString
        var lines: [CGRect] = []
        layout.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, range, _ in
            // Without the space a wrapped line ends on, or the bar leans right.
            var characters = layout.characterRange(forGlyphRange: range, actualGlyphRange: nil)
            while characters.length > 0, CharacterSet.whitespacesAndNewlines.contains(
                UnicodeScalar(string.character(at: NSMaxRange(characters) - 1)) ?? "x") {
                characters.length -= 1
            }
            guard characters.length > 0 else { return }
            let visible = layout.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
            lines.append(layout.boundingRect(forGlyphRange: visible, in: container)
                .offsetBy(dx: area.minX, dy: area.minY))
        }
        for line in lines {
            let bar = CGRect(x: line.minX - Self.boxSide, y: line.minY - Self.boxTop,
                             width: line.width + Self.boxSide * 2,
                             height: Self.font.lineHeight + Self.boxTop + Self.boxBottom)
            context.addPath(UIBezierPath(roundedRect: bar, cornerRadius: Self.boxRadius).cgPath)
        }
        context.setFillColor(UIColor.black.withAlphaComponent(Self.background.value).cgColor)
        context.fillPath()
        context.setLineJoin(.round)
        if Self.edge.value > 0 {
            storage.setAttributedString(outline)
            layout.drawGlyphs(forGlyphRange: glyphs, at: area.origin)
            storage.setAttributedString(fill)
        }
        layout.drawGlyphs(forGlyphRange: glyphs, at: area.origin)
    }
}
