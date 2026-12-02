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

    var context: String {
        fromSubscriptions ? "Vues publiques des dernières vidéos de tes chaînes"
            : "Sélection YouTube · Musique, cinéma et jeux vidéo"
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
    @Environment(\.cinemaSeason) private var season

    var body: some View {
        if !programme.videos.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                let entries = programme.videos.enumerated().map { Entry(rank: $0.offset + 1, video: $0.element) }
                Shelf(title: programme.title, items: entries, cardWidth: 212) { entry in
                    card(entry)
                }
                Text(programme.context).font(.caption).foregroundStyle(CinemaPalette.quiet)
            }
        }
    }

    private func card(_ entry: Entry) -> some View {
        Button { open(entry.video) } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .center, spacing: 0) {
                    Text("\(entry.rank)").font(CinemaPalette.display(entry.rank == 10 ? 48 : 67))
                        .tracking(-3)
                        .foregroundStyle(season.palette.metal)
                        .frame(width: 62)
                    Cover(api: api, path: entry.video.thumbnail)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .overlay {
                            RoundedRectangle(cornerRadius: 5).strokeBorder(season.palette.metal.opacity(0.35))
                        }
                }
                Text(entry.video.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                if programme.fromSubscriptions, let views = entry.video.viewCount {
                    Text("\(views.formatted(.number.notation(.compactName))) vues")
                        .font(.caption).foregroundStyle(CinemaPalette.quiet)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Numéro \(entry.rank), \(entry.video.title)")
        .help(entry.video.title)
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
