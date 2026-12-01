import UIKit

/// Settings → Appearance → Source Cards.
/// The source cards' colour: the title's picture's dominant one (the stage's
/// picture, so every card of a list shares it), always dark enough for the
/// text. Grey pictures get a quiet slate.
enum SourceTint {
    private static let tints = NSCache<NSString, UIColor>()
    private static let sampleBudget: CGFloat = 200
    static let plain = UIColor(hue: 0.58, saturation: 0.15, brightness: 0.3, alpha: 1)

    /// The picture the colour comes from.
    @MainActor static var art: String? { PlayStage.shared.scene?.art }

    static func cached(for url: String?) -> UIColor? {
        url.flatMap { tints.object(forKey: $0 as NSString) }
    }

    static func tint(for url: String) async -> UIColor {
        if let hit = cached(for: url) { return hit }
        var image = await ImageCache.shared.diskImage(for: url, budget: sampleBudget)
        if image == nil, let remote = URL(string: url),
           let data = try? await ImageCache.shared.download(remote) {
            ImageCache.shared.insertData(data, for: url)
            image = ImageCache.decodeDownsampled(data, budget: sampleBudget)
        }
        guard let cg = image?.cgImage else { return plain }
        let tint = await Task.detached(priority: .userInitiated) { sample(cg) }.value
        tints.setObject(tint, forKey: url as NSString)
        return tint
    }

    /// The hue that weighs most, by how colourful and bright its pixels are,
    /// as the mean of those pixels.
    private static func sample(_ image: CGImage) -> UIColor {
        let width = 32, height = 18
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        var bins = [(weight: CGFloat, red: CGFloat, green: CGFloat, blue: CGFloat)](repeating: (0, 0, 0, 0), count: 12)
        for start in stride(from: 0, to: pixels.count, by: 4) {
            let red = CGFloat(pixels[start]) / 255, green = CGFloat(pixels[start + 1]) / 255
            let blue = CGFloat(pixels[start + 2]) / 255
            var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
            UIColor(red: red, green: green, blue: blue, alpha: 1)
                .getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
            guard saturation > 0.12, brightness > 0.1 else { continue }
            let weight = saturation * brightness
            let bin = min(Int(hue * 12), 11)
            bins[bin].weight += weight
            bins[bin].red += red * weight
            bins[bin].green += green * weight
            bins[bin].blue += blue * weight
        }
        guard let top = bins.max(by: { $0.weight < $1.weight }), top.weight > 0 else { return plain }
        var hue: CGFloat = 0, saturation: CGFloat = 0
        UIColor(red: top.red / top.weight, green: top.green / top.weight, blue: top.blue / top.weight, alpha: 1)
            .getHue(&hue, saturation: &saturation, brightness: nil, alpha: nil)
        return UIColor(hue: hue, saturation: min(max(saturation, 0.3), 0.6), brightness: 0.32, alpha: 1)
    }

    /// The text's ink: the card's hue, barely, near white, so the words read
    /// as printed on the card rather than laid over it.
    static func ink(_ color: UIColor, _ alpha: CGFloat) -> UIColor {
        var hue: CGFloat = 0, saturation: CGFloat = 0
        color.getHue(&hue, saturation: &saturation, brightness: nil, alpha: nil)
        return UIColor(hue: hue, saturation: min(saturation, inkSaturation), brightness: 1, alpha: alpha)
    }
    private static let inkSaturation: CGFloat = 0.14

    /// The colour at another brightness, for rest, playing and focus.
    static func shade(_ color: UIColor, _ brightness: CGFloat) -> UIColor {
        var hue: CGFloat = 0, saturation: CGFloat = 0
        color.getHue(&hue, saturation: &saturation, brightness: nil, alpha: nil)
        return UIColor(hue: hue, saturation: saturation, brightness: brightness, alpha: 1)
    }
}
