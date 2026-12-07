import AppKit
import ImageIO
import SwiftUI

enum CinemaPalette {
    static let background = Color(red: 0.071, green: 0.053, blue: 0.061)
    static let panel = Color(red: 0.10, green: 0.069, blue: 0.079)
    static let selection = Color(red: 0.25, green: 0.097, blue: 0.128)
    static let light = Color(red: 0.985, green: 0.939, blue: 0.868)
    static let copper = Color(red: 1, green: 0.696, blue: 0.575)
    static let quiet = Color(red: 0.80, green: 0.735, blue: 0.728)
    static let line = Color.white.opacity(0.12)
    static let brass = Color(red: 0.78, green: 0.54, blue: 0.35)
    static let frame = brass.opacity(0.27)
    static let stage = Color(red: 0.087, green: 0.048, blue: 0.059)

    static func display(_ size: CGFloat) -> Font {
        .custom("Iowan Old Style", size: size, relativeTo: .largeTitle).weight(.bold)
    }

    static func title(_ size: CGFloat) -> Font {
        .custom("Baskerville", size: size, relativeTo: .largeTitle).weight(.semibold)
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
        @Environment(\.cinemaSeason) private var season
        @State private var hovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 15)
                .frame(minHeight: 39)
                .background {
                    RoundedRectangle(cornerRadius: 9)
                        .fill(prominent ? (hovered ? season.palette.metal : season.palette.ribbon) : Color.white.opacity(hovered ? 0.19 : 0.09))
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
    Text(CinemaCopy.label(title)).font(CinemaPalette.display(26))
        .tracking(-0.45).accessibilityAddTraits(.isHeader)
}

enum CinemaCopy {
    static func label(_ text: String) -> String {
        [":", ";", "!", "?"].reduce(text.split(whereSeparator: \.isWhitespace).joined(separator: " ")) { value, mark in
            value.replacingOccurrences(of: " " + mark, with: "\u{202F}" + mark)
        }
    }
}

private struct CinemaCaptionWidthKey: EnvironmentKey { static let defaultValue: CGFloat? = nil }

extension EnvironmentValues {
    var cinemaCaptionWidth: CGFloat? {
        get { self[CinemaCaptionWidthKey.self] }
        set { self[CinemaCaptionWidthKey.self] = newValue }
    }
}

struct CinemaHeadline: View {
    enum Style {
        case feature, detail, page

        func pointSize(_ width: CGFloat) -> CGFloat {
            let range: ClosedRange<CGFloat>
            let ratio: CGFloat
            switch self {
            case .feature: range = 35...68; ratio = 0.119
            case .detail: range = 34...59; ratio = 0.112
            case .page: range = 33...54; ratio = 0.093
            }
            return min(range.upperBound, max(range.lowerBound, width * ratio))
        }
    }

    let text: String
    let style: Style
    var maxLines: Int? = nil
    @Environment(\.catalogueWidth) private var viewport
    @Environment(\.cinemaCaptionWidth) private var captionWidth

    var body: some View {
        let label = CinemaCopy.label(text)
        let reduction = min(1, max(0.72, sqrt(58.0 / Double(max(1, label.count)))))
        let size = max(31, style.pointSize(captionWidth ?? viewport) * reduction)
        Text(label)
            .font(CinemaPalette.title(size))
            .tracking(-size * 0.027)
            .foregroundStyle(CinemaPalette.light)
            .lineLimit(maxLines)
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)
            .accessibilityAddTraits(.isHeader)
            .help(label)
    }
}

struct CatalogueCardTitle: View {
    let text: String
    var uniformHeight = false
    @ScaledMetric(relativeTo: .callout) private var size = 14.0

    var body: some View {
        Text(CinemaCopy.label(text))
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(CinemaPalette.light)
            .lineLimit(2, reservesSpace: uniformHeight)
            .fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor private enum TheatreArtwork {
    static let curtain = Bundle.main.url(forResource: "rideau-fauteuil", withExtension: "jpg")
        .flatMap(NSImage.init(contentsOf:))
}

struct TheatreBackdrop: View {
    @Environment(\.cinemaSeason) private var season

    var body: some View {
        Group {
            if SeasonImages.image(season) != nil {
                SeasonalBackdrop(placement: .heading)
            } else {
                GeometryReader { geometry in
                    ZStack {
                        CinemaPalette.stage
                        if let curtain = TheatreArtwork.curtain {
                            Image(nsImage: curtain).resizable().scaledToFill()
                                .frame(width: geometry.size.width, height: geometry.size.height)
                                .clipped()
                            LinearGradient(colors: [CinemaPalette.stage, .clear],
                                           startPoint: .leading, endPoint: .trailing)
                        }
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

struct ProgrammeHeader: View {
    let title: String
    var subtitle: String? = nil
    @Environment(\.cinemaSeason) private var season
    @Environment(\.catalogueWidth) private var width

    var body: some View {
        HStack(spacing: 17) {
            VStack(alignment: .leading, spacing: 8) {
                Capsule().fill(season.palette.metal).frame(width: 32, height: 2)
                    .accessibilityHidden(true)
                CinemaHeadline(text: title, style: .page)
                    .environment(\.cinemaCaptionWidth, max(0, width - 77))
                if let subtitle {
                    Text(subtitle).font(.callout).foregroundStyle(CinemaPalette.light.opacity(0.86))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            SeasonalSeal(season: season, size: width < 550 ? 34 : 44)
        }
        .padding(.horizontal, 5).padding(.vertical, 19)
        .frame(maxWidth: .infinity, minHeight: 116, alignment: .leading)
        .background(alignment: .trailing) {
            SeasonalBackdrop(placement: .heading)
                .mask {
                    LinearGradient(colors: [.clear, .white.opacity(0.78), .clear],
                                   startPoint: .bottomLeading, endPoint: .topTrailing)
                }
        }
    }
}

struct FilmFeature<Caption: View>: View {
    let api: CatalogueAPI
    let artwork: String?
    let width: CGFloat
    let pictureHeight: CGFloat
    var captionFraction: CGFloat = 0.53
    @ViewBuilder let caption: () -> Caption
    @Environment(\.cinemaSeason) private var season
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var filmLight: FilmLight?

    private var wide: Bool { width >= 820 }
    private var light: Color { filmLight?.color ?? season.palette.metal }

    var body: some View {
        let frameHeight = min(pictureHeight, width * 0.56)
        let captionWidth = wide ? min(635, width * captionFraction) : width
        let inset: CGFloat = wide ? 28 : 15
        caption()
            .environment(\.cinemaCaptionWidth, max(0, captionWidth - inset * 2))
            .padding(.horizontal, inset)
            .padding(.bottom, wide ? 32 : 16)
            .padding(.top, wide ? 28 : frameHeight * 0.67)
            .frame(width: captionWidth, alignment: .leading)
            .frame(maxWidth: .infinity, minHeight: wide ? pictureHeight : nil, alignment: .bottomLeading)
            .background(alignment: .top) {
                if wide { still }
                else { still.frame(height: frameHeight) }
            }
            .task(id: artwork) {
                let url = api.url(for: artwork)
                let image: NSImage?
                if let url { image = try? await ArtworkCache.shared.image(url, size: .feature) }
                else { image = nil }
                guard !Task.isCancelled else { return }
                let sampled = image.flatMap(FilmLight.sample)
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.47)) { filmLight = sampled }
            }
    }

    private var still: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let screenWidth = wide ? min(size.width * 0.68, max(0, size.height - 44) * 16 / 9) : size.width
            let screenHeight = min(size.height, screenWidth * 9 / 16)
            ZStack(alignment: wide ? .trailing : .top) {
                ProjectionSpill(light: light)
                projection(width: screenWidth, height: screenHeight)
                    .padding(.trailing, wide ? 8 : 0)
            }
            .mask {
                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: wide ? 0.76 : 0.61),
                                       .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
            }
        }
        .clipped().allowsHitTesting(false).accessibilityHidden(true)
    }

    private func projection(width: CGFloat, height: CGFloat) -> some View {
        let frame = RoundedRectangle(cornerRadius: wide ? 11 : 8)
        return ZStack {
            Cover(api: api, path: artwork, size: .feature)
                .id(artwork)
                .transition(reduceMotion ? .identity : .projection(light: light))
        }
        .frame(width: width, height: height)
        .clipShape(frame)
        .overlay {
            frame.strokeBorder(LinearGradient(colors: [light.opacity(0.74), CinemaPalette.stage, light.opacity(0.42)],
                                             startPoint: .topTrailing, endPoint: .bottomLeading), lineWidth: 1)
        }
        .overlay(alignment: .topTrailing) {
            Path { path in
                path.move(to: CGPoint(x: 0, y: 0.5))
                path.addLine(to: CGPoint(x: 11.5, y: 0.5))
                path.addLine(to: CGPoint(x: 11.5, y: 12))
            }.stroke(.white.opacity(0.55), lineWidth: 1).frame(width: 12, height: 12).padding(10)
        }
        .shadow(color: light.opacity(0.3), radius: 21, y: 1)
        .mask {
            if wide {
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.22), location: 0.29),
                                       .init(color: .black, location: 0.61)], startPoint: .leading, endPoint: .trailing)
            } else {
                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.58),
                                       .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
            }
        }
    }
}

struct Cover: View {
    let api: CatalogueAPI
    let path: String?
    var size: ArtworkCache.Size = .card
    @State private var loaded: NSImage?
    @State private var loadedURL: URL?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.cinemaSeason) private var season

    var body: some View {
        let url = api.url(for: path)
        GeometryReader { geometry in
            ZStack {
                if let image = (loadedURL == url ? loaded : nil) ?? url.flatMap({ cachedArtwork($0) }) {
                    Image(nsImage: image).resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                } else {
                    SeasonalBackdrop(placement: .thumbnail)
                    SeasonalSeal(season: season, size: min(45, geometry.size.height * 0.58))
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

    private func cachedArtwork(_ url: URL) -> NSImage? {
        ArtworkCache.shared.cached(url, size: size)
            ?? (size == .feature ? ArtworkCache.shared.cached(url, size: .card) : nil)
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
