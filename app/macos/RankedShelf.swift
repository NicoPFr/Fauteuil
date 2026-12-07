import AppKit
import CoreText
import SwiftUI

struct RankedProgramme {
    let videos: [Video]
    let fromSubscriptions: Bool

    init(subscriptions: [Video], trends: [Video]) {
        let sorted = subscriptions.filter { ($0.viewCount ?? 0) > 0 }.sorted {
            let first = $0.viewCount ?? 0, second = $1.viewCount ?? 0
            return first == second ? $0.id < $1.id : first > second
        }
        fromSubscriptions = !sorted.isEmpty
        var known = Set<String>()
        videos = Array((fromSubscriptions ? sorted : trends)
            .filter { known.insert($0.sourceId ?? $0.id).inserted }.prefix(10))
    }

    var title: String {
        if fromSubscriptions { return videos.count == 10 ? "Top 10 de tes abonnements" : "Les plus vues de tes abonnements" }
        return videos.count == 10 ? "Top 10 YouTube en France" : "Tendances YouTube en France"
    }

    var context: String? {
        fromSubscriptions ? nil : "Sélection YouTube · Musique, cinéma et jeux vidéo"
    }
}

struct RankedShelf: View {
    private struct Entry: Identifiable {
        let rank: Int
        let video: Video
        var id: String { video.id }
    }

    let programme: RankedProgramme
    let api: CatalogueAPI
    let open: (Video) -> Void
    @Environment(\.catalogueWidth) private var viewport

    private var cardWidth: CGFloat { min(312, max(180, (viewport - 12) / 2)) }

    var body: some View {
        if !programme.videos.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                let entries = programme.videos.enumerated().map { Entry(rank: $0.offset + 1, video: $0.element) }
                Shelf(title: programme.title, items: entries, cardWidth: cardWidth, activate: { open($0.video) }) { entry, action in
                    RankedCard(rank: entry.rank, width: cardWidth, video: entry.video, api: api,
                               views: programme.fromSubscriptions ? entry.video.viewCount : nil, open: action)
                }
                if let context = programme.context {
                    Text(context).font(.caption).foregroundStyle(CinemaPalette.quiet)
                }
            }
        }
    }
}

private struct RankedCard: View {
    let rank: Int
    let width: CGFloat
    let video: Video
    let api: CatalogueAPI
    let views: Int64?
    let open: () -> Void
    @Environment(\.cinemaSeason) private var season
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 7) {
                poster
                CatalogueCardTitle(text: video.title, uniformHeight: true)
                if let views {
                    Text("\(views.formatted(.number.notation(.compactName))) vues")
                        .font(.caption).foregroundStyle(CinemaPalette.quiet)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Numéro \(rank), \(video.title)")
        .accessibilityValue(views.map { "\($0.formatted()) vues" } ?? "")
        .help(video.title)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: hovered)
        .onHover { hovered = $0 }
    }

    private var poster: some View {
        let aspect = 16.0 / 9
        let height = width / (aspect + 0.76)
        let coverWidth = height * aspect
        let overlap = height * 0.20
        let numeralWidth = width - coverWidth + overlap
        let frame = RoundedRectangle(cornerRadius: 6)
        return Cover(api: api, path: video.thumbnail)
            .frame(width: coverWidth, height: height)
            .scaleEffect(hovered && !reduceMotion ? 1.035 : 1)
            .clipShape(frame)
            .overlay { frame.strokeBorder(season.palette.ribbon.opacity(hovered ? 0.76 : 0.17)) }
            .mask {
                LinearGradient(colors: [.clear, .black], startPoint: .leading,
                               endPoint: UnitPoint(x: overlap * 1.6 / coverWidth, y: 0.5))
            }
            .frame(width: width, alignment: .trailing)
            .overlay(alignment: .leading) {
                RankedNumeral(rank: rank, fadeStart: (numeralWidth - overlap) / numeralWidth, palette: season.palette)
                    .frame(width: numeralWidth, height: height)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

private struct RankedNumeral: View {
    let rank: Int
    let fadeStart: CGFloat
    let palette: CinemaSeason.Palette

    var body: some View {
        LinearGradient(colors: [palette.ribbon, palette.metal], startPoint: .top, endPoint: .bottom)
            .mask(glyphs)
            .mask {
                LinearGradient(colors: [.black, .clear],
                               startPoint: UnitPoint(x: fadeStart, y: 0.5), endPoint: .trailing)
            }
    }

    private var glyphs: some View {
        let font = NSFont.systemFont(ofSize: 100, weight: .black)
        let string = NSAttributedString(string: rank.formatted(), attributes: [.font: font, .kern: -4])
        let line = CTLineCreateWithAttributedString(string)
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        return Canvas { context, size in
            // Fit the visible glyphs so 10 stays the same height as the single digits.
            guard bounds.width > 0, bounds.height > 0 else { return }
            let verticalScale = size.height / bounds.height
            let horizontalScale = min(verticalScale, size.width / bounds.width)
            context.withCGContext { graphics in
                graphics.translateBy(x: size.width - bounds.maxX * horizontalScale,
                                     y: bounds.maxY * verticalScale)
                graphics.scaleBy(x: horizontalScale, y: -verticalScale)
                graphics.textPosition = .zero
                CTLineDraw(line, graphics)
            }
        }
    }
}

struct NewEpisodesShelf: View {
    @ObservedObject var center: EpisodeAlertCenter
    let api: CatalogueAPI
    let open: (EpisodeAlert) -> Void

    var body: some View {
        Shelf(title: "Nouveaux épisodes", items: center.unread, cardWidth: 208, activate: open) { alert, action in
            let subtitle = [alert.seriesTitle, alert.video.episodeLabel].compactMap { $0 }.joined(separator: " · ")
            CoverButton(api: api, title: alert.video.title, subtitle: subtitle, path: alert.video.thumbnail, action: action)
        }
    }
}
