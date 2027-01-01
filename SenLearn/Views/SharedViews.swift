import SwiftUI

struct LeafBrand: View {
    var theme: AppTheme
    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "leaf.fill").font(.system(size: 23, weight: .medium)).foregroundStyle(theme.accent)
            Text("SenLearn").font(.system(size: 23, weight: .semibold, design: .serif)).foregroundStyle(theme.ink)
        }.accessibilityElement(children: .combine)
    }
}

struct SoftButtonStyle: ButtonStyle {
    var theme: AppTheme
    var prominent = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.body, design: .rounded, weight: .semibold))
            .padding(.horizontal, 20).padding(.vertical, 15)
            .foregroundStyle(prominent ? theme.onAccent : theme.accent)
            .background(prominent ? theme.accent : theme.softAccent, in: RoundedRectangle(cornerRadius: 18))
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

struct RoundTool: View {
    let title: String
    let symbol: String
    let theme: AppTheme
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 20, weight: .medium))
                .frame(width: 48, height: 48)
                .foregroundStyle(theme.accent)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 16))
        }.buttonStyle(.plain).accessibilityLabel(title)
    }
}

actor ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSString, UIImage>()

    init() { cache.totalCostLimit = 16 * 1024 * 1024 }

    func image(at url: URL, pixels: Int) -> UIImage? {
        let key = "\(pixels)|\(url.path)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard !Task.isCancelled,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels
              ] as CFDictionary) else { return nil }
        let image = UIImage(cgImage: cg)
        cache.setObject(image, forKey: key, cost: cg.bytesPerRow * cg.height)
        return image
    }
}

struct PageThumbnail: View {
    let url: URL
    var points: CGFloat = 300
    @Environment(\.displayScale) private var scale
    @State private var loaded: (URL, UIImage)?

    var body: some View {
        let pixels = Int((points * scale).rounded(.up))
        Group {
            if let (source, image) = loaded, source == url {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "doc.richtext").resizable().scaledToFit().padding(30)
                    .foregroundStyle(.secondary)
            }
        }.task(id: "\(pixels)|\(url.path)") {
            let image = await ThumbnailCache.shared.image(at: url, pixels: pixels)
            guard !Task.isCancelled else { return }
            loaded = image.map { (url, $0) }
        }
    }
}
