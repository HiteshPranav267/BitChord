#if os(iOS)
import BitChordShared
import CarPlay
import UIKit

/// What a row or cover shows as its picture.
struct CarArt: Hashable {
    var url: String?
    var data: Data?
    var symbol = "music.note"
    var round = false

    static func symbol(_ name: String) -> CarArt { CarArt(symbol: name) }
}

/// Pictures at the size the car asks for. Loaded a few at a time: a car's list
/// can be long, and it is usually on mobile data.
@MainActor
final class CarPlayArtwork {
    private let scale: CGFloat
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var placeholders: [String: UIImage] = [:]

    init(scale: CGFloat) { self.scale = max(1, scale) }

    /// Nil when there is nothing better than the placeholder.
    func image(_ art: CarArt, size: CGSize) async -> UIImage? {
        guard art.url?.isEmpty == false || art.data != nil else { return nil }
        await enter()
        defer { leave() }
        guard !Task.isCancelled else { return nil }
        let pixels = Int((max(size.width, size.height) * scale).rounded(.up))
        var source: UIImage?
        if let url = art.url, !url.isEmpty {
            source = await ArtworkCache.shared.load(SharedArtwork.sized(url, pixels) ?? url)
        }
        if source == nil, let data = art.data {
            source = await ArtworkCache.shared.decode(data, key: ArtworkCache.key(for: data, pixels: pixels), pixels: pixels)
        }
        guard let source, !Task.isCancelled else { return nil }
        return Self.fitted(source, size: size, scale: scale, round: art.round)
    }

    func placeholder(_ art: CarArt, size: CGSize) -> UIImage {
        let key = "\(art.symbol)|\(art.round)|\(size.width)x\(size.height)"
        if let made = placeholders[key] { return made }
        let image = Self.renderer(size, scale).image { context in
            let frame = CGRect(origin: .zero, size: size)
            if art.round { UIBezierPath(ovalIn: frame).addClip() }
            UIColor(white: 0.24, alpha: 1).setFill()
            context.fill(frame)
            let configuration = UIImage.SymbolConfiguration(pointSize: size.height * 0.4, weight: .medium)
            guard let symbol = UIImage(systemName: art.symbol, withConfiguration: configuration)?
                .withTintColor(UIColor(white: 0.85, alpha: 1), renderingMode: .alwaysOriginal) else { return }
            symbol.draw(at: CGPoint(x: (size.width - symbol.size.width) / 2, y: (size.height - symbol.size.height) / 2))
        }
        placeholders[key] = image
        return image
    }

    private static func renderer(_ size: CGSize, _ scale: CGFloat) -> UIGraphicsImageRenderer {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(size: size, format: format)
    }

    /// Fills the square, as covers do: a video's wide picture loses its sides.
    private static func fitted(_ image: UIImage, size: CGSize, scale: CGFloat, round: Bool) -> UIImage {
        renderer(size, scale).image { _ in
            if round { UIBezierPath(ovalIn: CGRect(origin: .zero, size: size)).addClip() }
            guard image.size.width > 0, image.size.height > 0 else { return }
            let ratio = max(size.width / image.size.width, size.height / image.size.height)
            let drawn = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
            image.draw(in: CGRect(
                x: (size.width - drawn.width) / 2, y: (size.height - drawn.height) / 2,
                width: drawn.width, height: drawn.height
            ))
        }
    }

    private func enter() async {
        if running < 4 { running += 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    /// Hands the place straight to the next in line, so the count stays right.
    private func leave() {
        if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() }
    }
}
#endif
