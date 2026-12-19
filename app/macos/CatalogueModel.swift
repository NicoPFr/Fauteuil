import AppKit
import Foundation
import SwiftUI

enum Destination: String, CaseIterable, Identifiable {
    case home = "Accueil", library = "Bibliothèque", films = "Films", series = "Séries"
    case subscriptions = "Abonnements", playlists = "Playlists", saved = "Ma liste"
    case offline = "Hors ligne", history = "Historique"
    case orangeTV = "TV d’Orange"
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
        case .orangeTV: return "tv"
        }
    }
}

struct CollectionPage {
    let title: String
    let description: String?
    let videos: [Video]
    let playlistID: String?
    var catalogueID: String? = nil
}

struct CatalogueGroup: Identifiable {
    let id: String
    let title: String
    let videos: [Video]
    var cover: String? { videos.first { $0.thumbnail?.isEmpty == false }?.thumbnail }
    var isChannel: Bool { id.hasPrefix("channel:") }
    var theme: String? {
        let themes = videos.compactMap { video -> String? in
            guard let theme = video.theme, !theme.isEmpty else { return nil }
            return theme
        }
        let votes = Dictionary(grouping: themes, by: { $0 })
        return votes.keys.sorted { first, second in
            let a = votes[first]?.count ?? 0
            let b = votes[second]?.count ?? 0
            return a == b ? first.localizedStandardCompare(second) == .orderedAscending : a > b
        }.first
    }
    var subtitle: String {
        if isChannel { return videos.count == 1 ? "1 vidéo" : "\(videos.count) vidéos" }
        return videos.count == 1 ? "1 épisode" : "\(videos.count) épisodes"
    }
}

@MainActor
final class CatalogueModel: ObservableObject {
    let api: CatalogueAPI
    let playback: Playback
    let episodeAlerts = EpisodeAlertCenter()
    let orangeCapture = OrangeCapture()
    @Published var destination: Destination = .home
    @Published var query = ""
    @Published var searchTerm: String?
    @Published var searchResults: [Video] = []
    @Published var library: [Video] = [] {
        didSet {
            let records = library.filter { $0.progress != nil || $0.lastWatchedAt > 0 }
            viewingIndex = Dictionary(records.map { ($0.sourceId ?? $0.id, $0) },
                uniquingKeysWith: { $0.withViewingHistory(from: $1) })
        }
    }
    @Published var subscriptions: [Video] = []
    @Published private(set) var subscriptionChannels: [SubscriptionChannel] = []
    @Published var trends: [Video] = []
    @Published var followed: [FollowedSeries] = []
    @Published var playlists: [Playlist] = []
    @Published var profiles: Profiles?
    @Published private(set) var google: GoogleStatus?
    @Published private(set) var youtubeHistory: YouTubeHistoryStatus?
    @Published private(set) var connectingYouTubeHistory = false
    @Published private(set) var historyNotice: String?
    @Published private(set) var connectingGoogle = false
    @Published private(set) var subscriptionNotice: String?
    @Published private(set) var googleNotice: String?
    @Published private(set) var subscriptionNeedsConsent = false
    @Published private(set) var refreshingFeed = false
    @Published var preferences = PlaybackPreferences(autoplay: true, speed: 1)
    @Published var imports: [LocalImport] = []
    @Published var storage: StorageUsage?
    @Published var collection: CollectionPage?
    @Published var detail: Video? {
        didSet {
            guard detail?.id != oldValue?.id else { return }
            recommendationTask?.cancel()
            detailRecommendations = nil
        }
    }
    @Published private(set) var detailRecommendations: NextVideo?
    @Published var playing: Video?
    @Published private(set) var openingVideo: Video?
    @Published private(set) var offlineDownloadID: String?
    @Published private(set) var offlineDownloadErrors: [String: String] = [:]
    @Published private var offlineDownloadQueue: [Video] = []
    @Published var fullScreen = false
    @Published var fullScreenTransitioning = false
    @Published var loading = true
    @Published var loadingDetails = false
    @Published private(set) var refreshingEpisodes = false
    @Published var searching = false
    @Published var searchNotice: String?
    @Published var percentage: Double?
    @Published var failure: String?
    @Published var focusSearch = UUID()
    var importFiles: (() -> Void)?
    var toggleFullScreen: (() -> Void)?
    private var viewingIndex: [String: Video] = [:]
    private var detailTask: Task<Void, Never>?
    private var recommendationTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var playTask: Task<Void, Never>?
    private var offlineDownloadTask: Task<Void, Never>?
    private var hoverPreparation: Task<Void, Never>?
    private var hoveredVideoID: String?
    private var collectionTask: Task<Void, Never>?
    private var feedTask: Task<Void, Never>?
    private var googleConnectionTask: Task<Void, Never>?
    private var changingProfile = false
    private var detailHistory: [Video] = []
    private var seriesOrigin: (video: Video, collection: CollectionPage?, history: [Video])?

    var preparing: Bool { openingVideo != nil }
    var playerVideo: Video? { openingVideo ?? playing }
    var queuedOfflineDownloadIDs: [String] { offlineDownloadQueue.map(\.id) }

    init(api: CatalogueAPI) {
        self.api = api
        playback = Playback(api: api)
        playback.onNext = { [weak self] video in
            guard let self else { return }
            playback.stopAutoplay()
            play(video, from: video.start, playlist: video.playlistId, fromEnd: true)
        }
    }

    var resume: [Video] {
        unique(library.lazy
            .map { self.indexedViewingState(for: $0) }
            .filter { $0.viewingState == .inProgress && $0.resumeHidden != true }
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

    var seriesGroups: [CatalogueGroup] {
        let grouped = Dictionary(grouping: library.compactMap { video -> (String, Video)? in
            video.seriesId.map { ($0, video) }
        }, by: { $0.0 })
        return grouped.map { id, entries in
            let episodes = unique(entries.map(\.1).sorted { $0.offline && !$1.offline })
            return CatalogueGroup(id: id, title: episodes.first?.collection ?? "", videos: episodes)
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func seriesGroup(for video: Video) -> CatalogueGroup? {
        let owner = video.sourceId ?? video.id
        let groups = seriesGroups
        if let id = video.seriesId, let exact = groups.first(where: { $0.id == id }) { return exact }
        return groups.first { group in
            group.videos.contains { ($0.sourceId ?? $0.id) == owner }
        }
    }

    var channelGroups: [CatalogueGroup] {
        func name(_ video: Video) -> String {
            (video.channel ?? "").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
        }
        let videos = unique(recent + library)
        let youtube = videos.filter { video in
            let channel = name(video)
            guard !channel.isEmpty, !["youtube", "sur cet appareil"].contains(channel) else { return false }
            return video.sourceId != nil || video.id.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil
        }
        var knownIDs: [String: Set<String>] = [:]
        for video in youtube {
            if let id = video.channelId, !id.isEmpty { knownIDs[name(video), default: []].insert(id) }
        }
        let grouped = Dictionary(grouping: youtube) { video in
            if let id = video.channelId, !id.isEmpty { return id }
            let key = name(video)
            if let ids = knownIDs[key], ids.count == 1, let id = ids.first { return id }
            return key
        }
        return grouped.compactMap { key, videos in
            guard let title = videos.first?.channel else { return nil }
            let sorted = videos.sorted { first, second in
                if first.publishedAt != second.publishedAt { return (first.publishedAt ?? "") > (second.publishedAt ?? "") }
                return first.title.localizedStandardCompare(second.title) == .orderedAscending
            }
            return CatalogueGroup(id: "channel:" + key, title: title, videos: sorted)
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private func completeSeriesMetadata(_ video: Video, from fallback: Video) -> Video {
        let indexed = library.first { $0.id == fallback.id } ?? fallback
        var video = video
        video.seriesId = video.seriesId ?? indexed.seriesId
        video.collection = video.collection ?? indexed.collection
        video.seasonNumber = video.seasonNumber ?? indexed.seasonNumber
        video.episodeNumber = video.episodeNumber ?? indexed.episodeNumber
        video.publishedAt = video.publishedAt ?? indexed.publishedAt
        video.sourceId = video.sourceId ?? indexed.sourceId
        video.seriesPosition = video.seriesPosition ?? indexed.seriesPosition
        if video.theme?.isEmpty != false { video.theme = indexed.theme }
        return indexedViewingState(for: video.withViewingHistory(from: indexed))
    }

    func indexedViewingState(for video: Video) -> Video {
        guard let indexed = viewingIndex[video.sourceId ?? video.id] else { return video }
        return video.withViewingHistory(from: indexed)
    }

    private func reloadIndexedVideos() async {
        if let items: [Video] = try? await api.get("api/library"), !Task.isCancelled { library = items }
    }

    func otherEpisodes(for video: Video, in series: CatalogueGroup) -> [Video] {
        let next = detailRecommendations?.next
        let excluded = Set([video.sourceId ?? video.id, next.map { $0.sourceId ?? $0.id }].compactMap { $0 })
        return Array(series.videos.filter { !excluded.contains($0.sourceId ?? $0.id) }
            .sorted(by: Video.episodeOrder).prefix(12))
    }

    private func loadRecommendations(for video: Video) {
        recommendationTask?.cancel()
        var query = ["id": video.id, "related": "1"]
        if let playlist = video.playlistId ?? collection?.playlistID, let position = video.position {
            query["playlist"] = playlist
            query["position"] = String(position)
        }
        recommendationTask = Task {
            let result: NextVideo? = try? await api.get("api/next", query: query)
            guard !Task.isCancelled, detail?.id == video.id else { return }
            detailRecommendations = result
        }
    }

    private func followedCollection(_ entry: FollowedSeries) -> CollectionPage {
        if let video = entry.video, let group = seriesGroup(for: video) {
            return CollectionPage(title: group.title, description: nil, videos: group.videos,
                                  playlistID: nil, catalogueID: group.id)
        }
        return CollectionPage(title: entry.title, description: nil, videos: entry.video.map { [$0] } ?? [],
                              playlistID: nil, catalogueID: "followed:" + String(entry.id))
    }

    func showFollowedSeries(_ entry: FollowedSeries) {
        let page = followedCollection(entry)
        showSeries(page.title, videos: page.videos, id: page.catalogueID)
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
        seriesOrigin = nil
        detail = nil
        collection = nil
        searchTerm = nil
        searching = false
        self.destination = destination
        if destination == .subscriptions { refreshFeed() }
        if destination == .series { Task { await refreshEpisodes() } }
    }

    func reload() async {
        do {
            async let stored: [Video] = api.get("api/library")
            async let account: Profiles = api.get("api/profiles")
            let (videos, profiles) = try await (stored, account)
            library = videos
            self.profiles = profiles
            episodeAlerts.useProfile(profiles.active)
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
        await episodeAlerts.reload(api)
    }

    func refreshFeed(force: Bool = false) {
        if feedTask != nil {
            guard force else { return }
            feedTask?.cancel()
        }
        refreshingFeed = true
        feedTask = Task {
            defer {
                if !Task.isCancelled { refreshingFeed = false; feedTask = nil }
            }
            async let account: Void = refreshGoogle()
            if let cached: Feed = try? await api.get("api/google/suggestions", query: ["cached": "1"]), !Task.isCancelled {
                subscriptions = cached.items
                subscriptionChannels = cached.channels ?? []
            }
            async let popular: Items<Video>? = try? api.get("api/google/trending", timeout: 45)
            do {
                let fresh: Feed = try await api.get("api/google/suggestions",
                    query: force ? ["refresh": "1"] : [:], timeout: 180)
                guard !Task.isCancelled else { return }
                subscriptions = fresh.items
                subscriptionChannels = fresh.channels ?? subscriptionChannels
                subscriptionNotice = fresh.notice
                if fresh.connected != google?.connected { await refreshGoogle() }
                if !Task.isCancelled {
                    subscriptionNeedsConsent = fresh.connected == false && google?.configured == true
                }
            } catch {
                if !Task.isCancelled { subscriptionNotice = "Impossible d’actualiser les abonnements YouTube." }
            }
            let discoveries = await popular
            guard !Task.isCancelled else { return }
            if let discoveries { trends = discoveries.items }
            await account
            await reloadIndexedVideos()
        }
    }

    func localSearchMatches(_ text: String) -> [Video] {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        let matching = library.filter { $0.matchesLibraryFilter(term) }
        return unique(matching.sorted { first, second in
            let firstTitle = first.title.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            let secondTitle = second.title.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            if firstTitle != secondTitle { return firstTitle }
            if first.offline != second.offline { return first.offline }
            return first.title.localizedStandardCompare(second.title) == .orderedAscending
        })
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
        detailTask?.cancel()
        loadingDetails = false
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
                if result.count == 1, let video = result.first, video.isTwitchReplay {
                    searching = false
                    open(video)
                }
                if !result.isEmpty { await reloadIndexedVideos() }
            } catch {
                if !Task.isCancelled { searchNotice = error.localizedDescription }
            }
            if !Task.isCancelled { searching = false }
        }
    }

    func open(_ video: Video, rememberCurrent: Bool = true) {
        cancelPreparation()
        if rememberCurrent, let detail, detail.id != video.id { detailHistory.append(detail) }
        detail = video
        Task { await api.warmPlayback(for: video) }
        refreshDetails(for: video)
    }

    private func refreshDetails(for video: Video) {
        detailTask?.cancel()
        loadingDetails = true
        detailTask = Task {
            do {
                var preview: Video = try await api.get("api/details", query: ["id": video.id, "preview": "1"])
                guard !Task.isCancelled else { return }
                preview.position = video.position
                let opened = completeSeriesMetadata(preview, from: video)
                detail = opened
                loadRecommendations(for: opened)
                var full: Video = try await api.get("api/details", query: ["id": video.id])
                guard !Task.isCancelled else { return }
                full.position = video.position
                let updated = completeSeriesMetadata(full, from: video)
                detail = updated
                if updated.theme != opened.theme || updated.tags != opened.tags {
                    loadRecommendations(for: updated)
                }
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
            if let origin = seriesOrigin {
                seriesOrigin = nil
                collection = origin.collection
                detailHistory = origin.history
                open(origin.video, rememberCurrent: false)
            } else { collection = nil }
        } else if searchTerm != nil {
            searchTask?.cancel()
            searchTerm = nil
            searching = false
        } else { navigate(.home) }
    }

    func showSeries(_ title: String, videos: [Video], id: String? = nil) {
        seriesOrigin = nil
        collection = CollectionPage(title: title, description: nil, videos: videos, playlistID: nil, catalogueID: id)
        if let episode = Video.suggestedEpisode(in: videos) { Task { await api.warmPlayback(for: episode) } }
        if let id, id.hasPrefix("youtube:") { Task { await refreshEpisodes(series: id) } }
    }

    func refreshEpisodes(force: Bool = false, series: String? = nil) async {
        guard !refreshingEpisodes else { return }
        refreshingEpisodes = true
        defer { refreshingEpisodes = false }
        var body: [String: Any] = ["force": force, "detected": true]
        if let series { body["series"] = series }
        do {
            let updates: SeriesUpdates = try await api.post("api/series/check", body: body, timeout: 400)
            guard !Task.isCancelled, profiles?.active == updates.profile else { return }
            followed = updates.items
            await episodeAlerts.reload(api)
            let items: [Video] = try await api.get("api/library")
            guard !Task.isCancelled, profiles?.active == updates.profile else { return }
            library = items
            if let current = collection, let id = current.catalogueID {
                if id.hasPrefix("followed:"), let entry = followed.first(where: { "followed:" + String($0.id) == id }) {
                    collection = followedCollection(entry)
                } else if id.hasPrefix("youtube:"), let first = current.videos.first, let updated = seriesGroup(for: first) {
                    collection = CollectionPage(title: updated.title, description: current.description, videos: updated.videos,
                                                playlistID: nil, catalogueID: updated.id)
                }
            }
        } catch {
            if force { report(error) }
        }
    }

    func openEpisodeAlert(_ alert: EpisodeAlert) {
        navigate(.home)
        open(alert.video)
        Task { await episodeAlerts.markRead(api, id: alert.id) }
    }

    func openSeries(_ group: CatalogueGroup, from video: Video) {
        let previous = (video: video, collection: collection, history: detailHistory)
        detailTask?.cancel()
        detailHistory.removeAll()
        detail = nil
        showSeries(group.title, videos: group.videos, id: group.id)
        seriesOrigin = previous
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

    func play(_ video: Video, from explicit: Double? = nil, playlist: String? = nil, fromEnd: Bool = false) {
        guard !preparing else { return }
        let resumeAt = video.viewingState == .inProgress ? (video.progress?.current ?? 0) : 0
        let start = max(0, explicit ?? resumeAt)
        let playlistID = fromEnd ? playlist : (playlist ?? collection?.playlistID)
        detailTask?.cancel()
        loadingDetails = false
        if !fromEnd && detail?.id != video.id { detail = video }
        openingVideo = video
        playTask = Task {
            defer {
                if !Task.isCancelled {
                    openingVideo = nil
                    playTask = nil
                }
            }
            if !fromEnd && playing != nil {
                await playback.close()
                guard !Task.isCancelled else { return }
                playing = nil
            }
            do {
                let source: PlaybackSource = try await api.post("api/play", body: ["id": video.id, "start": start], timeout: video.transferTimeout)
                guard !Task.isCancelled else { return }
                if fromEnd {
                    await playback.close()
                    guard !Task.isCancelled else { return }
                    if detail?.id != video.id { detail = video }
                }
                playing = video
                playback.open(completeSeriesMetadata(video, from: video), source: source, start: start,
                              playlist: playlistID, preferences: preferences)
            } catch { report(error) }
        }
    }

    func closePlayer() async {
        guard playerVideo != nil else { return }
        cancelPreparation()
        if playing != nil { await playback.close() }
        if fullScreen { toggleFullScreen?() }
        let previous = detail
        playing = nil
        if let previous { open(previous) }
        await reload()
    }

    func cancelPreparation() {
        playTask?.cancel()
        playTask = nil
        openingVideo = nil
    }

    func anticipatePlayback(_ video: Video, hovered: Bool) {
        if !hovered && hoveredVideoID != video.id { return }
        hoverPreparation?.cancel()
        hoveredVideoID = hovered ? video.id : nil
        guard hovered, !video.offline else { return }
        hoverPreparation = Task {
            do { try await Task.sleep(for: .milliseconds(300)) }
            catch { return }
            await api.warmPlayback(for: video)
        }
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
        guard video.local != true, video.kept != true,
              offlineDownloadID != video.id, !queuedOfflineDownloadIDs.contains(video.id) else { return }
        offlineDownloadErrors.removeValue(forKey: video.id)
        offlineDownloadQueue.append(video)
        guard offlineDownloadTask == nil else { return }
        let task = Task { await processOfflineDownloadQueue() }
        offlineDownloadTask = task
        await task.value
    }

    private func processOfflineDownloadQueue() async {
        defer { offlineDownloadTask = nil }
        while !offlineDownloadQueue.isEmpty {
            let video = offlineDownloadQueue.removeFirst()
            await downloadOffline(video)
        }
    }

    private func downloadOffline(_ video: Video) async {
        offlineDownloadID = video.id
        let poll = trackDownload(video.id)
        defer { poll.cancel(); offlineDownloadID = nil; percentage = nil }
        let deadline = ContinuousClock.now + .seconds(video.transferTimeout + 60)
        do {
            let reply: APIReply = try await api.post("api/download/keep", body: ["id": video.id], timeout: video.transferTimeout)
            guard reply.ok == true else { throw CatalogueAPI.Failure(text: "Fauteuil n’a pas pu garder la vidéo hors ligne.") }
        } catch {
            poll.cancel()
            guard await recoverOfflineDownload(video.id, until: deadline) else {
                offlineDownloadErrors[video.id] = error is DecodingError
                    ? "Fauteuil n’a pas pu garder la vidéo hors ligne."
                    : error.localizedDescription
                return
            }
        }
        if let detail, detail.id == video.id { refreshDetails(for: detail) }
        await reloadIndexedVideos()
    }

    private func recoverOfflineDownload(_ id: String, until deadline: ContinuousClock.Instant) async -> Bool {
        // The worker can outlive a disconnected HTTP request. Let this download finish before starting another.
        var observedActive = false
        while !Task.isCancelled && ContinuousClock.now < deadline {
            let status: DownloadStatus? = try? await api.get("api/download/status", query: ["id": id], timeout: 4)
            if status?.active == true {
                observedActive = true
                percentage = status?.percent
            } else if status?.active == false || !observedActive {
                break
            }
            do { try await Task.sleep(for: .seconds(1)) }
            catch { return false }
        }
        let current: Video? = try? await api.get("api/details", query: ["id": id, "preview": "1"], timeout: 4)
        return current?.kept == true || current?.local == true
    }

    func toggleSaved(_ video: Video) async {
        do {
            let id = video.isTwitchReplay ? (video.sourceId ?? video.id) : video.id
            let result: APIReply = try await api.post("api/watchlist", body: [
                "id": id, "remove": video.watchlisted == true,
                "title": video.title, "thumbnail": video.thumbnail ?? "",
                "duration": video.duration ?? 0, "channel": video.channel ?? "",
            ])
            if detail?.id == video.id { detail?.watchlisted = result.saved }
            await reload()
        } catch { report(error) }
    }

    func refreshYouTubeHistory() async {
        guard let profile = profiles?.active else { return }
        do {
            let status: YouTubeHistoryStatus = try await api.get("api/google/watch-history")
            guard !Task.isCancelled, profiles?.active == profile, status.profile == profile else { return }
            let previous = youtubeHistory?.syncedAt
            if youtubeHistory != status { youtubeHistory = status }
            if status.syncedAt != previous { await reloadIndexedVideos() }
        } catch { /* The next status check will retry. */ }
    }

    func disconnectYouTubeHistory() async {
        do {
            let status: YouTubeHistoryStatus = try await api.post("api/google/watch-history/disconnect")
            guard profiles?.active == status.profile else { return }
            youtubeHistory = status
            historyNotice = nil
            await reloadIndexedVideos()
        } catch { historyNotice = error.localizedDescription }
    }

    func refreshGoogle() async {
        guard !connectingGoogle else { return }
        if let status: GoogleStatus = try? await api.get("api/google/status"), !Task.isCancelled, !connectingGoogle {
            google = status
        }
    }

    func connectGoogle(history: Bool = false) {
        guard googleConnectionTask == nil else { return }
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else {
            let message = "Ouvre la fenêtre de Fauteuil pour te connecter."
            if history { historyNotice = message } else { googleNotice = message }
            return
        }
        let authorization = GoogleAuthorization(window: window)
        connectingGoogle = true
        connectingYouTubeHistory = history
        if history { historyNotice = nil } else { googleNotice = nil }
        googleConnectionTask = Task {
            var state: String?
            var returnToWindow = false
            defer {
                authorization.finish(returnToWindow: returnToWindow)
                connectingGoogle = false
                connectingYouTubeHistory = false
                googleConnectionTask = nil
            }
            do {
                let signIn: GoogleSignIn = try await api.post("api/google/start",
                    body: ["native": true, "purpose": history ? "history" : "subscriptions"])
                state = signIn.state
                try authorization.start(signIn)
                var failedChecks = 0
                let deadline = Date().addingTimeInterval(270)
                while Date() < deadline {
                    let status: GoogleStatus
                    do {
                        status = try await api.get("api/google/status", query: ["state": signIn.state], timeout: 5)
                        failedChecks = 0
                    } catch {
                        failedChecks += 1
                        if failedChecks >= 5 || Task.isCancelled { throw error }
                        try await Task.sleep(for: .seconds(1))
                        continue
                    }
                    if !history { google = status }
                    if status.status == "connected" && status.connected {
                        returnToWindow = true
                        if history {
                            await refreshYouTubeHistory()
                        } else {
                            subscriptionNeedsConsent = false
                            refreshFeed(force: true)
                            Task { await refreshYouTubeHistory() }
                        }
                        return
                    }
                    if status.status == "error" {
                        returnToWindow = true
                        if history { historyNotice = status.message } else { googleNotice = status.message }
                        return
                    }
                    if let error = authorization.error { throw error }
                    try await Task.sleep(for: .seconds(1))
                }
                throw CatalogueAPI.Failure(text: "La demande de connexion Google a expiré.")
            } catch {
                if let state, !Task.isCancelled {
                    let _: APIReply? = try? await api.post("api/google/cancel", body: ["state": state])
                    if !history, let status: GoogleStatus = try? await api.get("api/google/status") { google = status }
                }
                if !(error is CancellationError) && !Task.isCancelled {
                    if history { historyNotice = error.localizedDescription } else { googleNotice = error.localizedDescription }
                }
            }
        }
    }

    func disconnectGoogle() async {
        googleConnectionTask?.cancel()
        do {
            let _: APIReply = try await api.post("api/google/disconnect")
            subscriptions = []
            subscriptionChannels = []
            subscriptionNotice = nil
            googleNotice = nil
            subscriptionNeedsConsent = false
            await refreshGoogle()
            refreshFeed(force: true)
        } catch { report(error) }
    }


    func selectProfile(_ id: String) async {
        guard !changingProfile else { return }
        changingProfile = true
        defer { changingProfile = false }
        do {
            let _: APIReply = try await api.post("api/profiles/select", body: ["id": id])
            episodeAlerts.useProfile(id)
            youtubeHistory = nil
            historyNotice = nil
            navigate(.home)
            await reload()
            await refreshYouTubeHistory()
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
            let _: APIReply = try await api.post("api/local/import", body: ["paths": urls.map(\.path)])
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
