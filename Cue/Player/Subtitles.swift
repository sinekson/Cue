import AetherEngine
import SwiftLibass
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
    /// The file's own styling: every line to libass, dialogue too.
    let authored: Bool
    private let builder: ASSScriptBuilder
    private let styles: [String: Style]
    private var fonts: [FontAttachment]
    private let host: UIView
    private let time: () -> Double
    private var lines: [Key: [Line]] = [:]
    private let queue = DispatchQueue(label: "cue.ass", qos: .userInteractive)
    nonisolated(unsafe) private var library: OpaquePointer?
    nonisolated(unsafe) private var renderer: OpaquePointer?
    nonisolated(unsafe) private var track: UnsafeMutablePointer<ASS_Track>?
    private let picture = UIImageView()
    private var link: CADisplayLink?
    private var started = false
    private var hasSigns = false
    private var stopped = false
    private var dirty = false
    private var busy = false
    private var playing = true
    private var lastDrawnTime = Double.nan

    private enum RenderResult {
        case unchanged
        case none
        case frame(CGImage, CGRect)
    }

    init(trackID: Int, authored: Bool, header: String, fonts: [FontAttachment], host: UIView, time: @escaping () -> Double) {
        self.trackID = trackID
        self.authored = authored
        self.fonts = fonts
        self.host = host
        self.time = time
        builder = ASSScriptBuilder(header: header)
        styles = Self.styles(in: header)
    }

    deinit {
        let (library, renderer, track) = (library, renderer, track)
        if library != nil || renderer != nil || track != nil {
            queue.async {
                if let track { ass_free_track(track) }
                if let renderer { ass_renderer_done(renderer) }
                if let library { ass_library_done(library) }
            }
        }
    }

    func stop() {
        stopped = true
        link?.invalidate()
        link = nil
        picture.image = nil
        picture.removeFromSuperview()
        fonts = []
        queue.async {
            if let track = self.track {
                ass_free_track(track)
                self.track = nil
            }
            if let renderer = self.renderer {
                ass_renderer_done(renderer)
                self.renderer = nil
            }
            if let library = self.library {
                ass_library_done(library)
                self.library = nil
            }
        }
    }

    /// What's dialogue right now, at the bottom and at the top. Signs among
    /// new cues go to libass on the way.
    func dialogue(in cues: [SubtitleCue], at time: Double) -> (bottom: [SubtitleText.Run], top: [SubtitleText.Run]) {
        var bottom: [[SubtitleText.Run]] = []
        var top: [[SubtitleText.Run]] = []
        var active = Set<Key>()
        active.reserveCapacity(cues.count)
        for cue in cues {
            let key = Key(id: cue.id, start: cue.startTime)
            active.insert(key)
            let found = lines[key] ?? sort(cue)
            lines[key] = found
            guard cue.startTime <= time, time < cue.endTime else { continue }
            for line in found where !(bottom + top).contains(line.runs) {
                if line.top { top.append(line.runs) } else { bottom.append(line.runs) }
            }
        }
        if lines.count > active.count + 64 {
            lines = lines.filter { active.contains($0.key) }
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
            if authored || Self.isSign(style: name, effect: fields[7], text: text) {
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

    /// Only a track with signs pays for libass; embedded fonts go straight into
    /// libass memory with capped glyph/bitmap caches.
    private func load() {
        guard !busy, !stopped else { return }
        hasSigns = true
        dirty = false
        busy = true
        let script = builder.script()
        let t = time()
        lastDrawnTime = t
        if !started {
            started = true
            let fonts = self.fonts
            self.fonts = []
            let bounds = host.bounds.size
            let canvas = bounds.width > 0 && bounds.height > 0 ? bounds : CGSize(width: 1920, height: 1080)
            queue.async { [weak self] in
                guard let self else { return }
                self.configure(fonts: fonts, size: canvas)
                self.reloadTrack(script)
                let result = self.render(at: t, force: true)
                DispatchQueue.main.async { [weak self] in
                    self?.installOverlayIfNeeded()
                    self?.show(result)
                }
            }
            return
        }
        queue.async { [weak self] in
            guard let self else { return }
            self.reloadTrack(script)
            let result = self.render(at: t, force: true)
            DispatchQueue.main.async { [weak self] in
                self?.show(result)
            }
        }
    }

    func setPlaying(_ now: Bool, time current: Double) {
        playing = now
        link?.isPaused = !(now && hasSigns)
        if !now, started, !busy, !lastDrawnTime.isFinite || abs(current - lastDrawnTime) > 0.001 {
            draw()
        }
    }

    private func installOverlayIfNeeded() {
        guard !stopped else { return }
        if picture.superview !== host { host.insertSubview(picture, at: 0) }
        if link == nil {
            let link = CADisplayLink(target: self, selector: #selector(draw))
            link.isPaused = !(playing && hasSigns)
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    @objc private func draw() {
        guard started, !busy, !stopped else { return }
        busy = true
        let t = time()
        lastDrawnTime = t
        queue.async { [weak self] in
            let result = self?.render(at: t, force: false) ?? .none
            DispatchQueue.main.async { [weak self] in
                self?.show(result)
            }
        }
    }

    private func show(_ result: RenderResult) {
        busy = false
        guard !stopped else { return }
        switch result {
        case .unchanged:
            break
        case .none:
            picture.image = nil
            picture.frame = .zero
        case .frame(let image, let rect):
            if picture.image?.cgImage !== image {
                picture.image = UIImage(cgImage: image)
            }
            picture.frame = rect
        }
        if dirty { load() }
    }

    private func configure(fonts: [FontAttachment], size: CGSize) {
        guard library == nil, let lib = ass_library_init() else { return }
        ass_set_extract_fonts(lib, 1)
        for font in fonts {
            let name = (font.filename as NSString).lastPathComponent
            font.data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress?.assumingMemoryBound(to: CChar.self) else { return }
                ass_add_font(lib, name, base, Int32(font.data.count))
            }
        }
        library = lib
        guard let rend = ass_renderer_init(lib) else { return }
        ass_set_frame_size(rend, Int32(size.width), Int32(size.height))
        ass_set_cache_limits(rend, 512, 32)
        ass_set_fonts(rend, nil, "sans-serif", Int32(ASS_FONTPROVIDER_CORETEXT.rawValue), nil, 1)
        renderer = rend
    }

    private func reloadTrack(_ script: String) {
        guard let library else { return }
        if let old = track {
            ass_free_track(old)
            track = nil
        }
        var bytes = Array(script.utf8CString)
        let length = max(0, bytes.count - 1)
        track = bytes.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return nil }
            return ass_read_memory(library, base, length, nil)
        }
    }

    private func render(at offset: Double, force: Bool) -> RenderResult {
        guard let renderer, let track else { return .none }
        var changed: Int32 = 0
        if force {
            // Clearing libass's diff cache ensures an active line redraws after reloading the track.
            _ = ass_render_frame(renderer, track, -1000, &changed)
            changed = 0
        }
        let ms = offset.isFinite ? Int64(offset * 1000) : 0
        guard let first = ass_render_frame(renderer, track, ms, &changed) else { return .none }
        if !force && changed == 0 { return .unchanged }
        guard let (image, rect) = Self.blend(first) else { return .none }
        return .frame(image, rect)
    }

    /// Composite libass's 1-byte alpha masks into a premultiplied RGBA8 CGImage.
    private static func blend(_ first: UnsafeMutablePointer<ASS_Image>) -> (CGImage, CGRect)? {
        var minX = Int.max, minY = Int.max, maxX = Int.min, maxY = Int.min
        var cur: UnsafeMutablePointer<ASS_Image>? = first
        while let node = cur {
            let img = node.pointee
            let alpha = 255 - Int(img.color & 0xFF)
            if img.w > 0, img.h > 0, alpha > 0, img.bitmap != nil {
                let x = Int(img.dst_x), y = Int(img.dst_y)
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x + Int(img.w))
                maxY = max(maxY, y + Int(img.h))
            }
            cur = img.next
        }
        guard minX < maxX, minY < maxY else { return nil }
        let width = maxX - minX
        let height = maxY - minY
        let byteCount = width * height * 4
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: byteCount)
        buf.initialize(repeating: 0, count: byteCount)

        cur = first
        while let node = cur {
            let img = node.pointee
            let w = Int(img.w), h = Int(img.h), stride = Int(img.stride)
            let a = 255 - Int(img.color & 0xFF)
            if w > 0, h > 0, a > 0, let bitmap = img.bitmap {
                let r = Int((img.color >> 24) & 0xFF)
                let g = Int((img.color >> 16) & 0xFF)
                let b = Int((img.color >> 8) & 0xFF)
                let curX = Int(img.dst_x) - minX
                let curY = Int(img.dst_y) - minY
                for y in 0..<h {
                    let srcRow = bitmap.advanced(by: y * stride)
                    let dstRow = buf.advanced(by: ((curY + y) * width + curX) * 4)
                    for x in 0..<w {
                        let mask = Int(srcRow[x])
                        guard mask > 0 else { continue }
                        let srcA = (mask * a + 127) / 255
                        guard srcA > 0 else { continue }
                        let dst = dstRow.advanced(by: x * 4)
                        if srcA == 255 {
                            dst[0] = UInt8(r)
                            dst[1] = UInt8(g)
                            dst[2] = UInt8(b)
                            dst[3] = 255
                        } else {
                            let invA = 255 - srcA
                            dst[0] = UInt8(min(255, (r * srcA + Int(dst[0]) * invA + 127) / 255))
                            dst[1] = UInt8(min(255, (g * srcA + Int(dst[1]) * invA + 127) / 255))
                            dst[2] = UInt8(min(255, (b * srcA + Int(dst[2]) * invA + 127) / 255))
                            dst[3] = UInt8(min(255, srcA + (Int(dst[3]) * invA + 127) / 255))
                        }
                    }
                }
            }
            cur = img.next
        }

        guard let provider = CGDataProvider(dataInfo: nil, data: buf, size: byteCount,
                                            releaseData: { _, ptr, _ in ptr.deallocate() }) else {
            buf.deallocate()
            return nil
        }
        guard let cgImage = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ) else {
            return nil
        }
        return (cgImage, CGRect(x: minX, y: minY, width: width, height: height))
    }
}

/// A subtitle's text in the style's look (`SubtitleStyles.look`): a
/// solid edge drawn under the fill so the letters keep their weight, a
/// shadow and a bar behind each line if the look has them. The colours are
/// content, not interface. Dialogue only: signs stay as drawn.
final class SubtitleText: UIView {
    struct Run: Equatable {
        let text: String
        let italic: Bool
        /// The file's own colour and bold, kept only with its styling on.
        var color: UIColor? = nil
        var bold = false
    }

    /// Drawn in this look, not the one in use (Settings' peek, the editor).
    var shown: SubtitleLook?
    private var look: SubtitleLook { shown ?? SubtitleStyles.shared.look }
    private var font: UIFont { look.uiFont }
    private var hasBox: Bool { look.bar > 0 }
    private var hasShadow: Bool { look.shadowOpacity > 0 }
    /// Room for the edge, an italic's overhang and the shadow, and the bar's reach.
    private var inset: CGSize {
        let look = self.look
        let shadow = hasShadow ? look.shadowBlur + look.shadowOffset : 0
        let edged = look.outline + 2 + shadow
        return hasBox ? CGSize(width: max(look.barSide, edged), height: max(look.barBottom + 2, edged))
                      : CGSize(width: edged, height: edged)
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
        let look = self.look
        fill = text(.foregroundColor, look.color)
        let edged = NSMutableAttributedString(attributedString: fill)
        edged.addAttributes([.strokeColor: UIColor.black.withAlphaComponent(CGFloat(look.outlineOpacity) / 100),
                             .strokeWidth: look.outline * 2 / font.pointSize * 100],
                            range: NSRange(location: 0, length: edged.length))
        outline = edged
        fitted = balanced(within: width)
        setNeedsDisplay()
    }

    private func text(_ key: NSAttributedString.Key, _ value: Any) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = look.lineSpacing
        let upright = font
        let tracking = look.tracking
        let out = NSMutableAttributedString()
        for run in runs {
            // With the upright's traits, or a bold line loses its weight.
            let slanted = upright.fontDescriptor.withSymbolicTraits(upright.fontDescriptor.symbolicTraits.union(.traitItalic))
                .map { UIFont(descriptor: $0, size: upright.pointSize) }
            var face = run.italic ? slanted ?? upright : upright
            if run.bold, let heavier = face.fontDescriptor.withSymbolicTraits(face.fontDescriptor.symbolicTraits.union(.traitBold)) {
                face = UIFont(descriptor: heavier, size: face.pointSize)
            }
            out.append(NSAttributedString(string: run.text, attributes: [
                key: key == .foregroundColor ? run.color ?? value : value,
                .paragraphStyle: paragraph, .font: face, .kern: tracking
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
        return CGSize(width: ceil(size.width) + inset.width * 2, height: ceil(size.height) + inset.height * 2)
    }

    override func draw(_ rect: CGRect) {
        let area = bounds.insetBy(dx: inset.width, dy: inset.height)
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let look = self.look
        if hasBox {
            drawBox(in: area, context)
            return
        }
        // The shadow under the words as one: edge and fill in one layer.
        if hasShadow {
            context.setShadow(offset: CGSize(width: 0, height: look.shadowOffset), blur: look.shadowBlur,
                              color: UIColor.black.withAlphaComponent(CGFloat(look.shadowOpacity) / 100).cgColor)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        context.setLineJoin(.round)
        if look.outline > 0 { outline.draw(with: area, options: Self.options, context: nil) }
        fill.draw(with: area, options: Self.options, context: nil)
        if hasShadow { context.endTransparencyLayer() }
    }

    /// Through TextKit, so the bars and the text share one layout.
    private func drawBox(in area: CGRect, _ context: CGContext) {
        let storage = NSTextStorage(attributedString: fill)
        let layout = NSLayoutManager()
        // A little wider than measured, centred the same: TextKit needs a few
        // points more than `boundingRect` for a line, and at the measured
        // width it wrapped the last word (the next line fell out of the frame).
        let slack: CGFloat = 8
        let origin = CGPoint(x: area.minX - slack, y: area.minY)
        let container = NSTextContainer(size: CGSize(width: area.width + slack * 2, height: .greatestFiniteMagnitude))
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
                .offsetBy(dx: origin.x, dy: origin.y))
        }
        let look = self.look
        for line in lines {
            let bar = CGRect(x: line.minX - look.barSide, y: line.minY - look.barTop,
                             width: line.width + look.barSide * 2,
                             height: font.lineHeight + look.barTop + look.barBottom)
            context.addPath(UIBezierPath(roundedRect: bar, cornerRadius: look.barRadius).cgPath)
        }
        context.setFillColor(UIColor.black.withAlphaComponent(CGFloat(look.bar) / 100).cgColor)
        context.fillPath()
        if hasShadow {
            context.setShadow(offset: CGSize(width: 0, height: look.shadowOffset), blur: look.shadowBlur,
                              color: UIColor.black.withAlphaComponent(CGFloat(look.shadowOpacity) / 100).cgColor)
        }
        context.setLineJoin(.round)
        if look.outline > 0 {
            storage.setAttributedString(outline)
            layout.drawGlyphs(forGlyphRange: glyphs, at: origin)
            storage.setAttributedString(fill)
        }
        layout.drawGlyphs(forGlyphRange: glyphs, at: origin)
    }
}
