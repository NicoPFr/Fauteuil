import AppKit
import SwiftUI

private struct CatalogueWidthKey: EnvironmentKey { static let defaultValue: CGFloat = 640 }

extension EnvironmentValues {
    var catalogueWidth: CGFloat {
        get { self[CatalogueWidthKey.self] }
        set { self[CatalogueWidthKey.self] = newValue }
    }
}

struct ShelfPaging {
    let count: Int
    let cardWidth: CGFloat
    let viewport: CGFloat
    let spacing: CGFloat = 12
    private let tolerance: CGFloat = 1

    var stride: CGFloat { cardWidth + spacing }
    var end: CGFloat { max(0, CGFloat(count) * stride - spacing - viewport) }

    func clamp(_ offset: CGFloat) -> CGFloat { min(end, max(0, offset)) }

    func firstVisible(at offset: CGFloat) -> Int {
        index(Int(ceil((clamp(offset) - tolerance) / stride)))
    }

    func encompasses(_ index: Int, at offset: CGFloat) -> Bool {
        let x = CGFloat(index) * stride
        return x >= clamp(offset) - tolerance && x + cardWidth <= clamp(offset) + viewport + tolerance
    }

    func page(from offset: CGFloat, forward: Bool) -> Int {
        if forward {
            let firstClipped = Int(floor((clamp(offset) + viewport + spacing + tolerance) / stride))
            return index(max(firstClipped, firstVisible(at: offset)))
        }
        let fullCards = max(1, Int(floor((viewport + spacing + tolerance) / stride)))
        return index(firstVisible(at: offset) - fullCards)
    }

    private func index(_ index: Int) -> Int { max(0, min(count - 1, index)) }
}

struct Shelf<Item: Identifiable, Card: View>: View {
    let title: String
    let items: [Item]
    let cardWidth: CGFloat
    let activate: (Item) -> Void
    var browse: (() -> Void)? = nil
    @ViewBuilder let card: (Item, @escaping () -> Void) -> Card
    @State private var offset: CGFloat = 0
    @State private var requestedOffset: CGFloat?
    @State private var visibleWidth: CGFloat = 0
    @State private var selectedID: Item.ID?
    @FocusState private var keyboardFocused: Bool
    @Namespace private var railSpace
    @Environment(\.catalogueWidth) private var viewport
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.cinemaSeason) private var season

    private var paging: ShelfPaging {
        ShelfPaging(count: items.count, cardWidth: cardWidth, viewport: visibleWidth > 0 ? visibleWidth : viewport)
    }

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
                        if paging.end > 1 {
                            let position = paging.clamp(requestedOffset ?? offset)
                            arrow("chevron.left", "Précédents", disabled: position <= 1) { page(forward: false, with: scroll) }
                            arrow("chevron.right", "Suivants", disabled: position >= paging.end - 1) { page(forward: true, with: scroll) }
                        }
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: paging.spacing) {
                            ForEach(items) { item in
                                card(item) { activate(item) }
                                    .frame(width: cardWidth)
                                    .overlay {
                                        if keyboardFocused && selectedID == item.id {
                                            RoundedRectangle(cornerRadius: 8)
                                                .strokeBorder(season.palette.ribbon, lineWidth: 2)
                                                .allowsHitTesting(false)
                                                .accessibilityHidden(true)
                                        }
                                    }
                                    .id(item.id)
                            }
                        }
                        .padding(.bottom, 3)
                        .onGeometryChange(for: CGFloat.self) { -$0.frame(in: .named(railSpace)).minX } action: { value in
                            offset = value
                            if let requestedOffset, abs(paging.clamp(value) - requestedOffset) <= 1 {
                                self.requestedOffset = nil
                            }
                        }
                    }
                    .coordinateSpace(name: railSpace)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
                        visibleWidth = width
                        requestedOffset = nil
                    }
                    .accessibilityLabel(title)
                    .accessibilityHint("Flèches gauche et droite pour choisir, Retour pour ouvrir.")
                    .onChange(of: keyboardFocused) { focused in
                        if focused, !items.isEmpty { selectedID = items[paging.firstVisible(at: offset)].id }
                    }
                    .modifier(ShelfKeyboard(
                        focus: $keyboardFocused,
                        previous: { move(by: -1, with: scroll) },
                        next: { move(by: 1, with: scroll) },
                        open: activateSelection
                    ))
                }
                .task(id: requestedOffset) {
                    guard requestedOffset != nil else { return }
                    do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                    requestedOffset = nil
                }
            }
        }
    }

    private func page(forward: Bool, with proxy: ScrollViewProxy) {
        let index = paging.page(from: requestedOffset ?? offset, forward: forward)
        requestedOffset = paging.clamp(CGFloat(index) * paging.stride)
        if keyboardFocused { selectedID = items[index].id }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
            proxy.scrollTo(items[index].id, anchor: .leading)
        }
    }

    private func move(by step: Int, with proxy: ScrollViewProxy) {
        guard keyboardFocused, !items.isEmpty else { return }
        let current = items.firstIndex(where: { $0.id == selectedID }) ?? paging.firstVisible(at: offset)
        let next = min(items.count - 1, max(0, current + step))
        selectedID = items[next].id
        if !paging.encompasses(next, at: offset) {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { proxy.scrollTo(items[next].id) }
        }
    }

    private func activateSelection() {
        guard keyboardFocused, !items.isEmpty else { return }
        activate(items.first { $0.id == selectedID } ?? items[paging.firstVisible(at: offset)])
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

private struct ShelfKeyboard: ViewModifier {
    let focus: FocusState<Bool>.Binding
    let previous: () -> Void
    let next: () -> Void
    let open: () -> Void

    func body(content: Content) -> some View {
        if #available(macOS 14, *) {
            content
                .focusable(interactions: .edit)
                .focused(focus)
                .focusEffectDisabled()
                .onKeyPress(keys: [.leftArrow, .rightArrow, .return]) { press in
                    guard focus.wrappedValue,
                          press.modifiers.intersection([.command, .control, .option, .shift]).isEmpty else { return .ignored }
                    switch press.key {
                    case .leftArrow: previous()
                    case .rightArrow: next()
                    default: if press.phase == .down { open() }
                    }
                    return .handled
                }
        } else {
            content
                .focusable()
                .focused(focus)
                .onCommand(#selector(NSResponder.moveLeft(_:)), perform: previous)
                .onCommand(#selector(NSResponder.moveRight(_:)), perform: next)
                .onCommand(#selector(NSResponder.insertNewline(_:)), perform: open)
        }
    }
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
                        CatalogueCardTitle(text: title)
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
                        CatalogueCardTitle(text: title, uniformHeight: true)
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
                    CatalogueCardTitle(text: video.title, uniformHeight: true)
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
