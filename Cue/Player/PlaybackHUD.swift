import UIKit

/// The Playback HUD (Settings → Developer): sections of live numbers over
/// the video, top left. A plain dark plate, not glass: a measuring tool
/// shouldn't cost what it measures.
final class PlaybackHUD: UIView {
    struct Row { let label: String; let value: String }
    struct Section { let title: String; let rows: [Row] }

    private static let pad: CGFloat = 28
    private static let labelColumn: CGFloat = 150
    private let text = UILabel()
    private var shownAt: CFTimeInterval = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = UIColor.black.withAlphaComponent(0.72)
        layer.cornerRadius = 22
        layer.cornerCurve = .continuous
        text.numberOfLines = 0
        addSubview(text)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Twice a second at most: the player ticks at 5 Hz.
    @discardableResult
    func show(_ build: () -> [Section]) -> Bool {
        let now = CACurrentMediaTime()
        guard now - shownAt >= 0.5 || text.attributedText == nil else { return false }
        shownAt = now
        let sections = build()
        let out = NSMutableAttributedString()
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .left, location: Self.labelColumn)]
        style.headIndent = Self.labelColumn
        style.lineSpacing = 2
        let heading = NSMutableParagraphStyle()
        heading.paragraphSpacingBefore = 14
        let font = UIFont.monospacedDigitSystemFont(ofSize: 23, weight: .regular)
        for (index, section) in sections.enumerated() {
            if index > 0 { out.append(NSAttributedString(string: "\n")) }
            out.append(NSAttributedString(string: section.title.uppercased() + "\n", attributes: [
                .font: UIFont.systemFont(ofSize: 23, weight: .semibold),
                .foregroundColor: UIColor.white.withAlphaComponent(TextLevel.tertiary),
                .paragraphStyle: index > 0 ? heading : NSParagraphStyle(),
            ]))
            for (rowIndex, row) in section.rows.enumerated() {
                out.append(NSAttributedString(string: row.label + "\t", attributes: [
                    .font: font, .foregroundColor: UIColor.white.withAlphaComponent(TextLevel.secondary),
                    .paragraphStyle: style,
                ]))
                out.append(NSAttributedString(string: row.value + (rowIndex < section.rows.count - 1 ? "\n" : ""), attributes: [
                    .font: font, .foregroundColor: UIColor.white.withAlphaComponent(TextLevel.primary),
                    .paragraphStyle: style,
                ]))
            }
        }
        text.attributedText = out
        setNeedsLayout()
        return true
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let inner = text.sizeThatFits(CGSize(width: size.width - Self.pad * 2, height: .greatestFiniteMagnitude))
        return CGSize(width: min(inner.width, size.width - Self.pad * 2) + Self.pad * 2,
                      height: min(inner.height + Self.pad * 2, size.height))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        text.frame = bounds.insetBy(dx: Self.pad, dy: Self.pad)
    }
}
