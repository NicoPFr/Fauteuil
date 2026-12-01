import SwiftUI

extension Video {
    var episodeLabel: String? {
        guard let episodeNumber else { return seasonNumber.map { "Saison \($0)" } }
        if let seasonNumber { return "Saison \(seasonNumber) · Épisode \(episodeNumber)" }
        return "Épisode \(episodeNumber)"
    }

    static func episodeOrder(_ left: Video, _ right: Video) -> Bool {
        if let lhs = left.seriesPosition, let rhs = right.seriesPosition, lhs != rhs { return lhs < rhs }
        let a = left.seasonNumber ?? Int.max, b = right.seasonNumber ?? Int.max
        if a != b { return a < b }
        let x = left.episodeNumber ?? Int.max, y = right.episodeNumber ?? Int.max
        if x != y { return x < y }
        let lhs = left.publishedAt ?? "", rhs = right.publishedAt ?? ""
        if lhs.isEmpty != rhs.isEmpty { return !lhs.isEmpty }
        if lhs != rhs { return lhs < rhs }
        let title = left.title.localizedStandardCompare(right.title)
        return title == .orderedSame ? left.id < right.id : title == .orderedAscending
    }

    static func suggestedEpisode(in videos: [Video]) -> Video? {
        if let current = videos.filter({ $0.started && $0.finishedAt == nil })
            .max(by: { ($0.progress?.updated ?? 0) < ($1.progress?.updated ?? 0) }) {
            return current
        }
        let ordered = videos.sorted(by: episodeOrder)
        return ordered.first { $0.finishedAt == nil } ?? ordered.first
    }
}

struct SeriesExperience: View {
    let collection: CollectionPage
    let api: CatalogueAPI
    let width: CGFloat
    @Binding var selectedSeason: Int?
    let preparing: Bool
    let viewingState: (Video) -> Video
    let back: () -> Void
    let play: (Video) -> Void
    let open: (Video) -> Void

    private var episodes: [Video] { collection.videos.map(viewingState).sorted(by: Video.episodeOrder) }
    private var suggested: Video? { Video.suggestedEpisode(in: episodes) }
    private var seasons: [Int: [Video]] { Dictionary(grouping: episodes) { $0.seasonNumber ?? Int.max } }
    private var wide: Bool { width >= 760 }

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            hero
            if let first = seasons.keys.min() {
                let selected = selectedSeason.flatMap { seasons[$0] == nil ? nil : $0 } ?? first
                HStack(spacing: 14) {
                    sectionHeading("Épisodes")
                    Spacer()
                    if seasons.count > 1 {
                        Picker("Saison", selection: Binding(get: { selected }, set: { selectedSeason = $0 })) {
                            ForEach(seasons.keys.sorted(), id: \.self) { season in
                                Text(season == Int.max ? "Sans saison indiquée" : "Saison \(season)").tag(season)
                            }
                        }.fixedSize()
                    } else if selected != Int.max {
                        Text("Saison \(selected)").font(.callout.weight(.medium)).foregroundStyle(CinemaPalette.quiet)
                    }
                }
                LazyVStack(spacing: 7) {
                    ForEach(seasons[selected] ?? []) { video in
                        EpisodeRow(video: video, api: api, preferred: video.id == suggested?.id,
                                   wide: wide, play: { play(video) }, open: { open(video) })
                            .disabled(preparing)
                            .id("video:" + video.id)
                    }
                }
            }
        }
    }

    private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            ArtworkBackdrop(api: api, artwork: suggested?.thumbnail ?? episodes.first?.thumbnail, wide: wide)
            VStack(alignment: .leading, spacing: 9) {
                Button("Retour", systemImage: "chevron.left", action: back)
                    .buttonStyle(CinemaButtonStyle(prominent: false))
                    .keyboardShortcut(.escape, modifiers: [])
                Spacer(minLength: 10)
                Text(collection.title).font(CinemaPalette.display(wide ? 66 : 43))
                    .tracking(wide ? -2 : -1).lineLimit(2).minimumScaleFactor(0.58)
                    .accessibilityAddTraits(.isHeader)
                if let channel = suggested?.channel, !channel.isEmpty {
                    Text(channel).font(.callout).foregroundStyle(CinemaPalette.quiet)
                }
                if let suggested {
                    if let label = suggested.episodeLabel {
                        Text(label + " · " + suggested.title).font(.callout.weight(.medium)).lineLimit(1)
                    } else {
                        Text(suggested.title).font(.callout.weight(.medium)).lineLimit(1)
                    }
                    if let remaining = suggested.remainingLabel {
                        Text(remaining).font(.caption).foregroundStyle(CinemaPalette.quiet)
                    }
                    primaryButton(suggested.started ? "Reprendre" : "Lire l’épisode", icon: "play.fill") { play(suggested) }
                        .disabled(preparing)
                }
            }
            .frame(maxWidth: wide ? width * 0.63 : .infinity, alignment: .leading)
            .padding(wide ? 28 : 16)
        }
        .frame(height: wide ? 335 : 295)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(CinemaPalette.line).allowsHitTesting(false) }
    }
}

private struct EpisodeRow: View {
    let video: Video
    let api: CatalogueAPI
    let preferred: Bool
    let wide: Bool
    let play: () -> Void
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: wide ? 15 : 10) {
            Button(action: play) {
                Cover(api: api, path: video.thumbnail)
                    .frame(width: wide ? 140 : 84, height: wide ? 78 : 48)
                    .overlay(alignment: .bottom) {
                        if let progress = video.progress, video.viewingState == .inProgress { PlaybackMeter(progress: progress) }
                    }
                    .overlay {
                        Image(systemName: "play.fill").font(.system(size: 12, weight: .bold))
                            .frame(width: 29, height: 29).background(.black.opacity(0.72), in: Circle())
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(video.started ? "Reprendre \(video.title)" : "Lire \(video.title)")
            Button(action: open) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        if let episode = video.episodeNumber {
                            Text("Épisode \(episode)").font(.caption.weight(.semibold)).foregroundStyle(CinemaPalette.copper)
                        }
                        Text(video.title).font(.system(size: wide ? 16 : 13, weight: .semibold)).lineLimit(2)
                        if wide, let description = video.description, !description.isEmpty {
                            Text(description).font(.caption).foregroundStyle(CinemaPalette.quiet).lineLimit(1)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if let duration = (video.viewingState == .inProgress ? video.remainingLabel : nil) ?? video.durationLabel {
                        Text(duration).font(.caption).foregroundStyle(CinemaPalette.quiet).lineLimit(1)
                    }
                    if let state = video.viewingState {
                        Image(systemName: state.symbol).foregroundStyle(CinemaPalette.quiet)
                            .accessibilityLabel(state.title)
                    }
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                        .frame(width: 20).accessibilityHidden(true)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Ouvre la fiche de l’épisode")
        }
        .padding(wide ? 9 : 7)
        .background(preferred ? CinemaPalette.selection : .white.opacity(hovering ? 0.09 : 0.035),
                    in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(preferred ? CinemaPalette.copper.opacity(0.3) : CinemaPalette.line) }
        .onHover { hovering = $0 }
    }
}
