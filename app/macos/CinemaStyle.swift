import AppKit
import ImageIO
import SwiftUI

enum CinemaPalette {
    static let background = Color(red: 0.071, green: 0.053, blue: 0.061)
    static let panel = Color(red: 0.10, green: 0.069, blue: 0.079)
    static let velvet = Color(red: 0.31, green: 0.066, blue: 0.104)
    static let selection = Color(red: 0.25, green: 0.097, blue: 0.128)
    static let light = Color(red: 0.985, green: 0.939, blue: 0.868)
    static let copper = Color(red: 1, green: 0.696, blue: 0.575)
    static let quiet = Color(red: 0.80, green: 0.735, blue: 0.728)
    static let line = Color.white.opacity(0.12)

    static func display(_ size: CGFloat) -> Font {
        .custom("Iowan Old Style", size: size, relativeTo: .largeTitle).weight(.bold)
    }
}

struct CinemaButtonStyle: ButtonStyle {
    let prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        CinemaButtonBody(configuration: configuration, prominent: prominent)
    }

    private struct CinemaButtonBody: View {
        let configuration: Configuration
        let prominent: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 15)
                .frame(minHeight: 39)
                .background {
                    RoundedRectangle(cornerRadius: 9)
                        .fill(prominent ? (hovered ? CinemaPalette.copper : CinemaPalette.light) : Color.white.opacity(hovered ? 0.19 : 0.09))
                }
                .overlay {
                    if !prominent { RoundedRectangle(cornerRadius: 9).strokeBorder(CinemaPalette.line) }
                }
                .foregroundStyle(prominent ? CinemaPalette.background : CinemaPalette.light)
                .opacity(!enabled ? 0.42 : configuration.isPressed ? 0.73 : 1)
                .contentShape(RoundedRectangle(cornerRadius: 9))
                .onHover { hovered = $0 }
        }
    }
}

func primaryButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
    Button(action: action) { Label(title, systemImage: icon) }
        .buttonStyle(CinemaButtonStyle(prominent: true))
}

func sectionHeading(_ title: String) -> some View {
    Text(title).font(.system(size: 23, weight: .semibold))
        .tracking(-0.55).accessibilityAddTraits(.isHeader)
}

struct Cover: View {
    let api: CatalogueAPI
    let path: String?
    var size: ArtworkCache.Size = .card
    @State private var loaded: NSImage?
    @State private var loadedURL: URL?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let url = api.url(for: path)
        GeometryReader { geometry in
            ZStack {
                if let image = (loadedURL == url ? loaded : nil) ?? url.flatMap({ ArtworkCache.shared.cached($0, size: size) }) {
                    Image(nsImage: image).resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                } else {
                    LinearGradient(colors: [CinemaPalette.velvet, CinemaPalette.panel], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "film").font(.system(size: 26, weight: .ultraLight))
                        .foregroundStyle(CinemaPalette.copper.opacity(0.45))
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .task(id: url) {
            guard let url, let image = try? await ArtworkCache.shared.image(url, size: size), !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                loadedURL = url
                loaded = image
            }
        }
        .accessibilityHidden(true)
    }
}

@MainActor
final class ArtworkCache {
    enum Size: Int { case card = 520, feature = 1600 }

    static let shared = ArtworkCache()
    private let images = NSCache<NSURL, NSImage>()
    private var pending: [URL: Task<CGImage, Error>] = [:]
    private let session: URLSession

    private init() {
        images.totalCostLimit = 48 * 1024 * 1024
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 12
        configuration.httpMaximumConnectionsPerHost = 4
        session = URLSession(configuration: configuration)
    }

    func cached(_ url: URL, size: Size) -> NSImage? { images.object(forKey: key(url, size: size) as NSURL) }

    func image(_ url: URL, size: Size) async throws -> NSImage {
        if let artwork = cached(url, size: size) { return artwork }
        let cacheKey = key(url, size: size)
        if let task = pending[cacheKey] { return NSImage(cgImage: try await task.value, size: .zero) }
        let task = Task.detached(priority: .utility) { [session] () throws -> CGImage in
            let (data, response) = try await session.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: size.rawValue,
                    kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary) else { throw URLError(.cannotDecodeContentData) }
            return bitmap
        }
        pending[cacheKey] = task
        defer { pending[cacheKey] = nil }
        let bitmap = try await task.value
        let artwork = NSImage(cgImage: bitmap, size: .zero)
        images.setObject(artwork, forKey: cacheKey as NSURL, cost: bitmap.bytesPerRow * bitmap.height)
        return artwork
    }

    private func key(_ url: URL, size: Size) -> URL {
        // The original URL is preserved, including query parameters used by local covers.
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.fragment = String(size.rawValue)
        return components?.url ?? url
    }
}
