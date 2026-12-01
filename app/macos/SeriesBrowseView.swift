import SwiftUI

enum SeriesBrowseScope: String, CaseIterable {
    case overview = "Aperçu"
    case catalogue = "Catalogue"
    case followed = "Suivies"
    case channels = "Chaînes"
}

enum SeriesThemeFilter: Hashable {
    case all
    case theme(String)
    case unclassified
}

struct SeriesBrowseCatalogue {
    struct Entry: Identifiable {
        let group: CatalogueGroup
        let follow: FollowedSeries?
        var id: String { group.id }
        var channel: String? { group.videos.first?.channel ?? follow?.channel }
        var lastPosition: Double {
            group.videos.filter { $0.started && $0.finishedAt == nil }
                .compactMap { $0.progress?.updated }.max() ?? 0
        }

        func matches(_ terms: [Substring]) -> Bool {
            if terms.isEmpty { return true }
            let names = [group.title, follow?.title, group.theme, channel].compactMap { $0 }
            let tags = group.videos.flatMap { $0.tags ?? [] }
            let searchable = (names + tags).joined(separator: " ")
            return terms.allSatisfy {
                searchable.range(of: String($0), options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
    }

    struct Theme: Identifiable {
        let title: String
        let entries: [Entry]
        var id: String { title }
        var cover: String? { entries.lazy.compactMap { $0.group.cover }.first }
    }

    let entries: [Entry]
    var followed: [Entry] { entries.filter { $0.follow != nil } }
    var inProgress: [Entry] { entries.filter { $0.lastPosition > 0 }.sorted { $0.lastPosition > $1.lastPosition } }
    var featured: Entry? {
        inProgress.first ?? followed.first { !$0.group.videos.isEmpty }
            ?? entries.first { $0.group.cover != nil } ?? entries.first
    }
    var themes: [Theme] {
        let themed = entries.compactMap { entry in entry.group.theme.map { ($0, entry) } }
        return Dictionary(grouping: themed, by: { $0.0 }).map { key, values in
            Theme(title: key, entries: values.map(\.1))
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    init(groups: [CatalogueGroup], followed: [FollowedSeries]) {
        var followsByGroup: [String: FollowedSeries] = [:]
        var placeholders: [Entry] = []
        for follow in followed {
            let matched = follow.video.flatMap { video in
                let source = video.sourceId ?? video.id
                return groups.first { $0.id == video.seriesId }
                    ?? groups.first { group in group.videos.contains { ($0.sourceId ?? $0.id) == source } }
            }
            if let group = matched, followsByGroup[group.id] == nil {
                followsByGroup[group.id] = follow
            } else {
                let group = CatalogueGroup(id: "followed:" + String(follow.id), title: follow.title,
                                           videos: follow.video.map { [$0] } ?? [])
                placeholders.append(Entry(group: group, follow: follow))
            }
        }
        entries = (groups.map { Entry(group: $0, follow: followsByGroup[$0.id]) } + placeholders)
            .sorted { $0.group.title.localizedStandardCompare($1.group.title) == .orderedAscending }
    }

    func filtered(by theme: SeriesThemeFilter, query: String) -> [Entry] {
        let terms = query.split { !$0.isLetter && !$0.isNumber }
        return entries.filter { entry in
            guard entry.matches(terms) else { return false }
            switch theme {
            case .all: return true
            case let .theme(name): return entry.group.theme == name
            case .unclassified: return entry.group.theme == nil
            }
        }
    }
}

struct SeriesBrowseView: View {
    @ObservedObject var model: CatalogueModel
    let width: CGFloat
    @Binding var scope: SeriesBrowseScope
    @Binding var query: String
    @Binding var theme: SeriesThemeFilter
    let openGroup: (CatalogueGroup, String) -> Void
    let openFollowed: (FollowedSeries, String) -> Void
    @State private var showingFollow = false

    private var columns: [GridItem] { [GridItem(.adaptive(minimum: 165, maximum: 260), spacing: 15)] }

    var body: some View {
        let catalogue = SeriesBrowseCatalogue(groups: model.seriesGroups, followed: model.followed)
        VStack(alignment: .leading, spacing: 21) {
            header
            tabs
            switch scope {
            case .overview: overview(catalogue)
            case .catalogue: cataloguePage(catalogue)
            case .followed: followedPage(catalogue.followed)
            case .channels: channelsPage
            }
        }
        .sheet(isPresented: $showingFollow) {
            VStack(alignment: .leading, spacing: 15) {
                SeriesForm(model: model)
                HStack {
                    Spacer()
                    Button("Terminé") { showingFollow = false }.keyboardShortcut(.defaultAction)
                }
            }.padding(24).frame(minWidth: 430)
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            Text("Séries").font(CinemaPalette.display(width >= 760 ? 50 : 39))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button("Suivre une série", systemImage: "plus") { showingFollow = true }
                .buttonStyle(CinemaButtonStyle(prominent: false))
        }
    }

    private var tabs: some View {
        Picker("Afficher", selection: $scope) {
            ForEach(SeriesBrowseScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 390, alignment: .leading)
    }

    @ViewBuilder private func overview(_ catalogue: SeriesBrowseCatalogue) -> some View {
        if let feature = catalogue.featured {
            SeriesSpotlight(entry: feature, api: model.api, width: width,
                            show: { open(feature, anchor: "series-spotlight") },
                            play: { model.play($0) }, preparing: model.preparing)
                .id("series-spotlight")

            let resumed = catalogue.inProgress.filter { $0.id != feature.id }
            let resumedIDs = Set(resumed.map(\.id))
            let followed = catalogue.followed.filter { $0.id != feature.id && !resumedIDs.contains($0.id) }
            let themes = catalogue.themes
            themesShelf(themes)
            entryShelf("À reprendre", entries: resumed)
            entryShelf("Séries suivies", entries: followed, browse: { scope = .followed })
            if themes.isEmpty && resumed.isEmpty && followed.isEmpty {
                entryShelf("Dans ton catalogue", entries: catalogue.entries.filter { $0.id != feature.id },
                           browse: { showTheme(.all) })
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeading("Aucune série pour l’instant")
                Text("Ajoute une série à suivre ou retrouve les chaînes de ton catalogue.")
                    .foregroundStyle(CinemaPalette.quiet)
                Button("Voir les chaînes", systemImage: "play.rectangle") { scope = .channels }
                    .buttonStyle(CinemaButtonStyle(prominent: false))
            }.padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(CinemaPalette.panel, in: RoundedRectangle(cornerRadius: 16))
        }
    }

    private func themesShelf(_ themes: [SeriesBrowseCatalogue.Theme]) -> some View {
        Shelf(title: "Explorer par thème", items: themes, cardWidth: 174, browse: { showTheme(.all) }) { item in
            CoverButton(api: model.api, title: item.title,
                        subtitle: item.entries.count == 1 ? "1 série" : "\(item.entries.count) séries", path: item.cover) {
                showTheme(.theme(item.title))
            }
        }.id("series-themes")
    }

    private func showTheme(_ filter: SeriesThemeFilter) {
        theme = filter
        query = ""
        scope = .catalogue
    }

    @ViewBuilder private func cataloguePage(_ catalogue: SeriesBrowseCatalogue) -> some View {
        let entries = catalogue.filtered(by: theme, query: query)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { search("Rechercher une série"); themePicker(catalogue) }
            VStack(alignment: .leading, spacing: 9) { search("Rechercher une série"); themePicker(catalogue) }
        }
        resultGrid(entries, empty: "Aucune série ne correspond à ces filtres.")
    }

    private func themePicker(_ catalogue: SeriesBrowseCatalogue) -> some View {
        Picker("Thème", selection: $theme) {
            Text("Tous les thèmes").tag(SeriesThemeFilter.all)
            ForEach(catalogue.themes) { item in
                Text(item.title).tag(SeriesThemeFilter.theme(item.title))
            }
            if catalogue.entries.contains(where: { $0.group.theme == nil }) {
                Text("Sans thème").tag(SeriesThemeFilter.unclassified)
            }
        }.fixedSize()
    }

    @ViewBuilder private func followedPage(_ entries: [SeriesBrowseCatalogue.Entry]) -> some View {
        HStack(spacing: 12) {
            search("Rechercher une série suivie")
            Button("Actualiser", systemImage: "arrow.clockwise") { Task { await model.refreshEpisodes(force: true) } }
                .disabled(model.refreshingEpisodes)
        }
        let terms = query.split { !$0.isLetter && !$0.isNumber }
        resultGrid(entries.filter { $0.matches(terms) },
                   empty: entries.isEmpty ? "Tu ne suis encore aucune série." : "Aucune série suivie ne correspond à cette recherche.")
    }

    @ViewBuilder private var channelsPage: some View {
        search("Rechercher une chaîne")
        let terms = query.split { !$0.isLetter && !$0.isNumber }
        let entries = model.channelGroups.map { SeriesBrowseCatalogue.Entry(group: $0, follow: nil) }
        resultGrid(entries.filter { $0.matches(terms) }, empty: "Aucune chaîne ne correspond à cette recherche.")
    }

    private func search(_ title: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(CinemaPalette.quiet).accessibilityHidden(true)
            TextField(title, text: $query).textFieldStyle(.plain)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel("Effacer la recherche")
            }
        }
        .padding(.horizontal, 10).frame(height: 34).frame(minWidth: 170, maxWidth: 330)
        .background(CinemaPalette.panel, in: RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(CinemaPalette.line) }
    }

    @ViewBuilder private func resultGrid(_ entries: [SeriesBrowseCatalogue.Entry], empty: String) -> some View {
        if entries.isEmpty {
            Text(empty).foregroundStyle(CinemaPalette.quiet)
        } else {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                ForEach(entries) { entry in card(entry, anchor: entry.id).id(entry.id) }
            }
        }
    }

    private func entryShelf(_ title: String, entries: [SeriesBrowseCatalogue.Entry], browse: (() -> Void)? = nil) -> some View {
        let anchor = "series-shelf:" + title
        return Shelf(title: title, items: Array(entries.prefix(10)), cardWidth: 197, browse: browse) { entry in
            card(entry, anchor: anchor)
        }.id(anchor)
    }

    private func card(_ entry: SeriesBrowseCatalogue.Entry, anchor: String) -> some View {
        let count = entry.group.videos.isEmpty ? "En attente d’épisodes" : entry.group.subtitle
        let context = entry.group.isChannel ? count : [entry.group.theme, count].compactMap { $0 }.joined(separator: " · ")
        return CoverButton(api: model.api, title: entry.group.title, subtitle: context, path: entry.group.cover) {
            open(entry, anchor: anchor)
        }.contextMenu {
            if let followed = entry.follow {
                Button("Ne plus suivre") {
                    Task { await model.command("api/series/unfollow", body: ["id": followed.id]) }
                }
            }
        }
    }

    private func open(_ entry: SeriesBrowseCatalogue.Entry, anchor: String) {
        if let follow = entry.follow { openFollowed(follow, anchor) }
        else { openGroup(entry.group, anchor) }
    }
}

private struct SeriesSpotlight: View {
    let entry: SeriesBrowseCatalogue.Entry
    let api: CatalogueAPI
    let width: CGFloat
    let show: () -> Void
    let play: (Video) -> Void
    let preparing: Bool

    var body: some View {
        let suggested = Video.suggestedEpisode(in: entry.group.videos)
        let wide = width >= 735
        ZStack(alignment: .bottomLeading) {
            ArtworkBackdrop(api: api, artwork: suggested?.thumbnail ?? entry.group.cover, wide: wide)
            VStack(alignment: .leading, spacing: 9) {
                if entry.lastPosition > 0 || entry.follow != nil {
                    Text(entry.lastPosition > 0 ? "En cours" : "Série suivie")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(CinemaPalette.copper)
                }
                Text(entry.group.title)
                    .font(CinemaPalette.display(wide ? 52 : 37))
                    .tracking(-1.3).lineLimit(2).minimumScaleFactor(0.65)
                    .accessibilityAddTraits(.isHeader)
                let count = entry.group.videos.isEmpty ? "En attente d’épisodes" : entry.group.subtitle
                let meta = [entry.group.theme, count, suggested?.episodeLabel].compactMap { $0 }
                Text(meta.joined(separator: " · ")).font(.callout.weight(.medium))
                    .foregroundStyle(CinemaPalette.light.opacity(0.85)).lineLimit(2)
                HStack(spacing: 9) {
                    primaryButton("Voir les épisodes", icon: "rectangle.stack", action: show)
                    if let suggested {
                        Button(suggested.started ? "Reprendre" : "Lire", systemImage: "play.fill") { play(suggested) }
                            .buttonStyle(CinemaButtonStyle(prominent: false)).disabled(preparing)
                    }
                }.padding(.top, 5)
            }
            .frame(maxWidth: wide ? width * 0.63 : .infinity, alignment: .leading)
            .padding(wide ? 26 : 17)
        }
        .frame(height: wide ? 258 : 222)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(CinemaPalette.line).allowsHitTesting(false) }
    }
}
