import SwiftUI

private struct CatalogueWidthKey: EnvironmentKey { static let defaultValue: CGFloat = 640 }

extension EnvironmentValues {
    var catalogueWidth: CGFloat {
        get { self[CatalogueWidthKey.self] }
        set { self[CatalogueWidthKey.self] = newValue }
    }
}

struct Shelf<Item: Identifiable, Card: View>: View {
    let title: String
    let items: [Item]
    let cardWidth: CGFloat
    var browse: (() -> Void)? = nil
    @ViewBuilder let card: (Item) -> Card
    @State private var offset: CGFloat = 0
    @Namespace private var railSpace
    @Environment(\.catalogueWidth) private var viewport
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.cinemaSeason) private var season

    private let spacing: CGFloat = 12
    private var stride: CGFloat { cardWidth + spacing }
    private var overflow: CGFloat { max(0, CGFloat(items.count) * stride - spacing - viewport) }

    var body: some View {
        if !items.isEmpty {
            ScrollViewReader { scroll in
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        sectionHeading(title).lineLimit(2).layoutPriority(1)
                        LinearGradient(colors: [season.palette.metal.opacity(0.38), season.palette.metal.opacity(0.08), .clear],
                                       startPoint: .leading, endPoint: .trailing)
                            .frame(height: 1).frame(maxWidth: .infinity)
                            .accessibilityHidden(true)
                        if let browse {
                            Button("Tout afficher", action: browse)
                                .buttonStyle(.plain)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(CinemaPalette.copper)
                                .padding(.trailing, 3)
                        }
                        if overflow > 2 {
                            arrow("chevron.left", "Précédents", disabled: offset < 2) { page(-1, with: scroll) }
                            arrow("chevron.right", "Suivants", disabled: offset >= overflow - 2) { page(1, with: scroll) }
                        }
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: spacing) {
                            ForEach(items) { item in
                                card(item).frame(width: cardWidth).id(item.id)
                            }
                        }
                        .padding(.bottom, 3)
                        .background {
                            GeometryReader { geometry in
                                Color.clear.preference(key: ShelfOffset.self, value: -geometry.frame(in: .named(railSpace)).minX)
                            }
                        }
                    }
                    .coordinateSpace(name: railSpace)
                }
            }
            .onPreferenceChange(ShelfOffset.self) { offset = $0 }
        }
    }

    private func page(_ direction: Int, with proxy: ScrollViewProxy) {
        let delta = CGFloat(direction) * max(stride, floor(viewport / stride) * stride)
        let next = min(overflow, max(0, offset + delta))
        let destination = min(items.count - 1, Int((next / stride).rounded(.up)))
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
            proxy.scrollTo(items[destination].id, anchor: .leading)
        }
    }

    private func arrow(_ icon: String, _ action: String, disabled: Bool, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold))
                .frame(width: 29, height: 27)
                .background(.white.opacity(disabled ? 0.03 : 0.10), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.48 : 1)
        .accessibilityLabel(action + " dans " + title)
        .help(action)
    }
}

private struct ShelfOffset: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct ViewingBadge: View {
    let state: VideoViewingState

    var body: some View {
        Label(state.title, systemImage: state.symbol)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(Color.black.opacity(0.82), in: Capsule())
            .foregroundStyle(CinemaPalette.light)
    }
}

struct CoverButton: View {
    let api: CatalogueAPI
    let title: String
    let subtitle: String
    let path: String?
    var progress: Video.Progress?
    var duration: String?
    var viewingState: VideoViewingState?
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.libraryList) private var list
    @Environment(\.cinemaSeason) private var season
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            if list {
                HStack(spacing: 12) {
                    Cover(api: api, path: path).frame(width: 96, height: 54)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.callout.weight(.semibold)).lineLimit(1)
                        if !subtitle.isEmpty { Text(subtitle).font(.caption).foregroundStyle(CinemaPalette.quiet).lineLimit(1) }
                    }
                    Spacer(minLength: 8)
                    if let viewingState { ViewingBadge(state: viewingState).fixedSize() }
                    if let duration { Text(duration).font(.caption).foregroundStyle(CinemaPalette.quiet) }
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(CinemaPalette.quiet)
                }
                .padding(5).padding(.trailing, 10)
                .background(.white.opacity(hovering ? 0.10 : 0.04), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    Cover(api: api, path: path)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .scaleEffect(hovering && !reduceMotion ? 1.04 : 1)
                        .overlay {
                            LinearGradient(colors: [season.palette.ribbon.opacity(hovering ? 0.21 : 0), .clear, .clear],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
                                .blendMode(.screen).allowsHitTesting(false)
                        }
                        .overlay(alignment: .topLeading) {
                            if let viewingState { ViewingBadge(state: viewingState).padding(7).allowsHitTesting(false) }
                        }
                        .overlay(alignment: .bottomTrailing) {
                            if let duration {
                                Text(duration).font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6).padding(.vertical, 4)
                                    .background(.black.opacity(0.73), in: RoundedRectangle(cornerRadius: 4))
                                    .padding(7)
                            }
                        }
                        .overlay(alignment: .center) {
                            Image(systemName: "info")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(width: 34, height: 34)
                                .background(.black.opacity(0.78), in: Circle())
                                .overlay { Circle().strokeBorder(season.palette.ribbon.opacity(0.46)) }
                                .opacity(hovering ? 1 : 0).offset(y: hovering || reduceMotion ? 0 : 4)
                                .accessibilityHidden(true).allowsHitTesting(false)
                        }
                        .overlay(alignment: .bottom) {
                            if let progress, progress.duration > 0, progress.current > 5 { PlaybackMeter(progress: progress) }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .overlay {
                            RoundedRectangle(cornerRadius: 5)
                                .strokeBorder(season.palette.ribbon.opacity(hovering ? 0.75 : 0.15))
                        }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(CinemaPalette.light).lineLimit(2)
                        if !subtitle.isEmpty { Text(subtitle).font(.system(size: 11)).foregroundStyle(CinemaPalette.quiet).lineLimit(1) }
                    }
                    .padding(.horizontal, 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }.contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: hovering)
        .onHover { hovering = $0 }
        .help(title)
    }
}

struct ResumeShelfTile: View {
    let video: Video
    let api: CatalogueAPI
    let play: () -> Void
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: play) {
                VStack(alignment: .leading, spacing: 7) {
                    Cover(api: api, path: video.thumbnail)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .overlay {
                            Image(systemName: "play.fill")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(hovering ? CinemaPalette.background : CinemaPalette.light)
                                .frame(width: 35, height: 35)
                                .background(hovering ? CinemaPalette.light : .black.opacity(0.77), in: Circle())
                        }
                        .overlay(alignment: .bottom) {
                            if let progress = video.progress { PlaybackMeter(progress: progress) }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(hovering ? CinemaPalette.copper : CinemaPalette.line) }
                    Text(video.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    if let remaining = video.remainingLabel {
                        Text(remaining).font(.caption).foregroundStyle(CinemaPalette.quiet)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel("Reprendre \(video.title)")
            Button(action: open) {
                Image(systemName: "info.circle").font(.system(size: 14, weight: .semibold))
                    .frame(width: 29, height: 29)
                    .background(.black.opacity(0.75), in: Circle())
                    .contentShape(Circle())
            }.buttonStyle(.plain).accessibilityLabel("Fiche de \(video.title)").help("Voir la fiche")
                .padding(6)
        }.onHover { hovering = $0 }
    }
}
