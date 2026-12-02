import SwiftUI

struct FeaturedView: View {
    @ObservedObject var model: CatalogueModel
    let videos: [Video]
    let width: CGFloat
    let windowHeight: CGFloat
    let openDetails: (Video) -> Void
    @State private var selected: String?
    @Namespace private var filmstrip
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.cinemaSeason) private var season

    private var wide: Bool { width >= 830 }
    private var pictureHeight: CGFloat { min(510, max(335, windowHeight * 0.60)) }

    var body: some View {
        if let video = videos.first(where: { $0.id == selected }) ?? videos.first {
            FilmFeature(api: model.api, artwork: video.thumbnail, width: width, pictureHeight: pictureHeight) {
                VStack(alignment: .leading, spacing: 15) {
                    caption(video)
                    if videos.count > 1 { chooser(active: video.id).padding(.top, 5) }
                }
            }
            .task(id: video.id) { await model.api.warmPlayback(for: video) }
        }
    }

    private func caption(_ video: Video) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 9) {
                SeasonalSeal(season: season, size: 25)
                Text(video.viewingState == .inProgress ? "Reprendre la lecture" : "À l’affiche")
                    .textCase(.uppercase)
                    .font(.system(size: 10, weight: .semibold)).tracking(2.8)
            }
            .foregroundStyle(season.palette.ribbon)
            VStack(alignment: .leading, spacing: 10) {
                CinemaHeadline(text: video.title, style: .feature, maxLines: 4)
                MetadataLine(video: video)
                if video.viewingState == .inProgress, let subtitle = video.remainingLabel, let progress = video.progress {
                    HStack(spacing: 10) {
                        PlaybackMeter(progress: progress).frame(width: 80)
                        Text(subtitle).font(.caption).foregroundStyle(CinemaPalette.quiet)
                    }
                }
            }
            .id(video.id)
            .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 8)))
            HStack(spacing: 9) {
                ProjectionPlayButton(title: video.viewingState == .inProgress ? "Reprendre" : "Lire") { model.play(video) }
                    .disabled(model.preparing)
                Button("Voir la fiche") { openDetails(video) }
                    .buttonStyle(CinemaButtonStyle(prominent: false))
            }
            .padding(.top, 5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func chooser(active id: String) -> some View {
        HStack(spacing: 7) {
            ForEach(videos) { video in
                Button {
                    withAnimation(reduceMotion ? nil : .timingCurve(0.23, 0.68, 0.24, 1, duration: 0.52)) { selected = video.id }
                } label: {
                    VStack(spacing: 3) {
                        Cover(api: model.api, path: video.thumbnail)
                            .frame(width: wide ? 74 : 62, height: wide ? 41 : 35)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                            .opacity(video.id == id ? 1 : 0.66)
                            .overlay {
                                RoundedRectangle(cornerRadius: 5).strokeBorder(.white.opacity(0.14))
                            }
                        Color.clear.frame(width: wide ? 74 : 62, height: 3)
                            .overlay {
                                if video.id == id {
                                    Capsule().fill(season.palette.ribbon)
                                        .shadow(color: season.palette.metal, radius: 5)
                                        .matchedGeometryEffect(id: "projection-light", in: filmstrip)
                                }
                            }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(video.title)
                .accessibilityLabel("Mettre en avant « \(video.title) »")
                .accessibilityAddTraits(video.id == id ? .isSelected : [])
            }
        }
    }
}

struct MetadataLine: View {
    let video: Video
    var showChannel = true

    var body: some View {
        let channel = showChannel ? video.channel.map(CinemaCopy.label) : nil
        let facts = [video.genre.map(CinemaCopy.label), video.durationLabel].compactMap { $0 }.filter { !$0.isEmpty }
        let summary = ([channel].compactMap { $0 }.filter { !$0.isEmpty } + facts).joined(separator: " · ")
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if !summary.isEmpty {
                ViewThatFits(in: .horizontal) {
                    Text(summary).fixedSize()
                    VStack(alignment: .leading, spacing: 2) {
                        if let channel, !channel.isEmpty { Text(channel).lineLimit(2) }
                        if !facts.isEmpty { Text(facts.joined(separator: " · ")).lineLimit(2) }
                    }.fixedSize(horizontal: false, vertical: true)
                }
            }
            if video.offline {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(CinemaPalette.copper)
                    .accessibilityLabel("Disponible hors ligne").help("Disponible hors ligne")
            }
        }.font(.subheadline.weight(.medium)).foregroundStyle(CinemaPalette.quiet)
    }
}

struct PlaybackMeter: View {
    let progress: Video.Progress
    var body: some View {
        let fraction = progress.duration > 0 ? min(1, max(0, progress.current / progress.duration)) : 0
        GeometryReader { geometry in
            Capsule().fill(.white.opacity(0.26))
                .overlay(alignment: .leading) {
                    Capsule().fill(CinemaPalette.copper).frame(width: geometry.size.width * fraction)
                }
        }
        .frame(height: 3)
        .accessibilityLabel("Progression de la lecture")
        .accessibilityValue(fraction.formatted(.percent.precision(.fractionLength(0))))
    }
}

struct OfflineDownloadProgress: View {
    let percentage: Double?
    var body: some View {
        Group {
            if let percentage, percentage.isFinite {
                ProgressView(value: percentage, total: 100) { Text("\(Int(percentage)) %") }
                    .accessibilityLabel("Téléchargement hors ligne")
            } else { ProgressView().controlSize(.small).accessibilityLabel("Téléchargement hors ligne") }
        }
        .frame(maxWidth: 250)
        .accessibilityElement(children: .combine)
    }
}
