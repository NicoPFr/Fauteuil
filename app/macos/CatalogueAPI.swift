import Foundation

enum VideoViewingState {
    case inProgress
    case watched

    var title: String { self == .inProgress ? "En cours" : "Vue" }
    var symbol: String { self == .inProgress ? "play.circle" : "checkmark" }
}

struct Video: Decodable, Identifiable {
    struct Progress: Decodable {
        let current: Double
        let duration: Double
        let updated: Double?
    }

    let id: String
    let title: String
    let thumbnail: String?
    let description: String?
    let duration: Double?
    let channel: String?
    let genre: String?
    let tags: [String]?
    var theme: String?
    let local: Bool?
    let downloaded: Bool?
    var kept: Bool?
    var watchlisted: Bool?
    let resumeHidden: Bool?
    var progress: Progress?
    let addedAt: Double?
    var finishedAt: Double?
    var youtubeWatchedAt: Double?
    let historyAt: Double?
    let historySource: String?
    let viewCount: Int64?
    var lastWatchedAt: Double { max(finishedAt ?? 0, youtubeWatchedAt ?? 0) }
    var collection: String?
    var seriesId: String?
    var seasonNumber: Int?
    var episodeNumber: Int?
    var publishedAt: String?
    let channelId: String?
    var sourceId: String?
    var position: Int?
    var seriesPosition: Int?
    let playlistId: String?
    let start: Double?
    let notice: String?

    var offline: Bool { local == true || downloaded == true }
    var isTwitchReplay: Bool { (sourceId ?? id).hasPrefix("twitch:") }
    var transferTimeout: TimeInterval { isTwitchReplay ? 14_420 : 1_820 }
    var started: Bool { (progress?.current ?? 0) > 5 }
    var viewingState: VideoViewingState? {
        if started && (lastWatchedAt == 0 || (progress?.updated ?? 0) > lastWatchedAt) { return .inProgress }
        return lastWatchedAt > 0 ? .watched : nil
    }
    func withViewingHistory(from other: Video) -> Video {
        var video = self
        video.youtubeWatchedAt = [youtubeWatchedAt, other.youtubeWatchedAt].compactMap { $0 }.max()
        video.finishedAt = [finishedAt, other.finishedAt].compactMap { $0 }.max()
        if progress == nil || (other.progress?.updated ?? 0) > (progress?.updated ?? 0) {
            video.progress = other.progress
        }
        return video
    }

    var remainingLabel: String? {
        guard let progress, progress.current > 5,
              progress.duration > progress.current else { return nil }
        let minutes = ceil((progress.duration - progress.current) / 60)
        guard minutes.isFinite, minutes < Double(Int.max) else { return nil }
        return "\(Int(minutes)) min restantes"
    }
    var durationLabel: String? {
        guard let duration, duration.isFinite, duration >= 60 else { return nil }
        return "\(Int(duration / 60)) min"
    }
    var context: String { [channel, genre, durationLabel].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ") }
}

struct Playlist: Decodable, Identifiable {
    let id: String
    let title: String
    let thumbnail: String?
    let channel: String?
    let description: String?
    let total: Int?
    let items: [Video]?
}
struct Items<Item: Decodable>: Decodable { let items: [Item] }
struct SubscriptionChannel: Decodable, Identifiable {
    let id: String
    let title: String
}

struct Feed: Decodable {
    let items: [Video]
    let channels: [SubscriptionChannel]?
    let connected: Bool?
    let notice: String?
}
struct Profile: Decodable, Identifiable { let id: String; let name: String; let avatar: String }
struct Profiles: Decodable { let active: String; let profiles: [Profile] }
struct FollowedSeries: Decodable, Identifiable {
    let id: Int
    let title: String
    let channel: String
    let episode: Int?
    let video: Video?
}
struct SeriesUpdates: Decodable { let profile: String; let items: [FollowedSeries] }
struct PlaybackSource: Decodable {
    let id: String?
    let path: String
    let mediaUrl: String
    let duration: Double?
    let progressive: Bool?
}
struct DownloadStatus: Decodable {
    let active: Bool?
    let percent: Double?
}
struct NextVideo: Decodable {
    let next: Video?
    let recommendations: [Video]?
    let themed: Bool?
}
struct PlaybackPreferences: Decodable { var autoplay: Bool; var speed: Float }
struct GoogleSignIn: Decodable { let authorizationUrl: URL; let state: String }
struct GoogleStatus: Decodable { let connected: Bool; let configured: Bool; let status: String; let message: String }
struct LocalImport: Decodable, Identifiable {
    var id: String { path }
    let path: String
    let title: String
    let available: Bool
}
struct StorageUsage: Decodable {
    let availableBytes: Int64
    let retainedVideoBytes: Int64
    let temporaryBytes: Int64
    let coverBytes: Int64
}

struct APIReply: Decodable {
    let ok: Bool?
    let error: String?
    let saved: Bool?
    let added: Int?
    let skipped: Int?
}

struct CatalogueAPI {
    struct Failure: LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }

    let origin: URL
    let token: String
    let session: URLSession

    init(origin: URL, token: String) {
        self.origin = origin
        self.token = token
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 35
        configuration.timeoutIntervalForResource = 14_450
        session = URLSession(configuration: configuration)
    }

    func url(for path: String?) -> URL? {
        guard let path, !path.isEmpty,
              let url = URL(string: path, relativeTo: origin)?.absoluteURL else { return nil }
        if url.scheme == "https" { return url }
        guard url.scheme == origin.scheme, url.host == origin.host, url.port == origin.port else { return nil }
        return url
    }

    func get<T: Decodable>(_ path: String, query: [String: String] = [:], timeout: TimeInterval = 35) async throws -> T {
        var components = URLComponents(url: origin.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            // The gateway decodes form-style query strings, where a literal plus must be escaped.
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        return try await request(URLRequest(url: components.url!, timeoutInterval: timeout))
    }

    func post<T: Decodable>(_ path: String, body: [String: Any] = [:], timeout: TimeInterval = 35) async throws -> T {
        var outgoing = URLRequest(url: origin.appendingPathComponent(path), timeoutInterval: timeout)
        outgoing.httpMethod = "POST"
        outgoing.setValue("application/json", forHTTPHeaderField: "Content-Type")
        outgoing.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await request(outgoing)
    }

    func warmPlayback(for video: Video) async {
        guard !video.offline,
              video.id.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil else { return }
        let _: APIReply? = try? await post("api/play/warm", body: ["id": video.id], timeout: 5)
    }

    private func request<T: Decodable>(_ outgoing: URLRequest) async throws -> T {
        var outgoing = outgoing
        outgoing.setValue(token, forHTTPHeaderField: "X-Cinema-Import")
        let (data, response) = try await session.data(for: outgoing)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
            throw Failure(text: "La médiathèque locale ne répond pas.")
        }
        if let reply = try? JSONDecoder().decode(APIReply.self, from: data), let error = reply.error, !error.isEmpty {
            throw Failure(text: error)
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(T.self, from: data)
    }
}
