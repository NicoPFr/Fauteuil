import AppKit
import SwiftUI

@MainActor private enum ProjectionArtwork {
    static let velvet = Bundle.main.url(forResource: "velours-projection", withExtension: "jpg")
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
