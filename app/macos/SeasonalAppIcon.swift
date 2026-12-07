import AppKit
import ImageIO

@MainActor
enum SeasonalAppIcon {
    private static let cache: NSCache<NSString, NSImage> = {
        let images = NSCache<NSString, NSImage>()
        images.countLimit = 3
        return images
    }()

    static func image(for season: CinemaSeason) -> NSImage? {
        let key = season.rawValue as NSString
        if let image = cache.object(forKey: key) { return image }
        guard let url = Bundle.main.url(forResource: season.rawValue, withExtension: "webp", subdirectory: "seasonal-icons"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let pixels = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let image = NSImage(cgImage: pixels, size: NSSize(width: 128, height: 128))
        cache.setObject(image, forKey: key)
        return image
    }
}
