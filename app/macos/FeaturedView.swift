import SwiftUI

struct FeaturedView: View {
    @ObservedObject var model: CatalogueModel
    let videos: [Video]
    let width: CGFloat
    let windowHeight: CGFloat
    @State private var selected: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.cinemaSeason) private var season

    private var wide: Bool { width >= 830 }
    private var pictureHeight: CGFloat { min(380, max(260, windowHeight * 0.43)) }

    var body: some View {
        if let video = videos.first(where: { $0.id == selected }) ?? videos.first {
            VStack(alignment: .leading, spacing: 0) {
                if wide {
                    let captionWidth = min(440, width * 0.40)
                    HStack(spacing: 0) {
                        caption(video, minimumHeight: pictureHeight).frame(width: captionWidth)
                        Color.clear.frame(width: width - captionWidth).accessibilityHidden(true)
                    }
                    .background(alignment: .trailing) { still(video).frame(width: width - captionWidth) }
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        still(video).frame(height: min(260, max(160, width * 0.40)))
                        caption(video)
                    }
                }
                if videos.count > 1 {
                    Rectangle().fill(season.palette.metal.opacity(0.35)).frame(height: 1)
                    chooser(active: video.id).padding(.horizontal, 22).padding(.vertical, 10)
                }
            }
            .background(season.palette.ink)
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(season.palette.metal.opacity(0.54)).allowsHitTesting(false) }
            .task(id: video.id) { await model.api.warmPlayback(for: video) }
        }
    }

    private func still(_ video: Video) -> some View {
        Cover(api: model.api, path: video.thumbnail, size: .feature)
            .id(video.id)
            .transition(.opacity)
    }

    private func caption(_ video: Video, minimumHeight: CGFloat = 0) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 9) {
                Rectangle().frame(width: 24, height: 1)
                    .accessibilityHidden(true)
                Text(video.viewingState == .inProgress ? "Reprendre la lecture" : "À l’affiche")
                    .textCase(.uppercase)
                    .font(.system(size: 11, weight: .semibold)).tracking(2.0)
                Spacer(minLength: 2)
                SeasonalSeal(season: season, size: wide ? 39 : 30)
            }
            .foregroundStyle(season.palette.ribbon)
            Text(video.title)
                .font(CinemaPalette.display(wide ? 51 : 41))
                .tracking(-1.5).lineLimit(3).minimumScaleFactor(0.70)
                .accessibilityAddTraits(.isHeader)
            MetadataLine(video: video)
            if video.viewingState == .inProgress, let subtitle = video.remainingLabel, let progress = video.progress {
                HStack(spacing: 10) {
                    PlaybackMeter(progress: progress).frame(width: 80)
                    Text(subtitle).font(.caption).foregroundStyle(CinemaPalette.quiet)
                }
            }
            HStack(spacing: 9) {
                primaryButton(video.viewingState == .inProgress ? "Reprendre" : "Lire", icon: "play.fill") { model.play(video) }
                    .disabled(model.preparing)
                Button("Voir la fiche") { model.open(video) }
                    .buttonStyle(CinemaButtonStyle(prominent: false))
            }
            .padding(.top, 5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(wide ? 30 : 20)
        .frame(minHeight: minimumHeight)
        .background { SeasonalBackdrop(placement: .caption, animated: true) }
        .overlay { StageOrnaments() }
    }

    private func chooser(active id: String) -> some View {
        HStack(spacing: 8) {
            ForEach(videos) { video in
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) { selected = video.id }
                } label: {
                    if wide {
                        Cover(api: model.api, path: video.thumbnail)
                            .frame(width: 61, height: 36)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .overlay {
                                RoundedRectangle(cornerRadius: 4).strokeBorder(video.id == id ? season.palette.ribbon : .white.opacity(0.4),
                                                                                lineWidth: video.id == id ? 2 : 1)
                            }
                    } else {
                        Capsule().fill(video.id == id ? season.palette.ribbon : .white.opacity(0.36))
                            .frame(width: video.id == id ? 19 : 7, height: 5)
                            .frame(width: 25, height: 22)
                            .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
                .help(video.title)
                .accessibilityLabel("Mettre en avant « \(video.title) »")
                .accessibilityAddTraits(video.id == id ? .isSelected : [])
            }
        }
    }
}

struct ArtworkBackdrop: View {
    let api: CatalogueAPI
    let artwork: String?
    let wide: Bool

    var body: some View {
        GeometryReader { geometry in
            let base = CinemaPalette.background
            ZStack(alignment: .trailing) {
                LinearGradient(colors: [CinemaPalette.velvet, base], startPoint: .topLeading, endPoint: .bottomTrailing)
                Cover(api: api, path: artwork, size: .feature)
                    .frame(width: geometry.size.width * (wide ? 0.86 : 1), height: geometry.size.height)
                    .mask {
                        if wide {
                            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.49)],
                                           startPoint: .leading, endPoint: .trailing)
                        } else { Rectangle() }
                    }
                LinearGradient(stops: [
                    .init(color: base.opacity(wide ? 0.93 : 0.97), location: 0),
                    .init(color: base.opacity(wide ? 0.16 : 0.57), location: wide ? 0.45 : 0.50),
                    .init(color: .clear, location: 0.94)
                ], startPoint: .bottom, endPoint: .top)
            }
        }
        .accessibilityHidden(true)
    }
}

struct MetadataLine: View {
    let video: Video
    var showChannel = true

    var body: some View {
        let metadata = [showChannel ? video.channel : nil, video.genre, video.durationLabel]
            .compactMap { $0 }.filter { !$0.isEmpty }
        HStack(spacing: 9) {
            if !metadata.isEmpty { Text(metadata.joined(separator: "   ·   ")).lineLimit(2) }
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
