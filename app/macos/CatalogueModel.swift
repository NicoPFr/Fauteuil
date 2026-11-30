import Foundation
import SwiftUI

enum Destination: String, CaseIterable, Identifiable {
    case home = "Accueil", library = "Bibliothèque", films = "Films", series = "Séries"
    case subscriptions = "Abonnements", playlists = "Playlists", saved = "Ma liste"
    case offline = "Hors ligne", history = "Historique"
    var id: Self { self }

    var symbol: String {
        switch self {
        case .home: return "house"
        case .library: return "square.stack"
        case .films: return "film"
        case .series: return "rectangle.stack"
        case .subscriptions: return "play.rectangle"
        case .playlists: return "list.bullet.rectangle"
        case .saved: return "bookmark"
        case .offline: return "arrow.down.circle"
        case .history: return "clock"
        }
    }
}

struct CollectionPage {
    let title: String
    let description: String?
    let videos: [Video]
    let playlistID: String?
}

@MainActor
final class CatalogueModel: ObservableObject {
    let api: CatalogueAPI
    let playback: Playback
    @Published var destination: Destination = .home
    @Published var query = ""
    @Published var searchTerm: String?
    @Published var searchResults: [Video] = []
    @Published var library: [Video] = []
    @Published var subscriptions: [Video] = []
    @Published var trends: [Video] = []
    @Published var followed: [FollowedSeries] = []
    @Published var playlists: [Playlist] = []
    @Published var profiles: Profiles?
    @Published var google: GoogleStatus?
    @Published var preferences = PlaybackPreferences(autoplay: true, speed: 1)
    @Published var imports: [LocalImport] = []
    @Published var storage: StorageUsage?
    @Published var collection: CollectionPage?
    @Published var detail: Video?
    @Published var playing: Video?
    @Published var fullScreen = false
    @Published var loading = true
    @Published var loadingDetails = false
    @Published var searching = false
    @Published var searchNotice: String?
    @Published var preparing = false
    @Published var percentage: Double?
    @Published var failure: String?
    @Published var status: String?
    @Published var subscriptionNotice: String?
    @Published var focusSearch = UUID()
    var importFiles: (() -> Void)?
    var toggleFullScreen: (() -> Void)?
    private var detailTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var playTask: Task<Void, Never>?
    private var collectionTask: Task<Void, Never>?
    private var feedTask: Task<Void, Never>?
    private var changingProfile = false
    private var detailHistory: [Video] = []

    init(api: CatalogueAPI) {
        self.api = api
        playback = Playback(api: api)
        playback.onNext = { [weak self] video in
            guard let self else { return }
            let playlist = collection?.playlistID
            play(video, from: video.start, playlist: playlist)
        }
    }

    var resume: [Video] {
        unique(library.filter { $0.started && $0.resumeHidden != true }
            .sorted { ($0.progress?.updated ?? 0) > ($1.progress?.updated ?? 0) })
    }

    var recent: [Video] {
        library.filter(\.offline).sorted { ($0.addedAt ?? 0) > ($1.addedAt ?? 0) }
    }

    var featuredVideos: [Video] {
        let pool = Array(recent.prefix(12)) + Array(subscriptions.prefix(6)) +
            Array(trends.prefix(6)) + Array(library.prefix(12))
        let artwork = unique(pool.filter { $0.thumbnail?.isEmpty == false })
        return Array((artwork.isEmpty ? unique(pool) : artwork).prefix(4))
    }

    func relatedVideos(for video: Video) -> [Video] {
        let matches: [Video]
        if let collection { matches = collection.videos }
        else if let series = video.seriesId ?? library.first(where: { $0.id == video.id })?.seriesId {
            matches = library.filter { $0.seriesId == series }
        }
        else if let genre = video.genre, !genre.isEmpty {
            matches = (recent + subscriptions + trends).filter { $0.genre == genre }
        } else { matches = [] }
        let key = video.sourceId ?? video.id
        return Array(unique(matches).filter { ($0.sourceId ?? $0.id) != key }.prefix(12))
    }

    func unique(_ videos: [Video]) -> [Video] {
        var seen = Set<String>()
        return videos.filter { seen.insert($0.sourceId ?? $0.id).inserted }
    }

    func navigate(_ destination: Destination) {
        detailTask?.cancel()
        collectionTask?.cancel()
        searchTask?.cancel()
        cancelPreparation()
        detailHistory.removeAll()
        detail = nil
        collection = nil
        searchTerm = nil
        searching = false
        self.destination = destination
        if destination == .subscriptions { refreshFeed() }
    }

    func reload() async {
        do {
            async let stored: [Video] = api.get("api/library")
            async let account: Profiles = api.get("api/profiles")
            let (videos, profiles) = try await (stored, account)
            library = videos
            self.profiles = profiles
            loading = false
        } catch {
            loading = false
            report(error)
        }
        async let storedPlaylists: Items<Playlist>? = try? api.get("api/playlists")
        async let storedSeries: Items<FollowedSeries>? = try? api.get("api/series/following")
        async let storedPreferences: PlaybackPreferences? = try? api.get("api/playback/preferences")
        playlists = await storedPlaylists?.items ?? []
        followed = await storedSeries?.items ?? []
        if let value = await storedPreferences { preferences = value }
    }

    func refreshFeed(force: Bool = false) {
        guard feedTask == nil else { return }
        feedTask = Task {
            defer { feedTask = nil }
            if let cached: Feed = try? await api.get("api/google/suggestions", query: ["cached": "1"]) {
                subscriptions = cached.items
            }
            async let fresh: Feed? = try? api.get("api/google/suggestions", query: force ? ["refresh": "1"] : [:])
            async let popular: Items<Video>? = try? api.get("api/google/trending")
            if let result = await fresh {
                subscriptions = result.items
                subscriptionNotice = result.notice
            }
            trends = await popular?.items ?? []
        }
    }

    func search() {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            searchTask?.cancel()
            searchTerm = nil
            searching = false
            return
        }
        if let url = URLComponents(string: term), let host = url.host?.lowercased(),
           ["www.youtube.com", "youtube.com", "m.youtube.com"].contains(host),
           url.path == "/playlist", url.queryItems?.contains(where: { $0.name == "list" }) == true {
            Task { await importPlaylist(term) }
            return
        }
        detailHistory.removeAll()
        detail = nil
        collection = nil
        searchTask?.cancel()
        searchTerm = term
        searchResults = []
        searchNotice = nil
        searching = true
        searchTask = Task {
            do {
                let result: [Video] = try await api.get("api/search", query: ["q": term])
                guard !Task.isCancelled else { return }
                searchResults = result
            } catch {
                if !Task.isCancelled { searchNotice = error.localizedDescription }
            }
            if !Task.isCancelled { searching = false }
        }
    }

    func open(_ video: Video, rememberCurrent: Bool = true) {
        detailTask?.cancel()
        cancelPreparation()
        if rememberCurrent, let detail, detail.id != video.id { detailHistory.append(detail) }
        detail = video
        loadingDetails = true
        detailTask = Task {
            do {
                var preview: Video = try await api.get("api/details", query: ["id": video.id, "preview": "1"])
                guard !Task.isCancelled else { return }
                preview.position = video.position
                detail = preview
                var full: Video = try await api.get("api/details", query: ["id": video.id])
                guard !Task.isCancelled else { return }
                full.position = video.position
                detail = full
            } catch { report(error) }
            if !Task.isCancelled { loadingDetails = false }
        }
    }

    func back() {
        cancelPreparation()
        if detail != nil {
            detailTask?.cancel()
            if let previous = detailHistory.popLast() { open(previous, rememberCurrent: false) }
            else { detail = nil }
        } else if collection != nil {
            collectionTask?.cancel()
            collection = nil
        } else if searchTerm != nil {
            searchTask?.cancel()
            searchTerm = nil
            searching = false
        } else { navigate(.home) }
    }

    func showSeries(_ title: String, videos: [Video]) {
        collection = CollectionPage(title: title, description: nil, videos: videos, playlistID: nil)
    }

    func showPlaylist(_ id: String, refresh: Bool = false) {
        collectionTask?.cancel()
        collectionTask = Task {
            do {
                let result: Playlist = try await api.get("api/playlist", query: ["id": id, "refresh": refresh ? "1" : "0"])
                guard !Task.isCancelled else { return }
                collection = CollectionPage(title: result.title, description: result.description, videos: result.items ?? [], playlistID: result.id)
            } catch { report(error) }
        }
    }

    func importPlaylist(_ url: String) async {
        do {
            let result: Playlist = try await api.post("api/playlist/import", body: ["url": url])
            navigate(.playlists)
            collection = CollectionPage(title: result.title, description: result.description, videos: result.items ?? [], playlistID: result.id)
            await reload()
        } catch { report(error) }
    }

    func play(_ video: Video, from explicit: Double? = nil, playlist: String? = nil) {
        guard !preparing else { return }
        let start = max(0, explicit ?? video.progress?.current ?? 0)
        let playlistID = playlist ?? collection?.playlistID
        preparing = true
        percentage = nil
        playTask = Task {
            if playing != nil {
                await playback.close()
                guard !Task.isCancelled else { return }
                playing = nil
            }
            let poll = video.offline ? nil : trackDownload(video.id)
            defer {
                poll?.cancel()
                if !Task.isCancelled {
                    preparing = false
                    percentage = nil
                }
            }
            do {
                let source: PlaybackSource = try await api.post("api/play", body: ["id": video.id, "start": start], timeout: 1_820)
                guard !Task.isCancelled else { return }
                if detail?.id != video.id { detail = video }
                playing = video
                playback.open(video, source: source, start: start, playlist: playlistID, preferences: preferences)
            } catch { report(error) }
        }
    }

    func closePlayer() async {
        guard playing != nil else { return }
        await playback.close()
        if fullScreen { toggleFullScreen?() }
        let previous = detail
        playing = nil
        if let previous { open(previous) }
        await reload()
    }

    func cancelPreparation() {
        playTask?.cancel()
        playTask = nil
        preparing = false
        percentage = nil
    }

    private func trackDownload(_ id: String) -> Task<Void, Never> {
        Task {
            while !Task.isCancelled {
                let result: DownloadStatus? = try? await api.get("api/download/status", query: ["id": id])
                if !Task.isCancelled { percentage = result?.percent }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func keepOffline(_ video: Video) async {
        guard !preparing else { return }
        preparing = true
        let poll = trackDownload(video.id)
        defer { poll.cancel(); preparing = false; percentage = nil }
        do {
            let _: APIReply = try await api.post("api/download/keep", body: ["id": video.id], timeout: 1_820)
            status = "Vidéo disponible hors ligne."
            if detail?.id == video.id { open(video) }
            await reload()
        } catch { report(error) }
    }

    func toggleSaved(_ video: Video) async {
        do {
            let result: APIReply = try await api.post("api/watchlist", body: ["id": video.id, "remove": video.watchlisted == true])
            if detail?.id == video.id { detail?.watchlisted = result.saved }
            await reload()
        } catch { report(error) }
    }

    func refreshGoogle() async {
        google = try? await api.get("api/google/status")
    }

    func selectProfile(_ id: String) async {
        guard !changingProfile else { return }
        changingProfile = true
        defer { changingProfile = false }
        do {
            let _: APIReply = try await api.post("api/profiles/select", body: ["id": id])
            navigate(.home)
            await reload()
        } catch { report(error) }
    }

    func command(_ route: String, body: [String: Any] = [:], refresh: Bool = true) async {
        do {
            let _: APIReply = try await api.post(route, body: body)
            if refresh { await reload() }
        } catch { report(error) }
    }

    func addFiles(_ urls: [URL]) async {
        do {
            let result: APIReply = try await api.post("api/local/import", body: ["paths": urls.map(\.path)])
            status = "\(result.added ?? 0) vidéo(s) ajoutée(s)."
            await reload()
        } catch { report(error) }
    }

    func loadStorage() async {
        do {
            async let usage: StorageUsage = api.get("api/storage")
            async let files: [LocalImport] = api.get("api/local/imports")
            (storage, imports) = try await (usage, files)
        } catch { report(error) }
    }

    func setPreferences(autoplay: Bool? = nil, speed: Float? = nil) async {
        var body: [String: Any] = [:]
        if let autoplay { body["autoplay"] = autoplay }
        if let speed { body["speed"] = speed }
        do { preferences = try await api.post("api/playback/preferences", body: body) }
        catch { report(error) }
    }

    func report(_ error: Error) {
        guard !Task.isCancelled, (error as? URLError)?.code != .cancelled else { return }
        failure = (error as? DecodingError) == nil ? error.localizedDescription : "Les données du catalogue sont illisibles."
    }
}
