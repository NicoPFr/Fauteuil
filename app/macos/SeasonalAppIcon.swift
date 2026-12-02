import AppKit
import SwiftUI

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
        let renderer = ImageRenderer(content: IconArtwork(season: season).frame(width: 128, height: 128))
        renderer.scale = 4
        guard let pixels = renderer.cgImage else { return nil }
        let image = NSImage(cgImage: pixels, size: NSSize(width: 128, height: 128))
        cache.setObject(image, forKey: key)
        return image
    }
}

private struct IconArtwork: View {
    let season: CinemaSeason

    var body: some View {
        let silhouette = RoundedRectangle(cornerRadius: 27, style: .continuous)
        let cloth = season == .noel ? Color(red: 0.10, green: 0.32, blue: 0.24) : season.palette.cloth
        ZStack {
            silhouette.fill(season.palette.ink).shadow(color: .black.opacity(0.55), radius: 3, y: 3)
            Canvas { context, _ in
                let face = silhouette.path(in: CGRect(x: 0, y: 0, width: 110, height: 110))
                context.fill(face, with: .linearGradient(Gradient(colors: [cloth, season.palette.ink, .black]),
                                                         startPoint: CGPoint(x: 15, y: 0), endPoint: CGPoint(x: 87, y: 115)))
                decorations(context)
                chair(context)
            }
            .clipShape(silhouette)
            silhouette.strokeBorder(season.palette.metal.opacity(0.58), lineWidth: 1.5)
        }
        .frame(width: 110, height: 110)
    }

    // Keep recognizable shapes in the corners so they survive reduction to Dock size.
    private func decorations(_ context: GraphicsContext) {
        let ribbon = season.palette.ribbon
        let metal = season.palette.metal
        let ornaments: [(x: CGFloat, y: CGFloat, size: CGFloat, angle: Double)] = switch season {
        case .hiver: [(18, 19, 24, 0), (93, 34, 20, 15), (90, 12, 14, 12)]
        case .printemps: [(18, 31, 24, -12), (91, 18, 24, 18), (101, 42, 13, 30)]
        case .paques: [(19, 32, 25, -24), (93, 19, 23, 24)]
        case .ete: [(85, 23, 36, 0)]
        case .musique: [(17, 26, 24, -15), (95, 29, 22, 16)]
        case .automne: [(19, 23, 26, -20), (93, 31, 25, 28), (96, 11, 12, 45)]
        case .halloween: [(19, 32, 28, -6), (92, 23, 24, 10)]
        case .noel: [(18, 28, 27, -10), (91, 27, 24, 12)]
        case .reveillon: [(19, 22, 26, 10), (93, 32, 28, 12), (92, 10, 12, 0)]
        }
        var ribbonPath = Path()
        ribbonPath.move(to: CGPoint(x: -2, y: 41))
        ribbonPath.addQuadCurve(to: CGPoint(x: 112, y: 22), control: CGPoint(x: 35, y: 1))
        context.stroke(ribbonPath, with: .color(metal.opacity(0.42)), lineWidth: 1.3)
        for (x, y, d) in [(12.0, 52.0, 2.8), (17, 8, 3.4), (33, 17, 3.4), (71, 8, 3), (83, 13, 2.2), (102, 47, 3.1)] {
            context.fill(Circle().path(in: CGRect(x: x, y: y, width: d, height: d)), with: .color(ribbon.opacity(0.78)))
        }
        for mark in ornaments {
            var layer = context
            layer.translateBy(x: mark.x, y: mark.y)
            layer.rotate(by: .degrees(mark.angle))
            let rect = CGRect(x: -mark.size / 2, y: -mark.size / 2, width: mark.size, height: mark.size)
            let emblem = SeasonEmblem(season: season).path(in: rect)
            layer.stroke(emblem, with: .color(ribbon), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
    }

    private func chair(_ context: GraphicsContext) {
        let velvet = Color(red: 0.76, green: 0.095, blue: 0.15)
        let edge = Color(red: 0.99, green: 0.40, blue: 0.34)
        let shade = Color(red: 0.44, green: 0.04, blue: 0.095)
        func trim(_ rect: CGRect, _ radius: CGFloat, from top: Color, to bottom: Color) {
            let path = RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect)
            context.fill(path, with: .linearGradient(Gradient(colors: [top, bottom]),
                                                     startPoint: CGPoint(x: rect.midX, y: rect.minY),
                                                     endPoint: CGPoint(x: rect.midX, y: rect.maxY)))
        }
        context.fill(Ellipse().path(in: CGRect(x: 15, y: 87, width: 80, height: 11)), with: .color(.black.opacity(0.52)))
        for x in [25.0, 77.0] {
            trim(CGRect(x: x, y: 85, width: 8, height: 9), 2, from: .brown, to: season.palette.metal)
        }
        trim(CGRect(x: 27, y: 23, width: 56, height: 63), 17, from: edge, to: shade)
        trim(CGRect(x: 31, y: 28, width: 48, height: 50), 13, from: velvet, to: shade)
        trim(CGRect(x: 39, y: 32, width: 32, height: 2), 1, from: edge.opacity(0.9), to: .clear)
        trim(CGRect(x: 21, y: 66, width: 68, height: 21), 6, from: edge, to: shade)
        trim(CGRect(x: 29, y: 71, width: 52, height: 4), 2, from: edge.opacity(0.8), to: velvet)
        for x in [16.0, 78.0] {
            trim(CGRect(x: x, y: 59, width: 16, height: 28), 5, from: edge, to: shade)
            trim(CGRect(x: x - 1, y: 60, width: 18, height: 6), 3, from: edge, to: velvet)
        }
    }
}
