import SwiftUI

enum JournalSource: String, CaseIterable {
    case all, youtube, local

    var title: String {
        switch self {
        case .all: "Tout"
        case .youtube: "YouTube"
        case .local: "Fauteuil"
        }
    }
}

@MainActor
final class ViewingJournal: ObservableObject {
    struct Context: Equatable {
        let profile: String
        let sync: Double?
        let lastPlayback: Double?
        let source: JournalSource
        let includeShort: Bool
    }

    private struct Page: Decodable {
        let profile: String
        let items: [Video]
        let nextCursor: String?
    }

    @Published var source = JournalSource.all
    @Published var includeShort = false
    @Published private(set) var rows: [Video] = []
    @Published private(set) var loading = false
    @Published private(set) var cursor: String?
    @Published private(set) var notice: String?
    private var context: Context?
    private var request: UUID?

    func load(_ desired: Context, api: CatalogueAPI, more: Bool = false) async {
        let reset = context != desired
        if more && (reset || loading || cursor == nil) { return }
        if !more && !reset && (!rows.isEmpty || cursor != nil || notice == nil) { return }
        if reset {
            rows = []
            cursor = nil
        }
        context = desired
        let current = UUID()
        request = current
        loading = true
        notice = nil
        defer {
            if request == current {
                loading = false
                if Task.isCancelled && !more { context = nil }
            }
        }
        do {
            var query = ["source": desired.source.rawValue]
            if desired.includeShort { query["shorts"] = "1" }
            if more, let cursor { query["before"] = cursor }
            let page: Page = try await api.get("api/viewing-history", query: query, timeout: 55)
            guard !Task.isCancelled, request == current, page.profile == desired.profile else { return }
            var seen = Set(rows.map { $0.sourceId ?? $0.id })
            rows.append(contentsOf: page.items.filter { seen.insert($0.sourceId ?? $0.id).inserted })
            cursor = page.nextCursor
        } catch {
            if !Task.isCancelled, request == current { notice = "L’historique n’a pas pu être affiché. Réessaie." }
        }
    }
}

struct HistoryJournal: View {
    @ObservedObject var store: ViewingJournal
    let api: CatalogueAPI
    let profile: String
    let sync: Double?
    let lastPlayback: Double?
    let open: (Video) -> Void

    private var context: ViewingJournal.Context {
        .init(profile: profile, sync: sync, lastPlayback: lastPlayback, source: store.source,
              includeShort: store.includeShort)
    }

    var body: some View {
        let groups = Dictionary(grouping: store.rows) { video in
            Calendar.current.startOfDay(for: Date(timeIntervalSince1970: video.historyAt ?? 0))
        }
        VStack(alignment: .leading, spacing: 22) {
            ProgrammeHeader(title: "Historique", subtitle: "Tes lectures dans Fauteuil et les vidéos déjà vues sur YouTube.")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 17) { sourcePicker; formatMenu }
                VStack(alignment: .leading, spacing: 9) { sourcePicker; formatMenu }
            }
            LazyVStack(alignment: .leading, spacing: 23) {
                ForEach(groups.keys.sorted(by: >), id: \.self) { day in
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 13) {
                            sectionHeading(dayTitle(day))
                                .lineLimit(1).minimumScaleFactor(0.73).layoutPriority(1)
                            Rectangle().fill(CinemaPalette.line).frame(height: 1)
                        }.padding(.bottom, 5)
                        ForEach(groups[day] ?? []) { video in
                            row(video).id("history:" + video.id)
                        }
                    }
                }
                if store.loading {
                    ProgressView().controlSize(.small).accessibilityLabel("Chargement de l’historique")
                } else if let notice = store.notice {
                    Text(notice).foregroundStyle(CinemaPalette.quiet)
                    Button("Réessayer") { Task { await store.load(context, api: api, more: store.cursor != nil) } }
                        .buttonStyle(CinemaButtonStyle(prominent: false))
                } else if store.cursor != nil {
                    Button("Lectures précédentes", systemImage: "chevron.down") {
                        Task { await store.load(context, api: api, more: true) }
                    }.buttonStyle(CinemaButtonStyle(prominent: false))
                } else if groups.isEmpty {
                    Text("Aucun visionnage enregistré pour l’instant.")
                        .foregroundStyle(CinemaPalette.quiet)
                }
            }
        }
        .task(id: context) { await store.load(context, api: api) }
    }

    private var sourcePicker: some View {
        Picker("Origine des lectures", selection: $store.source) {
            ForEach(JournalSource.allCases, id: \.self) { Text($0.title).tag($0) }
        }.pickerStyle(.segmented).labelsHidden().frame(minWidth: 214, maxWidth: 358, alignment: .leading)
    }

    private func dayTitle(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Aujourd’hui" }
        if Calendar.current.isDateInYesterday(day) { return "Hier" }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
    }

    private var formatMenu: some View {
        Menu {
            Toggle("Inclure les vidéos courtes", isOn: $store.includeShort)
        } label: {
            Label(store.includeShort ? "Tous les formats" : "Formats longs", systemImage: "line.3.horizontal.decrease")
        }.menuStyle(.borderlessButton).fixedSize()
        .disabled(store.source == .local)
    }

    private func row(_ video: Video) -> some View {
        Button { open(video) } label: {
            HStack(spacing: 13) {
                Cover(api: api, path: video.thumbnail)
                    .frame(width: 105, height: 59)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                VStack(alignment: .leading, spacing: 5) {
                    Text(video.title).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                    let origin = video.historySource == "youtube" ? "YouTube" : "Fauteuil"
                    let channel = video.channel == origin ? nil : video.channel
                    Text([channel, origin].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(CinemaPalette.quiet).lineLimit(1)
                }
                Spacer(minLength: 4)
                if let at = video.historyAt {
                    Text(Date(timeIntervalSince1970: at).formatted(date: .omitted, time: .shortened))
                        .font(.caption.monospacedDigit()).foregroundStyle(CinemaPalette.quiet)
                }
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(CinemaPalette.copper)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CinemaPalette.panel.opacity(0.7), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
