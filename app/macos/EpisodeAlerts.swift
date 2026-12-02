import SwiftUI
import UserNotifications

struct EpisodeAlert: Decodable, Identifiable {
    let id: String
    let seriesTitle: String
    let detectedAt: Double
    let read: Bool
    let delivered: Bool
    let video: Video
}

@MainActor
final class EpisodeAlertCenter: ObservableObject {
    private struct Feed: Decodable {
        let profile: String
        let items: [EpisodeAlert]
    }

    @Published private(set) var items: [EpisodeAlert] = []
    @Published private(set) var authorization: UNAuthorizationStatus?
    private var profile: String?
    private var delivering = false
    private var revision = 0
    var unread: [EpisodeAlert] { items.filter { !$0.read } }

    static var systemCenter: UNUserNotificationCenter? {
        guard Bundle.main.bundleIdentifier == "io.github.nicopfr.fauteuil" else { return nil }
        return .current()
    }

    func useProfile(_ selected: String?) {
        guard profile != selected else { return }
        revision += 1
        profile = selected
        items = []
    }

    func reload(_ api: CatalogueAPI) async {
        guard let profile else { return }
        let stamp = revision
        if let feed: Feed = try? await api.get("api/series/alerts"),
           !Task.isCancelled, stamp == revision, feed.profile == profile {
            items = feed.items
            await deliverIfAuthorized(api)
        }
    }

    func updatePermission() async {
        guard let center = Self.systemCenter else { return }
        authorization = await center.notificationSettings().authorizationStatus
    }

    func requestPermission(_ api: CatalogueAPI) async {
        guard let center = Self.systemCenter else { return }
        _ = try? await center.requestAuthorization(options: [.alert])
        await updatePermission()
        await deliverIfAuthorized(api)
    }

    func markRead(_ api: CatalogueAPI, id: String? = nil) async {
        let value: Any = id.map { $0 as Any } ?? true
        await update(api, body: ["read": value])
    }

    private func update(_ api: CatalogueAPI, body: [String: Any]) async {
        guard let profile else { return }
        revision += 1
        let stamp = revision
        var data = body
        data["profile"] = profile
        if let feed: Feed = try? await api.post("api/series/alerts", body: data),
           !Task.isCancelled, revision == stamp, feed.profile == profile {
            revision += 1
            items = feed.items
        }
    }

    private func deliverIfAuthorized(_ api: CatalogueAPI) async {
        guard !delivering, let profile, let center = Self.systemCenter else { return }
        let pending = unread.filter { !$0.delivered }
        guard let first = pending.first else { return }
        delivering = true
        defer { delivering = false }
        await updatePermission()
        guard self.profile == profile, authorization == .authorized || authorization == .provisional else { return }

        let content = UNMutableNotificationContent()
        if pending.count == 1 {
            content.title = "Nouvel épisode · \(first.seriesTitle)"
            content.body = first.video.title
        } else {
            content.title = "\(pending.count) nouveaux épisodes"
            content.body = pending.prefix(3).map(\.seriesTitle).reduce(into: [String]()) { names, title in
                if !names.contains(title) { names.append(title) }
            }.joined(separator: " · ")
        }
        content.userInfo = ["profile": profile, "episode": first.id]
        do {
            try await center.add(UNNotificationRequest(identifier: "fauteuil.episode.\(profile).\(first.id)",
                                                       content: content, trigger: nil))
            if self.profile == profile { await update(api, body: ["delivered": pending.map(\.id)]) }
        } catch { /* The in-app alert stays available even if macOS declines delivery. */ }
    }
}

struct EpisodeInboxButton: View {
    @ObservedObject var center: EpisodeAlertCenter
    let api: CatalogueAPI
    let open: (EpisodeAlert) -> Void
    @State private var visible = false
    @Environment(\.cinemaSeason) private var season

    var body: some View {
        Button {
            visible.toggle()
        } label: {
            Image(systemName: "bell")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(season.palette.ribbon)
                .frame(width: 31, height: 29)
                .overlay(alignment: .topTrailing) {
                    if !center.unread.isEmpty {
                        Circle().fill(season.palette.ribbon).frame(width: 7, height: 7).offset(x: -3, y: 1)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Nouveaux épisodes")
        .accessibilityLabel("Notifications d’épisodes")
        .accessibilityValue("\(center.unread.count) non lues")
        .popover(isPresented: $visible, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 14) {
                sectionHeading("Nouveaux épisodes")
                if center.items.isEmpty {
                    Text("Les prochaines sorties de tes séries suivies apparaîtront ici.")
                        .font(.callout).foregroundStyle(CinemaPalette.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 5) {
                            ForEach(center.items) { alert in
                                Button {
                                    visible = false
                                    open(alert)
                                } label: {
                                    HStack(spacing: 9) {
                                        Cover(api: api, path: alert.video.thumbnail)
                                            .frame(width: 64, height: 36)
                                            .clipShape(RoundedRectangle(cornerRadius: 4))
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(alert.seriesTitle).font(.callout.weight(.semibold)).lineLimit(1)
                                            Text(alert.video.episodeLabel ?? alert.video.title).font(.caption)
                                                .foregroundStyle(CinemaPalette.quiet).lineLimit(2)
                                        }
                                        Spacer(minLength: 0)
                                        if !alert.read { Circle().fill(season.palette.metal).frame(width: 6, height: 6) }
                                    }
                                    .padding(5).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }
                        }
                    }.frame(height: min(278, CGFloat(center.items.count) * 55))
                }
                HStack {
                    if !center.unread.isEmpty {
                        Button("Tout marquer comme lu") { Task { await center.markRead(api) } }
                    }
                    Spacer(minLength: 0)
                    if center.authorization == .notDetermined {
                        Button("Activer sur le Mac") { Task { await center.requestPermission(api) } }
                            .help("Recevoir les alertes dans le Centre de notifications de macOS")
                    }
                }
            }
            .padding(18).frame(width: 365)
            .background(season.palette.ink)
            .task {
                await center.updatePermission()
                await center.reload(api)
            }
        }
    }
}
