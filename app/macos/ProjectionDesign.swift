import AppKit
import SwiftUI

@MainActor private enum ProjectionArtwork {
    static let velvet = Bundle.main.url(forResource: "velours-projection", withExtension: "jpg")
        .flatMap(NSImage.init(contentsOf:))
    static let foyer = Bundle.main.url(forResource: "foyer-fauteuil", withExtension: "jpg")
        .flatMap(NSImage.init(contentsOf:))
}

struct AuditoriumBackdrop: View {
    @Environment(\.cinemaSeason) private var season

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topTrailing) {
                CinemaPalette.background
                if let velvet = ProjectionArtwork.velvet {
                    Image(nsImage: velvet).resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                }
                RadialGradient(colors: [season.palette.cloth.opacity(0.43), .clear],
                               center: .topTrailing, startRadius: 0, endRadius: geometry.size.width * 0.75)
                LinearGradient(colors: [.clear, CinemaPalette.background], startPoint: .center, endPoint: .bottom)
            }
        }
        .accessibilityHidden(true).allowsHitTesting(false)
    }
}

struct FoyerBackdrop: View {
    @Environment(\.cinemaSeason) private var season

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                season.palette.ink
                if let photograph = ProjectionArtwork.foyer {
                    Image(nsImage: photograph).resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                }
                LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom)
            }
        }
        .mask {
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.53)],
                           startPoint: .top, endPoint: .bottom)
        }
        .accessibilityHidden(true).allowsHitTesting(false)
    }
}

struct FilmLight: Equatable {
    let red: Double
    let green: Double
    let blue: Double

    var color: Color { Color(red: red, green: green, blue: blue) }

    static func sample(_ image: NSImage) -> FilmLight? {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let side = 8
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let rendered = pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: side, height: side,
                                          bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.interpolationQuality = .medium
            context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard rendered else { return nil }
        // Pick the strongest color family rather than averaging bright titles into the scene light.
        var candidates = [(weight: Double, red: Double, green: Double, blue: Double)](repeating: (0, 0, 0, 0), count: 6)
        for offset in stride(from: 0, to: pixels.count, by: 4) where pixels[offset + 3] > 220 {
            let r = Double(pixels[offset]) / 255, g = Double(pixels[offset + 1]) / 255, b = Double(pixels[offset + 2]) / 255
            let strongest = max(r, g, b), weakest = min(r, g, b)
            let saturation = strongest - weakest
            guard saturation > 0.1, strongest > 0.19 else { continue }
            let family: Int
            if strongest == r { family = g > b ? 0 : 1 }
            else if strongest == g { family = r > b ? 2 : 3 }
            else { family = g > r ? 4 : 5 }
            let weight = saturation * saturation * strongest
            candidates[family].weight += weight
            candidates[family].red += weight * r
            candidates[family].green += weight * g
            candidates[family].blue += weight * b
        }
        guard let hue = candidates.max(by: { $0.weight < $1.weight }), hue.weight > 0 else { return nil }
        let peak = max(hue.red, hue.green, hue.blue)
        return FilmLight(red: 0.20 + 0.77 * hue.red / peak, green: 0.20 + 0.77 * hue.green / peak,
                         blue: 0.20 + 0.77 * hue.blue / peak)
    }
}

struct ProjectionSpill: View {
    let light: Color

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                RadialGradient(colors: [light.opacity(0.40), light.opacity(0.16), .clear], center: .init(x: 0.90, y: 0.47),
                               startRadius: 0, endRadius: max(size.width * 0.55, size.height * 0.73))
                Canvas { context, bounds in
                    var beam = Path()
                    beam.move(to: CGPoint(x: bounds.width * 0.03, y: bounds.height * 0.21))
                    beam.addLine(to: CGPoint(x: bounds.width * 0.91, y: bounds.height * 0.07))
                    beam.addQuadCurve(to: CGPoint(x: bounds.width * 0.98, y: bounds.height * 0.87),
                                      control: CGPoint(x: bounds.width * 1.07, y: bounds.height * 0.73))
                    beam.closeSubpath()
                    context.fill(beam, with: .linearGradient(Gradient(colors: [.clear, light.opacity(0.16), .clear]),
                                                             startPoint: CGPoint(x: bounds.width * 0.13, y: 0),
                                                             endPoint: CGPoint(x: bounds.width * 0.98, y: bounds.height * 0.81)))
                }.blur(radius: 13)
            }
        }
        .accessibilityHidden(true).allowsHitTesting(false)
    }
}

struct FilmPerforations: View {
    let light: Color

    var body: some View {
        Canvas { context, size in
            for x in stride(from: CGFloat(4), through: size.width - 4, by: 9) {
                let slot = RoundedRectangle(cornerRadius: 0.7).path(in: CGRect(x: x, y: 1.5, width: 4.5, height: 2.7))
                context.fill(slot, with: .color(light))
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

struct ProgrammeLink: View {
    let title: String
    let action: () -> Void
    @Environment(\.cinemaSeason) private var season
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Text(title)
                Image(systemName: "arrow.right").font(.system(size: 10, weight: .semibold))
                    .offset(x: hovered && !reduceMotion ? 3 : 0)
                    .accessibilityHidden(true)
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(hovered ? season.palette.ribbon : CinemaPalette.light)
            .padding(.horizontal, 12).frame(height: 39)
            .background(alignment: .bottomLeading) {
                LinearGradient(colors: [season.palette.metal.opacity(hovered ? 0.8 : 0.36), .clear],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(height: 1).padding(.bottom, 4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: hovered)
        .onHover { hovered = $0 }
    }
}

extension AnyTransition {
    static func projection(light: Color) -> AnyTransition {
        .asymmetric(insertion: .modifier(active: ProjectionReveal(amount: 0, light: light),
                                        identity: ProjectionReveal(amount: 1, light: light)),
                    removal: .opacity)
    }
}

private struct ProjectionReveal: ViewModifier, Animatable {
    var amount: CGFloat
    let light: Color

    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }

    func body(content: Content) -> some View {
        let progress = min(1, max(0, amount))
        content
            .scaleEffect(1 + (1 - progress) * 0.065, anchor: .trailing)
            .mask {
                GeometryReader { geometry in
                    let width = geometry.size.width
                    // The trailing light exposes the new image before the moving edge reaches the title.
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .white], startPoint: .leading, endPoint: .trailing)
                            .frame(width: width * 0.23)
                        Color.white.frame(width: width * 1.24)
                    }
                    .offset(x: width * (1 - progress * 1.24))
                }
            }
            .overlay {
                GeometryReader { geometry in
                    let width = geometry.size.width
                    LinearGradient(colors: [.clear, light.opacity(sin(Double.pi * Double(progress)) * 0.36), .clear],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: width * 0.27)
                        .rotationEffect(.degrees(-11))
                        .position(x: width * (1.1 - progress * 1.22), y: geometry.size.height / 2)
                }.blendMode(.screen).allowsHitTesting(false)
            }
    }
}

struct ProjectionPlayButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Text(title).lineLimit(1) }
            .buttonStyle(ProjectionPlayStyle())
    }
}

private struct ProjectionPlayStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Control(configuration: configuration) }

    private struct Control: View {
        let configuration: Configuration
        @Environment(\.cinemaSeason) private var season
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovered = false

        var body: some View {
            let lit = hovered && enabled
            let palette = season.palette
            HStack(spacing: 9) {
                ZStack {
                    Circle().fill(palette.ink)
                    Circle().trim(from: 0.12, to: lit ? 0.96 : 0.45)
                        .stroke(palette.metal, style: StrokeStyle(lineWidth: 1, lineCap: .round))
                        .rotationEffect(.degrees(lit ? 30 : -88))
                        .padding(2)
                    Image(systemName: "play.fill").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.ribbon).offset(x: 0.8)
                }
                .frame(width: 29, height: 29)
                .accessibilityHidden(true)
                configuration.label.font(.system(size: 14, weight: .semibold))
            }
            .foregroundStyle(palette.ink)
            .padding(.leading, 7).padding(.trailing, 17).frame(height: 43)
            .background {
                Capsule().fill(LinearGradient(colors: [Color.white.opacity(lit ? 0.95 : 0.79), palette.ribbon, palette.metal],
                                                startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .overlay { Capsule().strokeBorder(.white.opacity(lit ? 0.9 : 0.38)) }
            .shadow(color: palette.metal.opacity(lit ? 0.47 : 0.17), radius: lit ? 13 : 4, y: 2)
            .opacity(enabled ? 1 : 0.44)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.965 : 1)
            .contentShape(Capsule())
            .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.77), value: lit)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
            .onHover { hovered = $0 }
        }
    }
}
