import SwiftUI

struct SeasonEmblem: Shape {
    let season: CinemaSeason

    func path(in rect: CGRect) -> Path {
        var drawing = Path()
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        func move(_ x: CGFloat, _ y: CGFloat) { drawing.move(to: point(x, y)) }
        func line(_ x: CGFloat, _ y: CGFloat) { drawing.addLine(to: point(x, y)) }
        func curve(_ x: CGFloat, _ y: CGFloat, _ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) {
            drawing.addCurve(to: point(x, y), control1: point(a, b), control2: point(c, d))
        }
        func oval(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
            drawing.addEllipse(in: CGRect(x: x, y: y, width: w, height: h))
        }
        func rays(_ count: Int, start: CGFloat, end: CGFloat, forked: Bool = false) {
            for index in 0..<count {
                let angle = CGFloat(index) * 2 * .pi / CGFloat(count) - .pi / 2
                let x = cos(angle), y = sin(angle)
                move(0.5 + x * start, 0.5 + y * start)
                line(0.5 + x * end, 0.5 + y * end)
                if forked {
                    for side in [-1.0, 1.0] {
                        move(0.5 + x * end * 0.62, 0.5 + y * end * 0.62)
                        line(0.5 + x * end * 0.82 - y * side * 0.09, 0.5 + y * end * 0.82 + x * side * 0.09)
                    }
                }
            }
        }

        switch season {
        case .hiver:
            rays(6, start: 0.04, end: 0.38, forked: true)
            oval(0.44, 0.44, 0.12, 0.12)
        case .printemps:
            for petal in 0..<5 {
                let θ = CGFloat(petal) * 2 * .pi / 5
                let transform = CGAffineTransform(translationX: 0.5, y: 0.5).rotated(by: θ)
                var leaf = Path()
                leaf.move(to: point(0, -0.07))
                leaf.addCurve(to: point(0, -0.37), control1: point(-0.19, -0.19), control2: point(-0.12, -0.33))
                leaf.addCurve(to: point(0, -0.07), control1: point(0.12, -0.33), control2: point(0.19, -0.19))
                drawing.addPath(leaf, transform: transform)
            }
            oval(0.45, 0.45, 0.10, 0.10)
        case .paques:
            move(0.5, 0.08)
            curve(0.81, 0.63, 0.66, 0.08, 0.81, 0.40)
            curve(0.50, 0.90, 0.81, 0.80, 0.69, 0.90)
            curve(0.19, 0.63, 0.31, 0.90, 0.19, 0.80)
            curve(0.50, 0.08, 0.19, 0.40, 0.34, 0.08)
            move(0.22, 0.56); line(0.34, 0.46); line(0.50, 0.59); line(0.66, 0.46); line(0.78, 0.56)
            move(0.25, 0.72); curve(0.75, 0.72, 0.40, 0.79, 0.60, 0.79)
        case .ete:
            oval(0.28, 0.28, 0.44, 0.44)
            rays(10, start: 0.31, end: 0.41)
        case .musique:
            oval(0.15, 0.60, 0.26, 0.20)
            oval(0.58, 0.52, 0.26, 0.20)
            move(0.41, 0.68); line(0.41, 0.27); line(0.84, 0.16); line(0.84, 0.60)
            move(0.41, 0.39); line(0.84, 0.28)
        case .automne:
            move(0.19, 0.83)
            curve(0.82, 0.14, 0.07, 0.30, 0.49, 0.15)
            curve(0.19, 0.83, 0.91, 0.63, 0.52, 0.91)
            line(0.11, 0.91)
            move(0.19, 0.83); curve(0.72, 0.25, 0.42, 0.64, 0.54, 0.41)
            move(0.35, 0.68); line(0.32, 0.43)
            move(0.48, 0.55); line(0.72, 0.54)
            move(0.54, 0.48); line(0.52, 0.31)
        case .halloween:
            move(0.50, 0.31)
            curve(0.91, 0.55, 0.76, 0.18, 0.91, 0.34)
            curve(0.50, 0.82, 0.91, 0.77, 0.74, 0.87)
            curve(0.09, 0.55, 0.26, 0.87, 0.09, 0.77)
            curve(0.50, 0.31, 0.09, 0.34, 0.24, 0.18)
            move(0.48, 0.30); curve(0.57, 0.15, 0.47, 0.22, 0.51, 0.15)
            move(0.28, 0.55); line(0.36, 0.44); line(0.43, 0.55); line(0.28, 0.55)
            move(0.57, 0.55); line(0.65, 0.44); line(0.72, 0.55); line(0.57, 0.55)
            move(0.31, 0.66); curve(0.69, 0.66, 0.43, 0.76, 0.57, 0.76)
        case .noel:
            move(0.50, 0.10); line(0.70, 0.39); line(0.62, 0.39); line(0.78, 0.59)
            line(0.68, 0.59); line(0.86, 0.78); line(0.14, 0.78); line(0.32, 0.59)
            line(0.22, 0.59); line(0.38, 0.39); line(0.30, 0.39); line(0.50, 0.10)
            move(0.50, 0.78); line(0.50, 0.91)
            oval(0.46, 0.50, 0.08, 0.08)
        case .reveillon:
            move(0.5, 0.08); line(0.58, 0.35); line(0.87, 0.50); line(0.58, 0.60)
            line(0.5, 0.88); line(0.41, 0.60); line(0.13, 0.50); line(0.41, 0.35); line(0.5, 0.08)
            for (x, y) in [(0.23, 0.23), (0.77, 0.22), (0.24, 0.76), (0.76, 0.77)] {
                move(x - 0.033, y - 0.033); line(x + 0.033, y + 0.033)
            }
        }
        return drawing.applying(CGAffineTransform(translationX: rect.minX, y: rect.minY)
            .scaledBy(x: rect.width, y: rect.height))
    }
}

struct SeasonalSeal: View {
    let season: CinemaSeason
    var size: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(season.palette.ink.opacity(0.82))
            Circle().strokeBorder(season.palette.metal.opacity(0.80), lineWidth: 1)
            Circle().strokeBorder(season.palette.metal.opacity(0.36), lineWidth: 1).padding(4)
            SeasonEmblem(season: season)
                .stroke(season.palette.ribbon, style: StrokeStyle(lineWidth: size > 35 ? 1.5 : 1, lineCap: .round, lineJoin: .round))
                .padding(size * 0.16)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
