import SwiftUI

enum SubscriptionScope: String, CaseIterable {
    case overview = "Aperçu"
    case new = "Nouveautés"
    case inProgress = "En cours"
    case toWatch = "À voir"
    case watched = "Vues"

    var sortOrder: Int {
        switch self {
        case .overview: return 0
        case .inProgress: return 1
        case .new: return 2
        case .toWatch: return 3
        case .watched: return 4
        }
    }
}

struct SubscriptionCatalogue {
    struct Entry: Identifiable {
        let video: Video
        let channel: SubscriptionChannel
        let state: SubscriptionScope
        var id: String { video.sourceId ?? video.id }
    }

    let channels: [SubscriptionChannel]
    let entries: [Entry]

    init(latest: [Video], channels: [SubscriptionChannel], library: [Video], now: Date = .now) {
        var channelsByID: [String: SubscriptionChannel] = [:]
        for channel in channels { channelsByID[channel.id] = channel }
        for video in latest {
            guard let channelID = video.channelId, !channelID.isEmpty, let title = video.channel, !title.isEmpty else { continue }
            if channelsByID[channelID] == nil { channelsByID[channelID] = SubscriptionChannel(id: channelID, title: title) }
        }
        let knownNames = Set(channelsByID.values.map { Self.normalized($0.title) })
        for video in latest where video.channelId?.isEmpty != false {
            guard let title = video.channel, !title.isEmpty else { continue }
            let name = Self.normalized(title)
            if !knownNames.contains(name) { channelsByID["name:" + name] = SubscriptionChannel(id: "name:" + name, title: title) }
        }
        let byName = Dictionary(grouping: channelsByID.values) { Self.normalized($0.title) }
        let pool = (latest + library).filter { !$0.id.hasPrefix("local:") || $0.sourceId != nil }
        var channelBySource: [String: SubscriptionChannel] = [:]
        for video in pool {
            let channel: SubscriptionChannel?
            if let exact = video.channelId, !exact.isEmpty {
                channel = channelsByID[exact]
            } else if let title = video.channel, let matches = byName[Self.normalized(title)], matches.count == 1 {
                channel = matches.first
            } else {
                channel = nil
            }
            if let channel {
                let id = video.sourceId ?? video.id
                if channelBySource[id] == nil { channelBySource[id] = channel }
            }
        }
        var byIdentity: [String: Video] = [:]
        for video in pool {
            let id = video.sourceId ?? video.id
            if channelBySource[id] != nil {
                byIdentity[id] = byIdentity[id].map { Self.merged($0, video) } ?? video
            }
        }

        self.channels = channelsByID.values.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let today = String(now.ISO8601Format().prefix(10))
        let cutoff = String(now.addingTimeInterval(-7 * 86400).ISO8601Format().prefix(10))
        let items: [Entry] = byIdentity.compactMap { id, video in
            guard let channel = channelBySource[id] else { return nil }
            let date = String((video.publishedAt ?? "").prefix(10))
            let state: SubscriptionScope
            if video.viewingState == .inProgress { state = .inProgress }
            else if video.viewingState == .watched { state = .watched }
            else if date >= cutoff && date <= today { state = .new }
            else { state = .toWatch }
            return Entry(video: video, channel: channel, state: state)
        }
        entries = items.sorted { first, second in
            if first.state != second.state { return first.state.sortOrder < second.state.sortOrder }
            if first.state == .inProgress {
                let a = first.video.progress?.updated ?? 0, b = second.video.progress?.updated ?? 0
                if a != b { return a > b }
            }
            if first.state == .watched {
                let a = first.video.lastWatchedAt, b = second.video.lastWatchedAt
                if a != b { return a > b }
            }
            let a = first.video.publishedAt ?? "", b = second.video.publishedAt ?? ""
            if a != b { return a > b }
            let order = first.video.title.localizedStandardCompare(second.video.title)
            return order == .orderedSame ? first.id < second.id : order == .orderedAscending
        }
    }

    private static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
    }

    private static func merged(_ saved: Video, _ indexed: Video) -> Video {
        // Keep a playable copy and the most recent viewing information for its source.
        let preferIndexed = !saved.offline || (saved.local != true && indexed.local == true)
        var video = preferIndexed ? indexed.withViewingHistory(from: saved) : saved.withViewingHistory(from: indexed)
        let publication = [saved.publishedAt, indexed.publishedAt].compactMap { $0 }
        video.publishedAt = publication.first { !$0.isEmpty }
        return video
    }

    func items(in scope: SubscriptionScope, channel: String) -> [Entry] {
        entries.filter { (scope == .overview || $0.state == scope) && (channel.isEmpty || $0.channel.id == channel) }
    }
}

struct SubscriptionsView: View {
    @ObservedObject var model: CatalogueModel
    @Binding var scope: SubscriptionScope
    @Binding var channel: String
    let configure: () -> Void
    let open: (Video, String) -> Void
    @State private var showingHistory = false

    private var columns: [GridItem] { [GridItem(.adaptive(minimum: 175, maximum: 260), spacing: 15)] }

    var body: some View {
        let catalogue = SubscriptionCatalogue(latest: model.subscriptions, channels: model.subscriptionChannels, library: model.library)
        VStack(alignment: .leading, spacing: 21) {
            if catalogue.entries.isEmpty && model.google?.connected != true {
                CinemaInvitation(title: "Tes abonnements", subtitle: "Retrouve les dernières vidéos des chaînes que tu suis sur YouTube.") {
                    GoogleAccountSummary(model: model, configure: configure, prominent: true)
                }
            } else {
                header
            }
            historyAuthorization
            if let notice = model.subscriptionNotice, !notice.isEmpty,
               model.google?.connected == true || !catalogue.entries.isEmpty {
                Text(notice).font(.callout).foregroundStyle(CinemaPalette.quiet)
            }
            if catalogue.entries.isEmpty {
                emptyFeed
            } else {
                filters(catalogue.channels)
                if scope == .overview { overview(catalogue) }
                else { results(catalogue.items(in: scope, channel: channel)) }
            }
        }
        .task { await model.refreshYouTubeHistory() }
        .sheet(isPresented: $showingHistory) { YouTubeHistoryView(model: model) }
        .onChange(of: catalogue.channels.map(\.id)) { ids in
            if !channel.isEmpty && !ids.contains(channel) { channel = "" }
        }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack { heading; Spacer(minLength: 18); account }
            VStack(alignment: .leading, spacing: 10) { heading; account }
        }
    }

    private var heading: some View {
        Text("Abonnements").font(CinemaPalette.display(43)).accessibilityAddTraits(.isHeader)
    }

    private var account: some View {
        HStack(spacing: 12) {
            GoogleAccountSummary(model: model, configure: configure)
            Button("Historique YouTube", systemImage: "clock.arrow.circlepath") { showingHistory = true }
                .buttonStyle(CinemaButtonStyle(prominent: false))
                .fixedSize()
            if model.refreshingFeed { ProgressView().controlSize(.small).accessibilityLabel("Actualisation des abonnements") }
        }
    }

    @ViewBuilder private var historyAuthorization: some View {
        if model.google?.connected == true, let title = model.youtubeHistory?.authorizationTitle {
            VStack(alignment: .leading, spacing: 8) {
                Text("Retrouve les vidéos déjà vues sur YouTube")
                    .font(.headline)
                Text("Une autorisation Google suffit pour actualiser l’historique automatiquement. Les identifiants et dates de visionnage sont chiffrés sur ce Mac.")
                    .font(.callout).foregroundStyle(CinemaPalette.quiet)
                    .fixedSize(horizontal: false, vertical: true)
                if model.connectingYouTubeHistory {
                    ProgressView("Autorisation Google en cours…").controlSize(.small)
                } else {
                    YouTubeHistoryAuthorizationButton(model: model, title: title)
                }
                if let notice = model.historyNotice, !notice.isEmpty {
                    Text(notice).font(.callout).foregroundStyle(CinemaPalette.copper)
                }
            }
        }
    }

    @ViewBuilder private var emptyFeed: some View {
        if model.google?.connected == true && !model.refreshingFeed && model.subscriptionNotice == nil {
            Text("Aucune vidéo longue dans tes abonnements pour l’instant.")
                .foregroundStyle(CinemaPalette.quiet)
        }
    }

    private func filters(_ channels: [SubscriptionChannel]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 13) { tabs; channelPicker(channels) }
            VStack(alignment: .leading, spacing: 9) { tabs; channelPicker(channels) }
        }
    }

    private var tabs: some View {
        Picker("État", selection: $scope) {
            ForEach(SubscriptionScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 470)
    }

    @ViewBuilder private func channelPicker(_ channels: [SubscriptionChannel]) -> some View {
        if !channels.isEmpty {
            Picker("Chaîne", selection: $channel) {
                Text("Toutes les chaînes").tag("")
                ForEach(channels) { item in Text(item.title).tag(item.id) }
            }.frame(maxWidth: 245)
        }
    }

    @ViewBuilder private func overview(_ catalogue: SubscriptionCatalogue) -> some View {
        let current = catalogue.items(in: .inProgress, channel: channel)
        let new = catalogue.items(in: .new, channel: channel)
        let toWatch = catalogue.items(in: .toWatch, channel: channel)
        shelf(.inProgress, entries: current)
        shelf(.new, entries: new)
        shelf(.toWatch, entries: toWatch)
        if current.isEmpty && new.isEmpty && toWatch.isEmpty {
            let watched = catalogue.items(in: .watched, channel: channel)
            if watched.isEmpty {
                Text("Aucune vidéo à afficher pour cette chaîne.").foregroundStyle(CinemaPalette.quiet)
            } else {
                shelf(.watched, entries: watched)
            }
        }
    }

    private func shelf(_ state: SubscriptionScope, entries: [SubscriptionCatalogue.Entry]) -> some View {
        let anchor = "subscriptions:" + state.rawValue
        return Shelf(title: state.rawValue, items: Array(entries.prefix(12)), cardWidth: 208, browse: { scope = state }) { entry in
            card(entry, anchor: anchor)
        }.id(anchor)
    }

    @ViewBuilder private func results(_ entries: [SubscriptionCatalogue.Entry]) -> some View {
        if entries.isEmpty {
            Text(emptyMessage).foregroundStyle(CinemaPalette.quiet)
        } else {
            if scope == .new {
                Text("Publiées ces 7 derniers jours").font(.callout).foregroundStyle(CinemaPalette.quiet)
            }
            LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                ForEach(entries) { entry in card(entry, anchor: "subscription:" + entry.id).id("subscription:" + entry.id) }
            }
        }
    }

    private var emptyMessage: String {
        switch scope {
        case .overview: return "Aucune vidéo à afficher."
        case .new: return "Aucune nouveauté non vue ces 7 derniers jours."
        case .inProgress: return "Aucune vidéo en cours."
        case .toWatch: return "Aucune vidéo à voir."
        case .watched: return "Aucune vidéo terminée."
        }
    }

    private func card(_ entry: SubscriptionCatalogue.Entry, anchor: String) -> some View {
        let video = entry.video
        let subtitle = [entry.channel.title, entry.state == .inProgress ? video.remainingLabel : nil]
            .compactMap { $0 }.joined(separator: " · ")
        return CoverButton(api: model.api, title: video.title, subtitle: subtitle, path: video.thumbnail,
                    progress: entry.state == .inProgress ? video.progress : nil, duration: video.durationLabel) {
            open(video, anchor)
        }
        .overlay(alignment: .topLeading) {
            statusBadge(entry.state).padding(7).allowsHitTesting(false).accessibilityHidden(true)
        }
        .accessibilityValue(entry.state == .new ? "Nouveau" : entry.state.rawValue)
        .onHover { model.anticipatePlayback(video, hovered: $0) }
    }

    private func statusBadge(_ state: SubscriptionScope) -> some View {
        let style: (String, String)
        switch state {
        case .new: style = ("Nouveau", "sparkle")
        case .inProgress: style = ("En cours", "play.circle")
        case .watched: style = ("Vue", "checkmark")
        default: style = ("À voir", "bookmark")
        }
        return Label(style.0, systemImage: style.1)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(state == .new ? CinemaPalette.copper : Color.black.opacity(0.82), in: Capsule())
            .foregroundStyle(state == .new ? CinemaPalette.background : CinemaPalette.light)
    }
}
