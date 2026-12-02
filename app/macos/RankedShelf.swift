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

    private var cardWidth: CGFloat { min(224, max(180, (viewport - 12) / 2)) }

    var body: some View {
        if !programme.videos.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                let entries = programme.videos.enumerated().map { Entry(rank: $0.offset + 1, video: $0.element) }
                Shelf(title: programme.title, items: entries, cardWidth: cardWidth) { entry in
                    RankedCard(rank: entry.rank, video: entry.video, api: api,
                               views: programme.fromSubscriptions ? entry.video.viewCount : nil,
                               open: { open(entry.video) })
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
                Text(video.title).font(.system(size: 14, weight: .semibold)).lineLimit(2, reservesSpace: true)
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
        let frame = RoundedRectangle(cornerRadius: 6)
        return Cover(api: api, path: video.thumbnail)
            .aspectRatio(16 / 9, contentMode: .fit)
            .scaleEffect(hovered && !reduceMotion ? 1.035 : 1)
            .overlay(alignment: .bottomLeading) {
                Text(rank.formatted())
                    .font(CinemaPalette.title(27).monospacedDigit())
                    .foregroundStyle(season.palette.ribbon)
                    .frame(width: 38, height: 38)
                    .background(.black.opacity(0.83), in: Circle())
                    .overlay { Circle().strokeBorder(season.palette.metal.opacity(0.74)) }
                    .shadow(color: .black.opacity(0.65), radius: 5, y: 1)
                    .padding(8)
                    .accessibilityHidden(true)
            }
            .clipShape(frame)
            .overlay { frame.strokeBorder(season.palette.ribbon.opacity(hovered ? 0.76 : 0.17)) }
    }
}

struct NewEpisodesShelf: View {
    @ObservedObject var center: EpisodeAlertCenter
    let api: CatalogueAPI
    let open: (EpisodeAlert) -> Void

    var body: some View {
        Shelf(title: "Nouveaux épisodes", items: center.unread, cardWidth: 208) { alert in
            let subtitle = [alert.seriesTitle, alert.video.episodeLabel].compactMap { $0 }.joined(separator: " · ")
            CoverButton(api: api, title: alert.video.title, subtitle: subtitle, path: alert.video.thumbnail) {
                open(alert)
            }
        }
    }
}
