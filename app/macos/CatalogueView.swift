import AppKit
import SwiftUI

struct CatalogueView: View {
    @ObservedObject var model: CatalogueModel
    @FocusState private var searchFocused: Bool
    @State private var settings = false
    @State private var genre = ""
    @State private var libraryFilter = ""
    @State private var libraryCategory = ""
    @State private var seasons: [String: Int] = [:]
    @State private var subscriptionChannel = ""
    @State private var removal: Video?
    @State private var returnAnchors: [String: String] = [:]

    private var browseKey: String {
        if let collection = model.collection { return "collection:" + (collection.playlistID ?? collection.title) }
        if let term = model.searchTerm { return "search:" + term }
        return "page:" + model.destination.rawValue
    }

    private var pageKey: String {
        if let detail = model.detail { return "detail:" + detail.id }
        return browseKey
    }

    var body: some View {
        GeometryReader { geometry in
            let margin: CGFloat = geometry.size.width >= 900 ? 34 : 20
            let width = min(1500, geometry.size.width - margin * 2)
            Group {
                if let playing = model.playing {
                    PlayerScreen(video: playing, model: model, playback: model.playback)
                } else {
                    VStack(spacing: 0) {
                        toolbar(wide: geometry.size.width >= 1100)
                        ScrollViewReader { scroll in
                            ScrollView {
                                VStack(alignment: .leading, spacing: 24) {
                                    if let status = model.status {
                                        Text(status).font(.callout).foregroundStyle(CinemaPalette.quiet)
                                    }
                                    content(width: width, height: geometry.size.height)
                                }
                                .id("top")
                                .frame(width: width, alignment: .leading)
                                .padding(.top, 21).padding(.bottom, 30)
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
                    }
                }
            }
        }
        .background {
            RadialGradient(colors: [Color(red: 0.123, green: 0.067, blue: 0.104), CinemaPalette.background],
                           center: .topTrailing, startRadius: 0, endRadius: 820)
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

    private func toolbar(wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 14) {
                Button {
                    model.navigate(.home)
                } label: {
                    HStack(spacing: 7) {
                        if let icon = NSImage(named: NSImage.Name("Fauteuil")) {
                            Image(nsImage: icon).resizable().scaledToFit().frame(width: 33, height: 33)
                        } else {
                            Image(systemName: "sofa.fill").foregroundStyle(CinemaPalette.copper).frame(width: 27)
                        }
                        Text("Fauteuil").font(CinemaPalette.display(24)).tracking(-0.8)
                    }
                    .fixedSize()
                }
                .buttonStyle(.plain)
                .foregroundStyle(CinemaPalette.light)
                if wide { primaryNavigation }
                Spacer(minLength: 0)
                if wide { searchField.frame(maxWidth: 252) }
                Menu {
                    ForEach([Destination.films, .history]) { entry in
                        Button(entry.rawValue, systemImage: entry.symbol) { model.navigate(entry) }
                    }
                    Divider()
                    Button("Ajouter des vidéos…", systemImage: "plus") { model.importFiles?() }
                    Button("Réglages…", systemImage: "gearshape") { settings = true }
                } label: { Label("Bibliothèque et réglages", systemImage: "ellipsis.circle").labelStyle(.iconOnly) }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Menu {
                    ForEach(model.profiles?.profiles ?? []) { profile in
                        Button(profile.avatar + " " + profile.name) { Task { await model.selectProfile(profile.id) } }
                    }
                    Divider()
                    Button("Gérer les profils et le compte Google…") { settings = true }
                } label: {
                    Label(model.profiles?.profiles.first { $0.id == model.profiles?.active }?.name ?? "Profil",
                          systemImage: "person.crop.circle")
                        .labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            if !wide {
                primaryNavigation
                searchField
            }
        }
        .padding(.horizontal, wide ? 32 : 16)
        .padding(.vertical, 11)
        .background(CinemaPalette.panel.opacity(0.97))
        .overlay(alignment: .bottom) { Rectangle().fill(CinemaPalette.line).frame(height: 1) }
    }

    private var primaryNavigation: some View {
        ViewThatFits(in: .horizontal) {
            navigationRow([.home, .library, .series, .offline, .subscriptions, .playlists, .saved])
            VStack(alignment: .leading, spacing: 2) {
                navigationRow([.home, .library, .series, .offline])
                navigationRow([.subscriptions, .playlists, .saved])
            }
        }
    }

    private func navigationRow(_ entries: [Destination]) -> some View {
        HStack(spacing: 2) {
            ForEach(entries) { entry in
                Button {
                    returnAnchors.removeValue(forKey: "page:" + entry.rawValue)
                    model.navigate(entry)
                } label: {
                    let selected = model.destination == entry && model.searchTerm == nil
                    Text(entry.rawValue)
                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? CinemaPalette.light : CinemaPalette.quiet)
                        .fixedSize()
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(selected ? CinemaPalette.velvet : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(model.destination == entry && model.searchTerm == nil ? .isSelected : [])
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Button(action: model.search) {
                Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .medium))
            }
            .buttonStyle(.plain).help("Rechercher").accessibilityLabel("Rechercher")
            TextField("Titre ou lien YouTube", text: $model.query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onSubmit(model.search)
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
            collectionView(collection)
        } else if let term = model.searchTerm {
            backButton
            Text("Résultats pour « \(term) »").font(CinemaPalette.display(38))
            if model.searching { ProgressView("Recherche en cours…") }
            if let notice = model.searchNotice { empty(notice) }
            let matches = model.library.filter { $0.matchesLibraryFilter(term) }
            let results = model.unique(matches + model.searchResults)
            if !model.searching && results.isEmpty { empty("Aucune vidéo trouvée.") }
            grid(results)
        } else if model.loading {
            ProgressView("Ouverture de ta médiathèque…").padding(30)
        } else if model.destination == .home {
            home(width: width, height: height)
        } else {
            destinationView
        }
    }

    private func home(width: CGFloat, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 25) {
            if !model.featuredVideos.isEmpty {
                FeaturedView(model: model, videos: model.featuredVideos, width: width, windowHeight: height)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Ta médiathèque").font(CinemaPalette.display(42))
                    primaryButton("Ajouter des vidéos", icon: "plus") { model.importFiles?() }
                }.padding(.vertical, 35)
            }
            rail("Reprendre la lecture", videos: model.resume, resumed: true)
            rail("Mes abonnements", videos: model.subscriptions)
            rail("Séries suivies", videos: model.followed.compactMap(\.video))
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
            let groups = Dictionary(grouping: model.library.filter { $0.seriesId != nil }) { $0.seriesId ?? "" }
            let ordered = groups.values.sorted { ($0.first?.collection ?? "") < ($1.first?.collection ?? "") }
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(ordered.compactMap(\.first)) { entry in
                    let episodes = groups[entry.seriesId ?? ""] ?? []
                    CoverButton(api: model.api, title: entry.collection ?? entry.title, subtitle: "\(episodes.count) épisode(s)", path: entry.thumbnail) {
                        model.showSeries(entry.collection ?? entry.title, videos: episodes)
                    }
                }
            }
            if !model.followed.isEmpty {
                sectionHeading("Séries suivies")
                ForEach(model.followed) { entry in
                    HStack {
                        Text(entry.title)
                        Spacer()
                        if let video = entry.video { Button("Dernier épisode") { model.open(video) } }
                        Button("Ne plus suivre") {
                            Task { await model.command("api/series/unfollow", body: ["id": entry.id]) }
                        }
                    }
                }
            }
            SeriesForm(model: model)
        case .playlists:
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
        case .subscriptions:
            let channels = Set(model.subscriptions.compactMap(\.channel)).sorted()
            HStack {
                Picker("Chaîne", selection: $subscriptionChannel) {
                    Text("Toutes").tag("")
                    ForEach(channels, id: \.self) { Text($0).tag($0) }
                }
                Button("Actualiser", systemImage: "arrow.clockwise") { model.refreshFeed(force: true) }
                Button("Compte Google…") { settings = true }
            }
            if let notice = model.subscriptionNotice, !notice.isEmpty { empty(notice) }
            grid(model.subscriptions.filter { subscriptionChannel.isEmpty || $0.channel == subscriptionChannel })
        case .offline:
            rail("Téléchargements conservés", videos: model.recent.filter { $0.kept == true })
            rail("Téléchargements temporaires", videos: model.recent.filter { $0.downloaded == true && $0.kept != true })
            grid(model.recent.filter { $0.local == true })
        case .history:
            grid(model.library.filter { $0.finishedAt != nil || $0.started }
                .sorted { ($0.finishedAt ?? $0.progress?.updated ?? 0) > ($1.finishedAt ?? $1.progress?.updated ?? 0) })
        case .saved:
            grid(model.library.filter { $0.watchlisted == true })
        case .library:
            LibraryBrowser(videos: model.unique(model.recent + model.library),
                           importFiles: { model.importFiles?() }, filter: $libraryFilter, category: $libraryCategory) { video in
                card(video, resume: false, anchor: "video:" + video.id).id("video:" + video.id)
            }
        case .films:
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
        case .home: EmptyView()
        }
    }

    private func collectionView(_ collection: CollectionPage) -> some View {
        VStack(alignment: .leading, spacing: 17) {
            backButton
            Text(collection.title).font(CinemaPalette.display(42)).accessibilityAddTraits(.isHeader)
            if let description = collection.description, !description.isEmpty { Text(description).foregroundStyle(CinemaPalette.quiet) }
            if let id = collection.playlistID {
                Button("Actualiser la playlist", systemImage: "arrow.clockwise") { model.showPlaylist(id, refresh: true) }
                grid(collection.videos)
            } else {
                let key = collection.videos.first?.seriesId ?? collection.title
                SeasonBrowser(videos: collection.videos, selected: Binding(
                    get: { seasons[key] }, set: { seasons[key] = $0 }
                )) { video in
                    card(video, resume: false, anchor: "video:" + video.id).id("video:" + video.id)
                }.id(collection.title)
            }
        }
    }

    private func detail(_ video: Video, width: CGFloat) -> some View {
        let wide = width >= 850
        let related = model.relatedVideos(for: video)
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
                } else if model.loadingDetails { ProgressView("Chargement de la fiche…") }
                else { empty("Aucun synopsis disponible.") }

                if let tags = video.tags, !tags.isEmpty {
                    Text(tags.prefix(8).joined(separator: "  ·  "))
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(CinemaPalette.copper)
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, wide ? 6 : 0)
            rail(model.collection == nil ? "Dans la même rubrique" : "Dans cette collection", videos: related)
        }
    }

    private func detailActions(_ video: Video) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(video.title).font(CinemaPalette.display(58)).tracking(-1.7)
                .lineLimit(3).minimumScaleFactor(0.56).accessibilityAddTraits(.isHeader)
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
            if model.preparing { VideoPreparation(percentage: model.percentage) }
            if let notice = video.notice, !notice.isEmpty { empty(notice).lineLimit(2) }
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
            card(video, resume: resumed, anchor: anchor)
                .contextMenu {
                    if resumed {
                        Button("Reprendre", systemImage: "play.fill") { model.play(video) }
                        Button("Masquer de Reprendre la lecture") {
                            Task { await model.command("api/playback/resume", body: ["id": video.sourceId ?? video.id, "hidden": true]) }
                        }
                    }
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
    }

    private func empty(_ text: String) -> some View { Text(text).foregroundStyle(CinemaPalette.quiet) }
}
