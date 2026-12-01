import SwiftUI

struct FeaturedView: View {
    @ObservedObject var model: CatalogueModel
    let videos: [Video]
    let width: CGFloat
    let windowHeight: CGFloat
    @State private var selected: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var wide: Bool { width >= 875 }
    private var height: CGFloat {
        if wide { return min(445, max(325, windowHeight * 0.44)) }
        return min(402, max(305, width * 0.65))
    }

    var body: some View {
        if let video = videos.first(where: { $0.id == selected }) ?? videos.first {
            ZStack(alignment: .bottomLeading) {
                ArtworkBackdrop(api: model.api, artwork: video.thumbnail, wide: wide)
                    .id(video.id)
                    .transition(.opacity)
                VStack(alignment: .leading, spacing: wide ? 14 : 10) {
                    Text(video.started ? "Reprendre la lecture" : "À l’affiche")
                        .textCase(.uppercase)
                        .font(.system(size: 10, weight: .bold)).tracking(2.5)
                        .foregroundStyle(CinemaPalette.copper)
                    Text(video.title)
                        .font(CinemaPalette.display(wide ? 76 : 53))
                        .tracking(wide ? -3 : -1.6).lineLimit(wide ? 2 : 3).minimumScaleFactor(0.65)
                        .shadow(color: .black.opacity(0.45), radius: 7, y: 3)
                        .accessibilityAddTraits(.isHeader)
                    MetadataLine(video: video, showChannel: false)
                    if let subtitle = video.remainingLabel, let progress = video.progress {
                        HStack(spacing: 10) {
                            PlaybackMeter(progress: progress).frame(width: 80)
                            Text(subtitle).font(.caption).foregroundStyle(CinemaPalette.light.opacity(0.79))
                        }
                    }
                    HStack(spacing: 9) {
                        primaryButton(video.started ? "Reprendre" : "Lire", icon: "play.fill") { model.play(video) }
                            .disabled(model.preparing)
                        Button { model.open(video) } label: { Label("Voir la fiche", systemImage: "info.circle") }
                            .buttonStyle(CinemaButtonStyle(prominent: false))
                    }
                }
                .frame(maxWidth: wide ? width * 0.57 : .infinity, alignment: .leading)
                .padding(wide ? 35 : 20)
                .padding(.bottom, wide || videos.count == 1 ? 0 : 25)
                if videos.count > 1 {
                    chooser(active: video.id)
                        .padding(.horizontal, wide ? 24 : 20)
                        .padding(.bottom, wide ? 26 : 12)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: 15))
            .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(.white.opacity(0.13)).allowsHitTesting(false) }
            .task(id: video.id) { await model.api.warmPlayback(for: video) }
        }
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
                                RoundedRectangle(cornerRadius: 4).strokeBorder(video.id == id ? CinemaPalette.copper : .white.opacity(0.4),
                                                                                lineWidth: video.id == id ? 2 : 1)
                            }
                    } else {
                        Capsule().fill(video.id == id ? CinemaPalette.copper : .white.opacity(0.36))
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
