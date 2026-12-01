import AppKit
import SwiftUI

struct CatalogueView: View {
    @ObservedObject var model: CatalogueModel
    @FocusState private var searchFocused: Bool
    @State private var settings = false
    @State private var genre = ""
    @State private var libraryFilter = ""
    @State private var libraryCategory = ""
    @State private var seriesFilter = ""
    @State private var seriesTheme = ""
    @State private var seriesSection: SeriesSection = .all
    @State private var seasons: [String: Int] = [:]
    @State private var subscriptionChannel = ""
    @State private var removal: Video?
    @State private var returnAnchors: [String: String] = [:]

    private enum SeriesSection: String, CaseIterable {
        case all = "Tout", programmes = "Séries", channels = "Chaînes"
    }

    private var browseKey: String {
        if let collection = model.collection { return "collection:" + (collection.playlistID ?? collection.catalogueID ?? collection.title) }
        if let term = model.searchTerm { return "search:" + term }
        return "page:" + model.destination.rawValue
    }

    private var pageKey: String {
        if let detail = model.detail { return "detail:" + detail.id }
        return browseKey
    }

    var body: some View {
        GeometryReader { geometry in
            let desktop = geometry.size.width >= 1080
            let margin: CGFloat = desktop ? 30 : 18
            let contentWidth = geometry.size.width - (desktop ? 168 : 0)
            let width = min(1490, max(0, contentWidth - margin * 2))
            Group {
                if let playing = model.playerVideo {
                    PlayerScreen(video: playing, model: model, playback: model.playback)
                } else {
                    HStack(spacing: 0) {
                        if desktop { sideNavigation.frame(width: 168) }
                        VStack(spacing: 0) {
                            toolbar(wide: desktop)
                                .zIndex(1)
                            ZStack(alignment: .topTrailing) {
                                ScrollViewReader { scroll in
                                    ScrollView {
                                        VStack(alignment: .leading, spacing: 24) {
                                            content(width: width, height: geometry.size.height)
                                        }
                                        .id("top")
                                        .frame(width: width, alignment: .leading)
                                        .padding(.top, 18).padding(.bottom, 36)
                                        .frame(maxWidth: .infinity)
                                        .environment(\.catalogueWidth, width)
                                    }
                                    .onChange(of: pageKey) { route in
                                        scroll.scrollTo(returnAnchors[route] ?? "top", anchor: .top)
                                    }
                                    .onAppear {
                                        if let anchor = returnAnchors[pageKey] { scroll.scrollTo(anchor, anchor: .top) }
                                    }
                                }
                                if searchFocused && model.searchTerm == nil &&
                                    !model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    searchPreview
                                        .frame(width: desktop ? 338 : nil, alignment: .leading)
                                        .padding(.horizontal, desktop ? 86 : 16)
                                        .padding(.top, 4)
                                        .zIndex(1)
                                }
                            }
                        }
                    }
                }
            }
        }
        .background {
            RadialGradient(colors: [Color(red: 0.078, green: 0.104, blue: 0.158), CinemaPalette.background],
                           center: .topTrailing, startRadius: 0, endRadius: 880)
        }
        .foregroundStyle(CinemaPalette.light)
        .preferredColorScheme(.dark)
        .tint(CinemaPalette.copper)
        .onChange(of: model.focusSearch) { _ in searchFocused = true }
        .sheet(isPresented: $settings) { SettingsView(model: model) }
        .alert("Fauteuil", isPresented: Binding(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } })) {
            Button("OK") { model.failure = nil }
        } message: { Text(model.failure ?? "") }
        .confirmationDialog("Retirer le téléchargement ?", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { video in
            Button("Placer dans la Corbeille", role: .destructive) {
                Task {
                    await model.command("api/download/remove", body: ["id": video.id])
                    if model.detail?.id == video.id { model.open(video) }
                }
            }
        } message: { _ in
            Text("La vidéo restera dans le catalogue.")
        }
    }

    private var brand: some View {
        Button {
            go(.home)
        } label: {
            HStack(spacing: 7) {
                if let icon = NSImage(named: NSImage.Name("Fauteuil")) {
                    Image(nsImage: icon).resizable().scaledToFit().frame(width: 33, height: 33)
                } else {
                    Image(systemName: "sofa.fill").foregroundStyle(CinemaPalette.copper).frame(width: 27)
                }
                Text("Fauteuil").font(CinemaPalette.display(23)).tracking(-0.7)
            }.fixedSize()
        }.buttonStyle(.plain)
    }

    private func go(_ destination: Destination) {
        searchFocused = false
        if destination == .series { seriesFilter = ""; seriesSection = .all }
        returnAnchors.removeValue(forKey: "page:" + destination.rawValue)
        model.navigate(destination)
    }

    private var sideNavigation: some View {
        VStack(alignment: .leading, spacing: 0) {
            brand.padding(.leading, 6).padding(.top, 14).padding(.bottom, 24)
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach([Destination.home, .series, .subscriptions]) { navigationButton($0, vertical: true) }
                    Divider().padding(.vertical, 8)
                    ForEach([Destination.library, .saved, .offline, .playlists, .history]) { navigationButton($0, vertical: true) }
                }.padding(.vertical, 1)
            }
            Button {
                settings = true
            } label: {
                Label("Réglages", systemImage: "gearshape")
                    .font(.system(size: 13, weight: .medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(9)
            }.buttonStyle(.plain).foregroundStyle(CinemaPalette.quiet)
        }
        .padding(.horizontal, 11).padding(.bottom, 10)
        .background(CinemaPalette.panel)
        .overlay(alignment: .trailing) { Rectangle().fill(CinemaPalette.line).frame(width: 1) }
    }

    private func toolbar(wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 12) {
                if !wide { brand }
                Spacer(minLength: 0)
                if wide { searchField.frame(maxWidth: 310) }
                Menu {
                    Button("Films", systemImage: "film") { go(.films) }
                    Button("Ajouter des vidéos…", systemImage: "plus") { model.importFiles?() }
                    Button("Réglages…", systemImage: "gearshape") { settings = true }
                } label: { Label("Options", systemImage: "ellipsis.circle").labelStyle(.iconOnly) }
                    .menuStyle(.borderlessButton).fixedSize()
                Menu {
                    ForEach(model.profiles?.profiles ?? []) { profile in
                        Button(profile.avatar + " " + profile.name) { Task { await model.selectProfile(profile.id) } }
                    }
                    Divider()
                    Button("Gérer les profils et le compte Google…") { settings = true }
                } label: {
                    Label(model.profiles?.profiles.first { $0.id == model.profiles?.active }?.name ?? "Profil",
                          systemImage: "person.crop.circle").labelStyle(.iconOnly)
                }.menuStyle(.borderlessButton).fixedSize()
            }
            if !wide {
                HStack(spacing: 3) {
                    ForEach([Destination.home, .series, .subscriptions, .library, .offline]) { navigationButton($0) }
                    Spacer(minLength: 1)
                    Menu {
                        ForEach([Destination.saved, .playlists, .history]) { entry in
                            Button(entry.rawValue, systemImage: entry.symbol) { go(entry) }
                        }
                    } label: { Label("Plus", systemImage: "ellipsis") }
                        .menuStyle(.borderlessButton).fixedSize()
                }
                searchField
            }
        }
        .padding(.horizontal, wide ? 27 : 16)
        .padding(.vertical, wide ? 11 : 8)
        .background(CinemaPalette.background)
        .overlay(alignment: .bottom) { Rectangle().fill(CinemaPalette.line).frame(height: 1) }
    }

    private func navigationButton(_ entry: Destination, vertical: Bool = false) -> some View {
        let selected = model.destination == entry && model.searchTerm == nil
        return Button { go(entry) } label: {
            HStack(spacing: 8) {
                if vertical { Image(systemName: entry.symbol).frame(width: 18) }
                Text(entry.rawValue).lineLimit(1)
            }
            .font(.system(size: vertical ? 13 : 12, weight: selected ? .semibold : .medium))
            .foregroundStyle(selected ? CinemaPalette.light : CinemaPalette.quiet)
            .padding(.horizontal, vertical ? 9 : 7)
            .frame(height: vertical ? 37 : 29)
            .frame(maxWidth: vertical ? .infinity : nil, alignment: .leading)
            .background(selected ? CinemaPalette.selection : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var searchPreview: some View {
        let matches = model.localSearchMatches(model.query)
        return VStack(alignment: .leading, spacing: 4) {
            if !matches.isEmpty {
                Text("Dans ta médiathèque").font(.caption.weight(.semibold))
                    .foregroundStyle(CinemaPalette.quiet).padding(8)
            }
            ForEach(matches.prefix(4)) { video in
                Button {
                    searchFocused = false
                    model.open(video)
                } label: {
                    HStack(spacing: 10) {
                        Cover(api: model.api, path: video.thumbnail).frame(width: 48, height: 28)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                        Text(video.title).lineLimit(1)
                        Spacer(minLength: 0)
                    }.padding(6).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Button {
                searchFocused = false
                model.search()
            } label: {
                Label("Chercher sur YouTube", systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            }.buttonStyle(.plain)
        }
        .padding(7)
        .background(CinemaPalette.panel, in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(CinemaPalette.line) }
        .shadow(color: .black.opacity(0.55), radius: 12, y: 6)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Button { searchFocused = false; model.search() } label: {
                Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .medium))
            }
            .buttonStyle(.plain).help("Rechercher").accessibilityLabel("Rechercher")
            TextField("Titre ou lien YouTube", text: $model.query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onSubmit { searchFocused = false; model.search() }
                .accessibilityLabel("Titre ou lien YouTube")
            if !model.query.isEmpty {
                Button {
                    model.query = ""
                    if model.searchTerm != nil { model.back() }
                    searchFocused = true
                } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(CinemaPalette.quiet) }
                .buttonStyle(.plain).accessibilityLabel("Effacer la recherche")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10).frame(height: 32)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(searchFocused ? CinemaPalette.copper : CinemaPalette.line) }
    }

    @ViewBuilder private func content(width: CGFloat, height: CGFloat) -> some View {
        if let video = model.detail {
            detail(video, width: width)
        } else if let collection = model.collection {
            collectionView(collection, width: width)
        } else if let term = model.searchTerm {
            backButton
            Text("Résultats pour « \(term) »").font(CinemaPalette.display(38))
            if model.searching { ProgressView().accessibilityLabel("Recherche en cours") }
            if let notice = model.searchNotice { empty(notice) }
            let matches = model.localSearchMatches(term)
            let results = model.unique(matches + model.searchResults)
            if !model.searching && results.isEmpty && model.searchNotice == nil { empty("Aucune vidéo trouvée.") }
            grid(results)
        } else if model.loading {
            ProgressView().accessibilityLabel("Ouverture de la médiathèque").padding(30)
        } else if model.destination == .home {
            home(width: width, height: height)
        } else {
            destinationView
        }
    }

    private func home(width: CGFloat, height: CGFloat) -> some View {
        let resumed = model.resume
        let nextToResume = resumed.first { !$0.offline }
        return VStack(alignment: .leading, spacing: 25) {
            if !model.featuredVideos.isEmpty {
                FeaturedView(model: model, videos: model.featuredVideos, width: width, windowHeight: height)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Ta médiathèque").font(CinemaPalette.display(42))
                    primaryButton("Ajouter des vidéos", icon: "plus") { model.importFiles?() }
                }.padding(.vertical, 35)
            }
            rail("Reprendre la lecture", videos: resumed, resumed: true)
                .task(id: nextToResume?.id) {
                    if let nextToResume { await model.api.warmPlayback(for: nextToResume) }
                }
            if !model.seriesGroups.isEmpty {
                let groups = model.seriesGroups.sorted { first, second in
                    let a = first.videos.contains { $0.started || $0.offline }
                    let b = second.videos.contains { $0.started || $0.offline }
                    return a == b ? first.title.localizedStandardCompare(second.title) == .orderedAscending : a
                }
                Shelf(title: "Tes séries", items: groups, cardWidth: 208, browse: { go(.series) }) { group in
                    seriesCard(group, anchor: "rail:Tes séries")
                }.id("rail:Tes séries")
            }
            rail("Mes abonnements", videos: model.subscriptions)
            followedShelf(model.followed)
            rail("Ajouts récents", videos: model.recent)
            rail("À découvrir", videos: model.trends)
            if !model.playlists.isEmpty {
                Shelf(title: "Playlists", items: model.playlists, cardWidth: 208) { playlist in playlistCard(playlist) }
                    .id("rail:Playlists")
            }
        }
    }

    @ViewBuilder private var destinationView: some View {
        Text(model.destination.rawValue).font(CinemaPalette.display(39)).accessibilityAddTraits(.isHeader)
        switch model.destination {
        case .series:
            seriesDestination
        case .playlists:
            playlistsDestination
        case .subscriptions:
            subscriptionsDestination
        case .offline:
            rail("Téléchargements conservés", videos: model.recent.filter { $0.kept == true })
            rail("Téléchargements temporaires", videos: model.recent.filter { $0.downloaded == true && $0.kept != true })
            grid(model.recent.filter { $0.local == true })
        case .history:
            grid(historyVideos)
        case .saved:
            grid(model.library.filter { $0.watchlisted == true })
        case .library:
            LibraryBrowser(videos: model.unique(model.recent + model.library),
                           importFiles: { model.importFiles?() }, filter: $libraryFilter, category: $libraryCategory) { video in
                card(video, resume: false, anchor: "video:" + video.id).id("video:" + video.id)
            }
        case .films:
            filmsDestination
        case .home: EmptyView()
        }
    }

    @ViewBuilder private var seriesDestination: some View {
        let terms = seriesFilter.split { !$0.isLetter && !$0.isNumber }
        let groups = seriesSection == .channels ? [] : model.seriesGroups
        let themes = orderedThemes(Set(groups.map(\.theme)))
        let detected = groups.filter { group in
            (seriesTheme.isEmpty || group.theme == seriesTheme) && matchesSeries(group, terms: terms)
        }
        let channels = seriesSection == .programmes || !seriesTheme.isEmpty ? [] :
            model.channelGroups.filter { matchesSeries($0, terms: terms) }
        let followed = seriesSection == .channels ? [] : model.followed.filter { entry in
            let group = entry.video.flatMap { model.seriesGroup(for: $0) }
            let theme = group?.theme ?? entry.video?.theme
            guard seriesTheme.isEmpty || theme == seriesTheme else { return false }
            return matchesSeriesText(entry.title + " " + entry.channel, terms: terms) ||
                group.map { matchesSeries($0, terms: terms) } == true
        }
        seriesFilters(themes)
        followedShelf(followed)
        themedSeries(detected)
        if !channels.isEmpty {
            sectionHeading("Par chaîne YouTube")
            seriesGrid(channels)
        }
        if detected.isEmpty && channels.isEmpty && followed.isEmpty {
            empty(terms.isEmpty && seriesTheme.isEmpty ? "Aucune série à afficher." : "Aucune série ne correspond à ces filtres.")
        }
        if terms.isEmpty && seriesTheme.isEmpty && seriesSection != .channels { SeriesForm(model: model) }
    }

    private func matchesSeries(_ group: CatalogueGroup, terms: [Substring]) -> Bool {
        if terms.isEmpty { return true }
        let channels = group.videos.compactMap(\.channel)
        let tags = group.videos.flatMap { $0.tags ?? [] }
        let text = ([group.title, group.theme] + channels + tags).joined(separator: " ")
        return matchesSeriesText(text, terms: terms)
    }

    private func matchesSeriesText(_ text: String, terms: [Substring]) -> Bool {
        terms.allSatisfy {
            text.range(of: String($0), options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    private func orderedThemes(_ themes: Set<String>) -> [String] {
        let other = "Autres séries"
        return themes.subtracting([other]).sorted { $0.localizedStandardCompare($1) == .orderedAscending } +
            (themes.contains(other) ? [other] : [])
    }

    private func seriesFilters(_ themes: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Afficher", selection: $seriesSection) {
                ForEach(SeriesSection.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().fixedSize()
                .onChange(of: seriesSection) { if $0 == .channels { seriesTheme = "" } }
            ViewThatFits(in: .horizontal) {
                HStack { seriesSearch; themePicker(themes) }
                VStack(alignment: .leading, spacing: 9) { seriesSearch; themePicker(themes) }
            }
        }
    }

    private var seriesSearch: some View {
        HStack {
            TextField("Filtrer les séries et les chaînes", text: $seriesFilter)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Filtrer les séries et les chaînes")
            if !seriesFilter.isEmpty { Button("Effacer") { seriesFilter = "" } }
        }.frame(minWidth: 180, maxWidth: 340)
    }

    @ViewBuilder private func themePicker(_ themes: [String]) -> some View {
        if !themes.isEmpty {
            Picker("Thème", selection: $seriesTheme) {
                Text("Tous les thèmes").tag("")
                ForEach(themes, id: \.self) { Text($0).tag($0) }
            }.fixedSize()
        }
    }

    private func themedSeries(_ groups: [CatalogueGroup]) -> some View {
        let byTheme = Dictionary(grouping: groups, by: \.theme)
        return ForEach(orderedThemes(Set(byTheme.keys)), id: \.self) { theme in
            VStack(alignment: .leading, spacing: 12) {
                sectionHeading(theme)
                seriesGrid(byTheme[theme] ?? [])
            }
        }
    }

    private func followedShelf(_ entries: [FollowedSeries]) -> some View {
        Shelf(title: "Séries suivies", items: entries, cardWidth: 208) { entry in
            followedCard(entry)
        }.id("rail:Séries suivies")
    }

    private func followedCard(_ entry: FollowedSeries) -> some View {
        let group = entry.video.flatMap { model.seriesGroup(for: $0) }
        let subtitle = group?.subtitle ?? (entry.episode.flatMap { $0 > 0 ? "Épisode \($0)" : nil } ?? entry.channel)
        return CoverButton(api: model.api, title: entry.title, subtitle: subtitle,
                           path: group?.cover ?? entry.video?.thumbnail) {
            returnAnchors[browseKey] = "rail:Séries suivies"
            model.showFollowedSeries(entry)
        }.contextMenu {
            if let latest = entry.video { Button("Fiche du dernier épisode") { model.open(latest) } }
            Button("Ne plus suivre") {
                Task { await model.command("api/series/unfollow", body: ["id": entry.id]) }
            }
        }
    }

    @ViewBuilder private var playlistsDestination: some View {
        HStack {
            Button("Importer une playlist…", systemImage: "plus") { settings = true }
            Button("Synchroniser mes playlists", systemImage: "arrow.clockwise") {
                Task { await model.command("api/playlists/sync") }
            }
        }
        if model.playlists.isEmpty { empty("Aucune playlist ajoutée.") }
        LazyVGrid(columns: columns, spacing: 14) {
            ForEach(model.playlists) { playlist in playlistCard(playlist) }
        }
    }

    @ViewBuilder private var subscriptionsDestination: some View {
        let channels = Set(model.subscriptions.compactMap(\.channel)).sorted()
        let videos = model.subscriptions.filter { subscriptionChannel.isEmpty || $0.channel == subscriptionChannel }
        GoogleAccountSummary(model: model) { settings = true }
        if !channels.isEmpty || model.google?.connected == true {
            HStack {
                if !channels.isEmpty {
                    Picker("Chaîne", selection: $subscriptionChannel) {
                        Text("Toutes").tag("")
                        ForEach(channels, id: \.self) { Text($0).tag($0) }
                    }
                }
                Button("Actualiser", systemImage: "arrow.clockwise") { model.refreshFeed(force: true) }
                    .disabled(model.refreshingFeed)
                if model.refreshingFeed {
                    ProgressView().controlSize(.small).accessibilityLabel("Actualisation des abonnements")
                }
            }
        }
        if let notice = model.subscriptionNotice, !notice.isEmpty,
           model.google?.connected == true || !model.subscriptions.isEmpty {
            empty(notice)
        }
        if videos.isEmpty && model.google?.connected == true && !model.refreshingFeed && model.subscriptionNotice == nil {
            empty("Aucune vidéo longue à afficher.")
        }
        grid(videos)
    }

    @ViewBuilder private var filmsDestination: some View {
        let videos = model.recent.filter { $0.seriesId == nil }
        let genres = Set(videos.compactMap(\.genre).filter { !$0.isEmpty }).sorted()
        HStack {
            Picker("Catégorie", selection: $genre) {
                Text("Toutes").tag("")
                ForEach(genres, id: \.self) { Text($0).tag($0) }
            }
            Button("Ajouter…", systemImage: "plus") { model.importFiles?() }
        }
        grid(videos.filter { genre.isEmpty || $0.genre == genre })
    }

    private var historyVideos: [Video] {
        model.library.filter { $0.finishedAt != nil || $0.started }.sorted { first, second in
            let firstUpdate = first.finishedAt ?? first.progress?.updated ?? 0
            let secondUpdate = second.finishedAt ?? second.progress?.updated ?? 0
            return firstUpdate > secondUpdate
        }
    }

    private func seriesGrid(_ groups: [CatalogueGroup]) -> some View {
        LazyVGrid(columns: columns, spacing: 14) {
            ForEach(groups) { group in seriesCard(group, anchor: group.id).id(group.id) }
        }
    }

    private func seriesCard(_ group: CatalogueGroup, anchor: String) -> some View {
        CoverButton(api: model.api, title: group.title, subtitle: group.subtitle, path: group.cover) {
            returnAnchors[browseKey] = anchor
            model.showSeries(group.title, videos: group.videos, id: group.id)
        }
    }

    private func collectionView(_ collection: CollectionPage, width: CGFloat) -> some View {
        let key = collection.catalogueID ?? collection.videos.first?.seriesId ?? collection.title
        return Group {
            if collection.playlistID != nil || collection.catalogueID?.hasPrefix("channel:") == true {
                VStack(alignment: .leading, spacing: 17) {
                    backButton
                    Text(collection.title).font(CinemaPalette.display(42)).accessibilityAddTraits(.isHeader)
                    if let description = collection.description, !description.isEmpty {
                        Text(description).foregroundStyle(CinemaPalette.quiet)
                    }
                    if let id = collection.playlistID {
                        Button("Actualiser la playlist", systemImage: "arrow.clockwise") { model.showPlaylist(id, refresh: true) }
                    }
                    grid(collection.videos)
                }
            } else {
                SeriesExperience(collection: collection, api: model.api, width: width, selectedSeason: Binding(
                    get: { seasons[key] }, set: { seasons[key] = $0 }
                ), preparing: model.preparing, back: model.back,
                play: { video in model.play(video) }, open: { video in
                    returnAnchors[browseKey] = "video:" + video.id
                    model.open(video)
                }).id(key)
                if key.hasPrefix("youtube:") || key.hasPrefix("followed:") {
                    if collection.videos.isEmpty { empty("Aucun épisode trouvé pour l’instant.") }
                    Button("Actualiser les épisodes", systemImage: "arrow.clockwise") {
                        Task { await model.refreshEpisodes(force: true, series: key.hasPrefix("youtube:") ? key : nil) }
                    }.disabled(model.refreshingEpisodes)
                }
            }
        }
    }

    private func detail(_ video: Video, width: CGFloat) -> some View {
        let wide = width >= 850
        let series = model.seriesGroup(for: video)
        return VStack(alignment: .leading, spacing: 24) {
            ZStack(alignment: .bottomLeading) {
                ArtworkBackdrop(api: model.api, artwork: video.thumbnail, wide: wide)
                detailActions(video).padding(wide ? 34 : 20)
                VStack { HStack { backButton; Spacer() }; Spacer(minLength: 0) }
                    .padding(wide ? 24 : 16)
            }
            .frame(height: wide ? 430 : 380)
            .clipShape(RoundedRectangle(cornerRadius: 15))
            .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(CinemaPalette.line).allowsHitTesting(false) }
            VStack(alignment: .leading, spacing: 11) {
                sectionHeading("Synopsis")
                if let synopsis = video.description, !synopsis.isEmpty {
                    Text(synopsis).font(.system(size: 15)).lineSpacing(5).foregroundStyle(CinemaPalette.quiet)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                } else if model.loadingDetails { ProgressView().accessibilityLabel("Chargement de la fiche") }
                else { empty("Aucun synopsis disponible.") }

                if let tags = video.tags, !tags.isEmpty {
                    Text(tags.prefix(8).joined(separator: "  ·  "))
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(CinemaPalette.copper)
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, wide ? 6 : 0)
            recommendations(video, series: series)
        }
    }

    @ViewBuilder private func recommendations(_ video: Video, series: CatalogueGroup?) -> some View {
        if let next = model.detailRecommendations?.next {
            rail("À regarder ensuite", videos: [next])
        }
        if let series {
            rail("Autres épisodes de la série", videos: model.otherEpisodes(for: video, in: series))
        }
        if let result = model.detailRecommendations, let items = result.recommendations {
            rail(result.themed == true ? "Dans le même thème" : "À découvrir", videos: items)
        }
    }

    private func detailActions(_ video: Video) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(video.title).font(CinemaPalette.display(58)).tracking(-1.7)
                .lineLimit(3).minimumScaleFactor(0.56).accessibilityAddTraits(.isHeader)
            if let series = model.seriesGroup(for: video) {
                Button {
                    model.openSeries(series, from: video)
                } label: {
                    Label(series.title, systemImage: "rectangle.stack")
                        .font(.callout.weight(.semibold)).lineLimit(1)
                }.buttonStyle(.plain).foregroundStyle(CinemaPalette.copper)
                    .help("Voir tous les épisodes de la série")
            }
            if let episode = video.episodeLabel {
                Text(episode).font(.caption).foregroundStyle(CinemaPalette.quiet)
            }
            MetadataLine(video: video)
            if let remaining = video.remainingLabel, let progress = video.progress {
                HStack(spacing: 10) {
                    PlaybackMeter(progress: progress).frame(width: 105)
                    Text(remaining).font(.caption).foregroundStyle(CinemaPalette.quiet)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { playbackActions(video); libraryActions(video) }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) { playbackActions(video) }
                    HStack(spacing: 8) { libraryActions(video) }
                }
            }
            .disabled(model.preparing)
            if model.offlineDownloadID == video.id { OfflineDownloadProgress(percentage: model.percentage) }
        }
    }

    @ViewBuilder private func playbackActions(_ video: Video) -> some View {
        primaryButton(video.started ? "Reprendre" : "Lire", icon: "play.fill") { model.play(video) }
        if video.started {
            Button { model.play(video, from: 0) } label: { Label("Recommencer", systemImage: "arrow.counterclockwise") }
                .buttonStyle(CinemaButtonStyle(prominent: false))
        }
    }

    @ViewBuilder private func libraryActions(_ video: Video) -> some View {
        Button { Task { await model.toggleSaved(video) } } label: {
            Label(video.watchlisted == true ? "Dans ma liste" : "Ma liste", systemImage: video.watchlisted == true ? "checkmark" : "plus")
        }.buttonStyle(CinemaButtonStyle(prominent: false))

        if video.local != true && video.kept != true {
            Button { Task { await model.keepOffline(video) } } label: { Label("Garder hors ligne", systemImage: "arrow.down") }
                .buttonStyle(CinemaButtonStyle(prominent: false))
        } else if video.downloaded == true {
            Button { removal = video } label: { Label("Retirer le téléchargement", systemImage: "trash") }
                .buttonStyle(CinemaButtonStyle(prominent: false))
        }
    }

    private var columns: [GridItem] { [GridItem(.adaptive(minimum: 163, maximum: 279), spacing: 14)] }
    private var backButton: some View {
        Button("Retour", systemImage: "chevron.left", action: model.back)
            .keyboardShortcut(.escape, modifiers: [])
            .buttonStyle(CinemaButtonStyle(prominent: false))
    }

    private func grid(_ videos: [Video]) -> some View {
        LazyVGrid(columns: columns, spacing: 17) {
            ForEach(videos) { video in card(video, resume: false, anchor: "video:" + video.id).id("video:" + video.id) }
        }
    }

    private func rail(_ title: String, videos: [Video], resumed: Bool = false) -> some View {
        let anchor = "rail:" + title
        return Shelf(title: title, items: model.unique(videos), cardWidth: resumed ? 190 : 208) { video in
            if resumed {
                ResumeShelfTile(video: video, api: model.api, play: {
                    returnAnchors[browseKey] = anchor
                    model.play(video)
                }, open: {
                    returnAnchors[browseKey] = anchor
                    model.open(video)
                })
                .onHover { model.anticipatePlayback(video, hovered: $0) }
                .contextMenu {
                    Button("Masquer de Reprendre la lecture") {
                        Task { await model.command("api/playback/resume", body: ["id": video.sourceId ?? video.id, "hidden": true]) }
                    }
                }
            } else {
                card(video, resume: false, anchor: anchor)
            }
        }.id(anchor)
    }

    private func playlistCard(_ playlist: Playlist) -> some View {
        CoverButton(api: model.api, title: playlist.title,
                    subtitle: playlist.total.map { "\($0) vidéos" } ?? playlist.channel ?? "",
                    path: playlist.thumbnail) {
            model.showPlaylist(playlist.id)
        }
    }

    private func card(_ video: Video, resume: Bool, anchor: String) -> some View {
        let context = video.seriesId != nil
            ? [video.collection, video.seasonNumber.map { "Saison \($0)" }].compactMap { $0 }.joined(separator: " · ")
            : video.channel ?? video.genre ?? ""
        return CoverButton(api: model.api, title: video.title,
                    subtitle: resume ? video.remainingLabel ?? context : context,
                    path: video.thumbnail, progress: video.progress, duration: resume ? nil : video.durationLabel) {
            if model.detail == nil { returnAnchors[browseKey] = anchor }
            model.open(video)
        }
        .onHover { model.anticipatePlayback(video, hovered: $0) }
    }

    private func empty(_ text: String) -> some View { Text(text).foregroundStyle(CinemaPalette.quiet) }
}
