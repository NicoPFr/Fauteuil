import AppKit
import AVFoundation
import ImageIO
import SwiftUI

@MainActor
enum SeasonImages {
    private static let images: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()

    static func image(_ season: CinemaSeason, small: Bool = false) -> NSImage? {
        let key = "\(season.rawValue)-\(small)" as NSString
        if let stored = images.object(forKey: key) { return stored }
        guard let url = Bundle.main.url(forResource: season.rawValue, withExtension: "jpg", subdirectory: "seasons"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: small ? 320 : 1280,
                kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        let image = NSImage(cgImage: pixels, size: .zero)
        images.setObject(image, forKey: key, cost: pixels.bytesPerRow * pixels.height)
        return image
    }
}

struct SeasonalBackdrop: View {
    enum Placement { case lobby, heading, caption, sidebar, thumbnail }

    var placement: Placement
    var animated = false
    @Environment(\.cinemaSeason) private var season
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.seasonalViewportHeight) private var viewportHeight

    var body: some View {
        GeometryReader { geometry in
            let visible = viewportHeight.map { height in
                let region = geometry.frame(in: .named("seasonal-catalogue"))
                return region.maxY > 0 && region.minY < height
            } ?? true
            ZStack {
                season.palette.ink
                if let artwork = SeasonImages.image(season, small: placement == .thumbnail || placement == .sidebar) {
                    Image(nsImage: artwork).resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .trailing)
                        .clipped()
                }
                shade
                if animated && visible && !reduceMotion && activeState == .key {
                    TimelineView(.animation(minimumInterval: 1.0 / 15.0)) { clock in
                        SeasonalGlints(season: season, time: clock.date.timeIntervalSinceReferenceDate)
                    }
                }
            }
        }
        .clipped()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private var shade: LinearGradient {
        let ink = season.palette.ink
        return switch placement {
        case .lobby:
            LinearGradient(colors: [ink.opacity(0.25), .clear], startPoint: .leading, endPoint: .center)
        case .heading:
            LinearGradient(stops: [
                .init(color: ink, location: 0), .init(color: ink.opacity(0.85), location: 0.39),
                .init(color: ink.opacity(0.25), location: 0.71), .init(color: .clear, location: 1),
            ], startPoint: .leading, endPoint: .trailing)
        case .caption:
            LinearGradient(stops: [
                .init(color: ink.opacity(0.98), location: 0), .init(color: ink.opacity(0.89), location: 0.30),
                .init(color: ink.opacity(0.62), location: 0.70), .init(color: ink.opacity(0.23), location: 1),
            ], startPoint: .bottomLeading, endPoint: .topTrailing)
        case .sidebar:
            LinearGradient(colors: [ink.opacity(0.12), ink.opacity(0.85)], startPoint: .topTrailing, endPoint: .bottomLeading)
        case .thumbnail:
            LinearGradient(colors: [ink.opacity(0.72), ink.opacity(0.35)], startPoint: .bottomLeading, endPoint: .topTrailing)
        }
    }
}

private struct SeasonalGlints: View {
    let season: CinemaSeason
    let time: Double

    var body: some View {
        Canvas { context, size in
            for index in 0..<18 {
                // Stable starting points keep the choreography independent of redraws.
                let i = Double(index)
                let seed = Double(index * 47 % 89) / 89
                let phase = (time * (0.035 + seed * 0.026) + i * 0.171).truncatingRemainder(dividingBy: 1)
                let fall: Double = [.ete, .musique, .halloween, .reveillon].contains(season) ? 1 - phase : phase
                let x = size.width * (0.36 + seed * 0.62) + sin(time * 0.43 + i) * 13
                let y = size.height * fall
                let intensity = pow(sin(.pi * phase), 2) * (0.22 + seed * 0.36)
                let radius = 1.1 + 1.8 * seed
                var layer = context
                layer.opacity = intensity
                if index % 4 == 0 {
                    let span = 8.0 + 8.0 * seed
                    layer.translateBy(x: x, y: y)
                    layer.rotate(by: .radians(time * 0.22 + i))
                    layer.stroke(SeasonEmblem(season: season).path(in: CGRect(x: -span / 2, y: -span / 2, width: span, height: span)),
                                 with: .color(season.palette.ribbon), lineWidth: 0.8)
                } else {
                    layer.fill(Circle().path(in: CGRect(x: x, y: y, width: radius, height: radius)),
                               with: .color(season.palette.ribbon))
                }
            }
        }
    }
}

struct StageOrnaments: View {
    @Environment(\.cinemaSeason) private var season

    var body: some View {
        Canvas { context, size in
            let edge: CGFloat = 7
            let span: CGFloat = min(23, size.width * 0.10)
            for vertical in [false, true] {
                for horizontal in [false, true] {
                    var layer = context
                    layer.translateBy(x: horizontal ? size.width - edge : edge, y: vertical ? size.height - edge : edge)
                    layer.scaleBy(x: horizontal ? -1 : 1, y: vertical ? -1 : 1)
                    var corner = Path()
                    corner.move(to: CGPoint(x: 0, y: span))
                    corner.addQuadCurve(to: CGPoint(x: span, y: 0), control: CGPoint(x: 4, y: 4))
                    corner.move(to: CGPoint(x: 3, y: span * 0.63))
                    corner.addQuadCurve(to: CGPoint(x: span * 0.63, y: 3), control: CGPoint(x: 5, y: 5))
                    layer.stroke(corner, with: .color(season.palette.metal.opacity(0.65)), lineWidth: 0.85)
                    layer.fill(Circle().path(in: CGRect(x: 2, y: 2, width: 3, height: 3)),
                               with: .color(season.palette.ribbon.opacity(0.9)))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

@MainActor
final class CinemaAtmosphere: ObservableObject {
    static let soundSetting = "seasonalEntranceSound"
    @Published private(set) var season = CinemaSeason.forDate()
    private var entrancePlayed = false
    private var sound: AVAudioPlayer?

    func advanceCalendar(forceIcon: Bool = false) {
        let next = CinemaSeason.forDate()
        guard next != season || forceIcon else { return }
        season = next
        if let icon = dockIcon() { NSApp.applicationIconImage = icon }
    }

    func playEntrance() {
        guard !entrancePlayed, NSApp.isActive else { return }
        entrancePlayed = true
        let enabled = UserDefaults.standard.object(forKey: Self.soundSetting) as? Bool ?? true
        guard enabled, let url = Bundle.main.url(forResource: season.rawValue, withExtension: "m4a", subdirectory: "seasons"),
              let player = try? AVAudioPlayer(contentsOf: url) else { return }
        sound = player
        player.volume = 0.44
        player.play()
    }

    func stopSound() {
        sound?.stop()
        sound = nil
    }

    private func dockIcon() -> NSImage? {
        guard let base = NSImage(named: NSImage.Name("Fauteuil")) else { return nil }
        let size = NSSize(width: 512, height: 512)
        let image = NSImage(size: size)
        image.lockFocus()
        defer { image.unlockFocus() }
        base.draw(in: CGRect(origin: .zero, size: size))
        guard let context = NSGraphicsContext.current?.cgContext else { return nil }
        let medallion = CGRect(x: 344, y: 54, width: 126, height: 126)
        context.setFillColor(NSColor(season.palette.ink).cgColor)
        context.fillEllipse(in: medallion)
        context.setStrokeColor(NSColor(season.palette.metal).cgColor)
        context.setLineWidth(4)
        context.strokeEllipse(in: medallion.insetBy(dx: 4, dy: 4))
        context.strokeEllipse(in: medallion.insetBy(dx: 12, dy: 12))
        let etching = medallion.insetBy(dx: 19, dy: 19)
        context.translateBy(x: 0, y: etching.midY * 2)
        context.scaleBy(x: 1, y: -1)
        context.addPath(SeasonEmblem(season: season).path(in: etching).cgPath)
        context.setStrokeColor(NSColor(season.palette.ribbon).cgColor)
        context.setLineWidth(4)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.strokePath()
        return image
    }
}

struct CinemaSeasonWindow: View {
    @ObservedObject var model: CatalogueModel
    @ObservedObject var atmosphere: CinemaAtmosphere
    @AppStorage(CinemaAtmosphere.soundSetting) private var entranceSound = true

    var body: some View {
        CatalogueView(model: model)
            .environment(\.cinemaSeason, atmosphere.season)
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in atmosphere.advanceCalendar() }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in atmosphere.advanceCalendar() }
            .onChange(of: model.openingVideo?.id) { if $0 != nil { atmosphere.stopSound() } }
            .onChange(of: entranceSound) { if !$0 { atmosphere.stopSound() } }
    }
}
