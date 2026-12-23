import AppKit
import SwiftUI

struct CatalogueView: View {
    @ObservedObject var model: CatalogueModel
    @Environment(\.cinemaSeason) private var season
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool
    @State private var settings = false
    @State private var googleSetup = false
    @State private var genre = ""
    @State private var libraryFilter = ""
    @State private var libraryCategory = ""
    @State private var seriesFilter = ""
    @State private var seriesTheme: SeriesThemeFilter = .all
    @State private var seriesScope: SeriesBrowseScope = .overview
    @State private var seasons: [String: Int] = [:]
    @State private var subscriptionChannel = ""
    @State private var subscriptionScope: SubscriptionScope = .overview
    @State private var removal: Video?
    @StateObject private var viewingJournal = ViewingJournal()
    @State private var returnAnchors: [String: String] = [:]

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
                                if model.destination == .orangeTV && model.detail == nil && model.collection == nil && model.searchTerm == nil {
                                    OrangeTVView(capture: model.orangeCapture)
                                } else {
                                    catalogueScroll(width: width, height: geometry.size.height)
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
        .background { AuditoriumBackdrop() }
        .foregroundStyle(CinemaPalette.light)
        .preferredColorScheme(.dark)
        .tint(season.palette.metal)
        .onChange(of: model.focusSearch) { _ in searchFocused = true }
        .sheet(isPresented: $settings) { SettingsView(model: model) }
        .sheet(isPresented: $googleSetup) { GoogleConnectionView(model: model) }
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

    private func catalogueScroll(width: CGFloat, height: CGFloat) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    content(width: width, height: height)
                }
                .id("top")
                .frame(width: width, alignment: .leading)
                .padding(.top, 18).padding(.bottom, 36)
                .frame(maxWidth: .infinity)
                .environment(\.catalogueWidth, width)
                .environment(\.seasonalViewportHeight, height)
            }
            .coordinateSpace(name: "seasonal-catalogue")
            .onChange(of: pageKey) { route in
                withTransaction(Transaction(animation: nil)) {
                    scroll.scrollTo(returnAnchors[route] ?? "top", anchor: .top)
                }
            }
            .onChange(of: seriesScope) { _ in
                guard model.destination == .series, model.collection == nil, model.detail == nil else { return }
                seriesFilter = ""
                returnAnchors.removeValue(forKey: browseKey)
                scroll.scrollTo("top", anchor: .top)
            }
            .onChange(of: subscriptionScope) { _ in
                guard model.destination == .subscriptions, model.detail == nil else { return }
                returnAnchors.removeValue(forKey: browseKey)
                scroll.scrollTo("top", anchor: .top)
            }
            .onAppear {
                if let anchor = returnAnchors[pageKey] { scroll.scrollTo(anchor, anchor: .top) }
            }
        }
    }

    private var brand: some View {
        Button {
            go(.home)
        } label: {
            HStack(spacing: 7) {
                if let icon = SeasonalAppIcon.image(for: season) ?? NSImage(named: NSImage.Name("Fauteuil")) {
                    Image(nsImage: icon).resizable().scaledToFit().frame(width: 36, height: 36)
                } else {
                    Image(systemName: "sofa.fill").foregroundStyle(CinemaPalette.copper).frame(width: 27)
                }
                Text("Fauteuil").font(CinemaPalette.title(27)).tracking(-0.6)
            }.fixedSize()
        }.buttonStyle(.plain)
    }

    private func go(_ destination: Destination) {
        searchFocused = false
        if destination == .series && model.destination != .series {
            seriesFilter = ""
            seriesTheme = .all
            seriesScope = .overview
        }
        returnAnchors.removeValue(forKey: "page:" + destination.rawValue)
        model.navigate(destination)
    }

    private var sideNavigation: some View {
        VStack(alignment: .leading, spacing: 0) {
            brand.padding(.leading, 6).padding(.top, 14).padding(.bottom, 24)
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach([Destination.home, .series, .subscriptions, .orangeTV]) { navigationButton($0, vertical: true) }
                    LinearGradient(colors: [season.palette.metal.opacity(0.34), .clear],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(height: 1).padding(.vertical, 10).accessibilityHidden(true)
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
        .background(alignment: .bottom) {
            SeasonalBackdrop(placement: .sidebar)
                .frame(height: 200)
                .opacity(0.50)
                .mask { LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom) }
        }
        .background {
            LinearGradient(colors: [CinemaPalette.background.opacity(0.86), .clear],
                           startPoint: .leading, endPoint: .trailing)
        }
        .overlay(alignment: .trailing) {
            LinearGradient(colors: [.clear, season.palette.metal.opacity(0.22), .clear],
                           startPoint: .top, endPoint: .bottom).frame(width: 1)
        }
    }

    private func toolbar(wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 12) {
                if !wide { brand }
                Spacer(minLength: 0)
                if wide { searchField.frame(maxWidth: 310) }
                EpisodeInboxButton(center: model.episodeAlerts, api: model.api, open: model.openEpisodeAlert)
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
                        ForEach([Destination.orangeTV, .saved, .playlists, .history]) { entry in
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
        .background(CinemaPalette.background.opacity(0.64))
        .overlay(alignment: .bottom) {
            LinearGradient(colors: [season.palette.metal.opacity(0.27), .clear],
                           startPoint: .leading, endPoint: .trailing).frame(height: 1)
        }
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
            .background {
                if selected {
                    Capsule().fill(LinearGradient(colors: [season.palette.cloth, season.palette.cloth.opacity(0.26)],
                                                  startPoint: .leading, endPoint: .trailing))
                }
            }
            .overlay(alignment: vertical ? .leading : .bottom) {
                if selected {
                    Capsule().fill(season.palette.metal)
                        .frame(width: vertical ? 2 : 18, height: vertical ? 17 : 2)
                        .padding(vertical ? .leading : .bottom, 2)
                        .allowsHitTesting(false)
                }
            }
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
                        CatalogueCardTitle(text: video.title)
                        Spacer(minLength: 0)
                    }.padding(6).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Button {
                searchFocused = false
                model.search()
            } label: {
                Label(URLComponents(string: model.query.trimmingCharacters(in: .whitespacesAndNewlines))?.host != nil
                      ? "Ouvrir le lien" : "Chercher sur YouTube", systemImage: "magnifyingglass")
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
            TextField("Titre ou lien vidéo", text: $model.query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onSubmit { searchFocused = false; model.search() }
                .accessibilityLabel("Titre ou lien vidéo YouTube ou Twitch")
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
                .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 8)))
        } else if let collection = model.collection {
            collectionView(collection, width: width)
        } else if let term = model.searchTerm {
            backButton
            ProgrammeHeader(title: "Résultats pour « \(term) »")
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
        } else if model.destination == .series {
            SeriesBrowseView(model: model, width: width, scope: $seriesScope, query: $seriesFilter, theme: $seriesTheme,
                             openGroup: { group, anchor in
                                 returnAnchors[browseKey] = anchor
                                 model.showSeries(group.title, videos: group.videos, id: group.id)
                             }, openFollowed: { entry, anchor in
                                 returnAnchors[browseKey] = anchor
                                 model.showFollowedSeries(entry)
                             })
        } else if model.destination == .subscriptions {
            SubscriptionsView(model: model, scope: $subscriptionScope, channel: $subscriptionChannel,
                              configure: { googleSetup = true }, open: { video, anchor in
                                  returnAnchors[browseKey] = anchor
                                  model.open(video)
                              })
        } else {
            destinationView
        }
    }

    private func home(width: CGFloat, height: CGFloat) -> some View {
        let resumed = model.resume
        let nextToResume = resumed.first { !$0.offline }
        return VStack(alignment: .leading, spacing: 34) {
            if !model.featuredVideos.isEmpty {
                FeaturedView(model: model, videos: model.featuredVideos, width: width, windowHeight: height, openDetails: openDetails)
            } else {
                CinemaInvitation(title: "Prends place.", subtitle: "Retrouve tes chaînes YouTube et tes vidéos locales dans la même médiathèque.") {
                    if model.google?.connected != true {
                        let readyToConnect = model.google?.configured == true
                        primaryButton(readyToConnect ? "Continuer avec Google" : "Retrouver mes abonnements",
                                      icon: readyToConnect ? "person.crop.circle.badge.plus" : "rectangle.stack") {
                            go(.subscriptions)
                            if readyToConnect { model.connectGoogle() }
                        }
                        .disabled(model.connectingGoogle)
                    }
                    Button("Ajouter des vidéos", systemImage: "plus") { model.importFiles?() }
                        .buttonStyle(CinemaButtonStyle(prominent: model.google?.connected == true))
                }
            }
            NewEpisodesShelf(center: model.episodeAlerts, api: model.api, open: model.openEpisodeAlert)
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
                Shelf(title: "Tes séries", items: groups, cardWidth: 208, activate: { group in
                    returnAnchors[browseKey] = "rail:Tes séries"
                    model.showSeries(group.title, videos: group.videos, id: group.id)
                }, browse: { go(.series) }) { group, action in
                    CoverButton(api: model.api, title: group.title, subtitle: group.subtitle, path: group.cover, action: action)
                }.id("rail:Tes séries")
            }
            rail("Mes abonnements", videos: model.subscriptions)
            RankedShelf(programme: RankedProgramme(subscriptions: model.subscriptions, trends: model.trends),
                        api: model.api, open: { model.open(model.indexedViewingState(for: $0)) })
            followedShelf(model.followed)
            rail("Ajouts récents", videos: model.recent)
            if !model.playlists.isEmpty {
                Shelf(title: "Playlists", items: model.playlists, cardWidth: 208, activate: { model.showPlaylist($0.id) }) {
                    playlist, action in playlistCard(playlist, action: action)
                }
                    .id("rail:Playlists")
            }
        }
    }

    @ViewBuilder private var destinationView: some View {
        if model.destination != .history { ProgrammeHeader(title: model.destination.rawValue) }
        switch model.destination {
        case .playlists:
            playlistsDestination
        case .offline:
            rail("Téléchargements conservés", videos: model.recent.filter { $0.kept == true })
            rail("Téléchargements temporaires", videos: model.recent.filter { $0.downloaded == true && $0.kept != true })
            grid(model.recent.filter { $0.local == true })
        case .history:
            if let profile = model.profiles?.active {
                HistoryJournal(store: viewingJournal, api: model.api, profile: profile,
                               sync: model.youtubeHistory?.syncedAt,
                               lastPlayback: model.library.map { max($0.finishedAt ?? 0, $0.progress?.updated ?? 0) }.max(),
                               open: { video in
                                   returnAnchors[browseKey] = "history:" + video.id
                                   model.open(video)
                               })
            }
        case .saved:
            grid(model.library.filter { $0.watchlisted == true })
        case .library:
            LibraryBrowser(videos: model.unique(model.recent + model.library),
                           importFiles: { model.importFiles?() }, filter: $libraryFilter, category: $libraryCategory) { video in
                card(video) { openCard(video, anchor: "video:" + video.id) }.id("video:" + video.id)
            }
        case .films:
            filmsDestination
        case .home, .series, .subscriptions, .orangeTV: EmptyView()
        }
    }

    private func followedShelf(_ entries: [FollowedSeries]) -> some View {
        Shelf(title: "Séries suivies", items: entries, cardWidth: 208, activate: { entry in
            returnAnchors[browseKey] = "rail:Séries suivies"
            model.showFollowedSeries(entry)
        }) { entry, action in
            followedCard(entry, action: action)
        }.id("rail:Séries suivies")
    }

    private func followedCard(_ entry: FollowedSeries, action: @escaping () -> Void) -> some View {
        let group = entry.video.flatMap { model.seriesGroup(for: $0) }
        let subtitle = group?.subtitle ?? (entry.episode.flatMap { $0 > 0 ? "Épisode \($0)" : nil } ?? entry.channel)
        return CoverButton(api: model.api, title: entry.title, subtitle: subtitle,
                           path: group?.cover ?? entry.video?.thumbnail, action: action).contextMenu {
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

    private func collectionView(_ collection: CollectionPage, width: CGFloat) -> some View {
        let key = collection.catalogueID ?? collection.videos.first?.seriesId ?? collection.title
        return Group {
            if collection.playlistID != nil || collection.catalogueID?.hasPrefix("channel:") == true {
                VStack(alignment: .leading, spacing: 17) {
                    backButton
                    ProgrammeHeader(title: collection.title)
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
                ), preparing: model.preparing, viewingState: model.indexedViewingState, back: model.back,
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
        let wide = width >= 820
        let series = model.seriesGroup(for: video)
        return VStack(alignment: .leading, spacing: 27) {
            FilmFeature(api: model.api, artwork: video.thumbnail, width: width, pictureHeight: 399, captionFraction: 0.61) {
                VStack(alignment: .leading, spacing: 16) {
                    backButton
                    detailActions(model.indexedViewingState(for: video))
                }
            }
            if wide {
                HStack(alignment: .top, spacing: 26) {
                    sectionHeading("Synopsis").frame(width: 130, alignment: .leading)
                    synopsis(video)
                }.padding(.horizontal, 7)
            } else {
                VStack(alignment: .leading, spacing: 12) { sectionHeading("Synopsis"); synopsis(video) }
            }
            recommendations(video, series: series)
        }
    }

    private func synopsis(_ video: Video) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let synopsis = video.description, !synopsis.isEmpty {
                Text(synopsis).font(.system(size: 15)).lineSpacing(5).foregroundStyle(CinemaPalette.quiet)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            } else if model.loadingDetails { ProgressView().accessibilityLabel("Chargement de la fiche") }
            else { empty("Aucun synopsis disponible.") }
            if let tags = video.tags, !tags.isEmpty {
                Text(tags.prefix(8).joined(separator: "  ·  "))
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(CinemaPalette.brass)
            }
        }.frame(maxWidth: 680, alignment: .leading)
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
            CinemaHeadline(text: video.title, style: .detail)
            if let series = model.seriesGroup(for: video) {
                Button {
                    model.openSeries(series, from: video)
                } label: {
                    Label(CinemaCopy.label(series.title), systemImage: "rectangle.stack")
                        .font(.callout.weight(.semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }.buttonStyle(.plain).foregroundStyle(CinemaPalette.copper)
                    .help("Voir tous les épisodes de la série")
            }
            if let episode = video.episodeLabel {
                Text(episode).font(.caption).foregroundStyle(CinemaPalette.quiet)
            }
            MetadataLine(video: video)
            if let state = video.viewingState {
                ViewingBadge(state: state)
                    .help(state == .watched && (video.youtubeWatchedAt ?? 0) >= (video.finishedAt ?? 0)
                          ? "Figure dans ton historique YouTube" : "Lecture enregistrée dans Fauteuil")
            }
            if video.viewingState == .inProgress, let remaining = video.remainingLabel, let progress = video.progress {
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
            if model.offlineDownloadID == video.id {
                OfflineDownloadProgress(percentage: model.percentage)
            } else if let error = model.offlineDownloadErrors[video.id] {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(CinemaPalette.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func playbackActions(_ video: Video) -> some View {
        ProjectionPlayButton(title: video.viewingState == .inProgress ? "Reprendre" : "Lire") { model.play(video) }
        if video.viewingState == .inProgress {
            Button { model.play(video, from: 0) } label: { Label("Recommencer", systemImage: "arrow.counterclockwise") }
                .buttonStyle(CinemaButtonStyle(prominent: false))
        }
    }

    @ViewBuilder private func libraryActions(_ video: Video) -> some View {
        Button { Task { await model.toggleSaved(video) } } label: {
            Label(video.watchlisted == true ? "Dans ma liste" : "Ma liste", systemImage: video.watchlisted == true ? "checkmark" : "plus")
        }.buttonStyle(CinemaButtonStyle(prominent: false))

        if video.local != true && video.kept != true {
            let active = model.offlineDownloadID == video.id
            let queued = model.queuedOfflineDownloadIDs.contains(video.id)
            Button { Task { await model.keepOffline(video) } } label: {
                if queued { Label("En attente", systemImage: "clock") }
                else if active { Label("Téléchargement…", systemImage: "arrow.down") }
                else { Label("Garder hors ligne", systemImage: "arrow.down") }
            }
            .buttonStyle(CinemaButtonStyle(prominent: false))
            .disabled(active || queued)
        } else if video.downloaded == true {
            Button { removal = video } label: { Label("Retirer le téléchargement", systemImage: "trash") }
                .buttonStyle(CinemaButtonStyle(prominent: false))
        }
    }

    private var columns: [GridItem] { [GridItem(.adaptive(minimum: 163, maximum: 279), spacing: 14)] }
    private var backButton: some View {
        Button("Retour", systemImage: "chevron.left") {
            withAnimation(reduceMotion || model.detail == nil ? nil : .easeInOut(duration: 0.27)) { model.back() }
        }
            .keyboardShortcut(.escape, modifiers: [])
            .buttonStyle(CinemaButtonStyle(prominent: false))
    }

    private func openDetails(_ video: Video) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.27)) { model.open(video) }
    }

    private func grid(_ videos: [Video]) -> some View {
        LazyVGrid(columns: columns, spacing: 17) {
            ForEach(videos) { video in card(video) { openCard(video, anchor: "video:" + video.id) }.id("video:" + video.id) }
        }
    }

    private func rail(_ title: String, videos: [Video], resumed: Bool = false) -> some View {
        let anchor = "rail:" + title
        return Shelf(title: title, items: model.unique(videos), cardWidth: resumed ? 190 : 208, activate: { video in
            if resumed {
                returnAnchors[browseKey] = anchor
                model.play(video)
            } else {
                openCard(video, anchor: anchor)
            }
        }) { video, action in
            if resumed {
                ResumeShelfTile(video: video, api: model.api, play: action, open: {
                    returnAnchors[browseKey] = anchor
                    openDetails(video)
                })
                .onHover { model.anticipatePlayback(video, hovered: $0) }
                .contextMenu {
                    Button("Masquer de Reprendre la lecture") {
                        Task { await model.command("api/playback/resume", body: ["id": video.sourceId ?? video.id, "hidden": true]) }
                    }
                }
            } else {
                card(video, action: action)
            }
        }.id(anchor)
    }

    private func playlistCard(_ playlist: Playlist, action: (() -> Void)? = nil) -> some View {
        CoverButton(api: model.api, title: playlist.title,
                    subtitle: playlist.total.map { "\($0) vidéos" } ?? playlist.channel ?? "",
                    path: playlist.thumbnail, action: action ?? { model.showPlaylist(playlist.id) })
    }

    private func openCard(_ source: Video, anchor: String) {
        if model.detail == nil { returnAnchors[browseKey] = anchor }
        openDetails(model.indexedViewingState(for: source))
    }

    private func card(_ source: Video, action: @escaping () -> Void) -> some View {
        let video = model.indexedViewingState(for: source)
        let context = video.seriesId != nil
            ? [video.collection, video.seasonNumber.map { "Saison \($0)" }].compactMap { $0 }.joined(separator: " · ")
            : video.channel ?? video.genre ?? ""
        return CoverButton(api: model.api, title: video.title,
                    subtitle: context, path: video.thumbnail,
                    progress: video.viewingState == .inProgress ? video.progress : nil,
                    duration: video.durationLabel, viewingState: video.viewingState, action: action)
        .onHover { model.anticipatePlayback(video, hovered: $0) }
    }

    private func empty(_ text: String) -> some View { Text(text).foregroundStyle(CinemaPalette.quiet) }
}
