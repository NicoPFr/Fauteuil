import SwiftUI

enum LibraryScope: String, CaseIterable {
    case downloaded = "Sur ce Mac"
    case catalogue = "Tout le catalogue"

    func includes(_ video: Video) -> Bool { self == .catalogue || video.offline }
}

enum LibraryOrder: String, CaseIterable {
    case title = "Titre de A à Z"
    case recent = "Ajouts récents"
    case progress = "Dernières lectures"

    func sort(_ items: [Video]) -> [Video] {
        items.sorted { first, second in
            let firstDate = date(first), secondDate = date(second)
            if firstDate != secondDate { return firstDate > secondDate }
            let titleOrder = sortTitle(first).localizedStandardCompare(sortTitle(second))
            return titleOrder == .orderedSame ? first.id < second.id : titleOrder == .orderedAscending
        }
    }

    private func sortTitle(_ video: Video) -> String {
        if video.seriesId != nil, let collection = video.collection { return collection + " " + video.title }
        return video.title
    }

    private func date(_ video: Video) -> Double {
        switch self {
        case .title: return 0
        case .recent: return video.addedAt ?? 0
        case .progress: return max(video.progress?.updated ?? 0, video.finishedAt ?? 0)
        }
    }
}

struct LibraryBrowser<Card: View>: View {
    let videos: [Video]
    let importFiles: () -> Void
    @Binding var filter: String
    @Binding var category: String
    @ViewBuilder let card: (Video) -> Card
    @AppStorage("libraryScope") private var scope = LibraryScope.downloaded
    @AppStorage("libraryOrder") private var order = LibraryOrder.title
    @AppStorage("libraryShowsList") private var list = false

    private var candidates: [Video] { videos.filter(scope.includes) }
    private var categories: [String] { Set(candidates.compactMap(\.genre).filter { !$0.isEmpty }).sorted() }
    private var results: [Video] {
        let term = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let selected = category
        return order.sort(candidates.filter { video in
            (selected.isEmpty || video.genre == selected) &&
                (term.isEmpty || video.matchesLibraryFilter(term))
        })
    }

    var body: some View {
        let visible = results
        VStack(alignment: .leading, spacing: 17) {
            ViewThatFits(in: .horizontal) {
                HStack { scopePicker; Spacer(); importButton }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 9) { scopePicker; importButton }
            }
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(CinemaPalette.quiet)
                TextField("Filtrer cette bibliothèque", text: $filter)
                    .textFieldStyle(.plain).accessibilityLabel("Filtrer cette bibliothèque")
                if !filter.isEmpty {
                    Button { filter = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Effacer le filtre")
                }
            }
            .padding(10)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(CinemaPalette.line) }

            ViewThatFits(in: .horizontal) {
                HStack { categoryPicker; orderPicker; layoutPicker }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 10) {
                    HStack { categoryPicker; orderPicker }
                    layoutPicker
                }
            }
            Text(visible.count == 1 ? "1 vidéo" : "\(visible.count) vidéos")
                .font(.caption).foregroundStyle(CinemaPalette.quiet)
            if visible.isEmpty {
                Text(candidates.isEmpty ? "Aucune vidéo dans cette vue." : "Aucune vidéo ne correspond aux filtres.")
                    .foregroundStyle(CinemaPalette.quiet)
                if !candidates.isEmpty {
                    Button("Effacer les filtres") { category = ""; filter = "" }
                } else if scope == .downloaded {
                    Button("Afficher tout le catalogue") { scope = .catalogue }
                }
            } else if list {
                LazyVStack(spacing: 5) { ForEach(visible) { video in card(video) } }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 285), spacing: 14)], spacing: 16) {
                    ForEach(visible) { video in card(video) }
                }
            }
        }
        .environment(\.libraryList, list)
        .onChange(of: scope) { _ in category = "" }
    }

    private var scopePicker: some View {
        Picker("Bibliothèque", selection: $scope) {
            ForEach(LibraryScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented).labelsHidden()
    }

    private var importButton: some View {
        Button("Ajouter des vidéos", systemImage: "plus", action: importFiles)
            .buttonStyle(CinemaButtonStyle(prominent: false))
    }

    private var categoryPicker: some View {
        Picker("Catégorie", selection: $category) {
            Text("Toutes").tag("")
            ForEach(categories, id: \.self) { Text($0).tag($0) }
        }.fixedSize()
    }

    private var orderPicker: some View {
        Picker("Tri", selection: $order) {
            ForEach(LibraryOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.fixedSize()
    }

    private var layoutPicker: some View {
        Picker("Présentation", selection: $list) {
            Label("Grille", systemImage: "square.grid.2x2").tag(false)
            Label("Liste", systemImage: "list.bullet").tag(true)
        }.pickerStyle(.segmented).labelsHidden().fixedSize()
    }
}

private struct LibraryListKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var libraryList: Bool {
        get { self[LibraryListKey.self] }
        set { self[LibraryListKey.self] = newValue }
    }
}

extension Video {
    func matchesLibraryFilter(_ text: String) -> Bool {
        let fields = [title, collection, channel, genre].compactMap { $0 } + (tags ?? [])
        return fields.contains { $0.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
}

struct SeasonBrowser<Card: View>: View {
    let videos: [Video]
    @Binding var selected: Int?
    @ViewBuilder let card: (Video) -> Card

    var body: some View {
        let seasons = Dictionary(grouping: videos) { $0.seasonNumber ?? 0 }
        let numbers = seasons.keys.sorted()
        if let first = numbers.first {
            let active = selected.flatMap { seasons[$0] == nil ? nil : $0 } ?? first
            if numbers.count > 1 {
                Picker("Saison", selection: Binding(get: { active }, set: { selected = $0 })) {
                    ForEach(numbers, id: \.self) { Text($0 == 0 ? "Épisodes" : "Saison \($0)").tag($0) }
                }.fixedSize()
            } else if active > 0 {
                sectionHeading("Saison \(active)")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 165, maximum: 285), spacing: 14)], spacing: 16) {
                ForEach(LibraryOrder.title.sort(seasons[active] ?? [])) { video in card(video) }
            }
        }
    }
}
