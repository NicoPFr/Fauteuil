import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum YouTubeHistoryImport {
    private struct Event: Decodable {
        struct Detail: Decodable { let name: String? }
        let titleUrl: String?
        let time: String?
        let products: [String]?
        let details: [Detail]?
    }

    static func read(_ url: URL) throws -> [String: Double] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let file = try url.resourceValues(forKeys: [.fileSizeKey])
        guard let size = file.fileSize, size > 0, size <= 128 * 1024 * 1024 else {
            throw CatalogueAPI.Failure(text: "Sélectionne le fichier JSON de l’historique YouTube (128 Mio maximum).")
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> [String: Double] {
        let events: [Event]
        do { events = try JSONDecoder().decode([Event].self, from: data) }
        catch {
            throw CatalogueAPI.Failure(text: "Choisis le fichier watch-history.json de ton export YouTube.")
        }
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let standard = ISO8601DateFormatter()
        let knownProducts = Set(["youtube", "youtube music"])
        let latest = Date.now.addingTimeInterval(86400).timeIntervalSince1970
        var watched: [String: Double] = [:]
        for event in events {
            if let products = event.products, !products.isEmpty,
               !products.contains(where: { knownProducts.contains($0.lowercased()) }) { continue }
            if event.details?.contains(where: { $0.name?.localizedCaseInsensitiveContains("Google Ads") == true }) == true {
                continue
            }
            guard let url = event.titleUrl, let id = videoID(url), let timestamp = event.time,
                  let date = precise.date(from: timestamp) ?? standard.date(from: timestamp) else { continue }
            let seconds = date.timeIntervalSince1970
            guard seconds > 0 && seconds <= latest else { continue }
            watched[id] = max(watched[id] ?? 0, seconds)
        }
        guard !watched.isEmpty else {
            throw CatalogueAPI.Failure(text: "Aucune vidéo regardée n’a été trouvée dans ce fichier.")
        }
        return watched
    }

    private static func videoID(_ value: String) -> String? {
        guard let link = URLComponents(string: value),
              ["http", "https"].contains(link.scheme ?? ""),
              link.user == nil, link.password == nil, let host = link.host else { return nil }
        let id: String?
        switch host.lowercased() {
        case "youtu.be": id = link.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        case "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com":
            guard link.path == "/watch" else { return nil }
            id = link.queryItems?.first(where: { $0.name == "v" })?.value
        default: return nil
        }
        guard let id, id.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil else { return nil }
        return id
    }
}

struct YouTubeHistoryStatus: Decodable {
    let importedAt: Double?
    let videoCount: Int
}

struct YouTubeHistoryImportView: View {
    @ObservedObject var model: CatalogueModel
    @Environment(\.dismiss) private var dismiss
    @State private var choosing = false
    @State private var importing = false
    @State private var status: YouTubeHistoryStatus?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            sectionHeading("Historique YouTube")
            Text("Pour retrouver les vidéos vues sur YouTube, importe ton historique Google Takeout dans ce profil.")
                .fixedSize(horizontal: false, vertical: true)
            Text("Dans Takeout, sélectionne YouTube et YouTube Music, puis Historique au format JSON. Décompresse l’archive et choisis le fichier watch-history.json.")
                .foregroundStyle(CinemaPalette.quiet).fixedSize(horizontal: false, vertical: true)
            Link("Ouvrir Google Takeout", destination: URL(string: "https://takeout.google.com/")!)
            if let status, let imported = status.importedAt {
                let date = Date(timeIntervalSince1970: imported).formatted(date: .abbreviated, time: .shortened)
                Text("\(status.videoCount.formatted()) vidéos dans l’historique importé le \(date).")
                    .foregroundStyle(CinemaPalette.quiet)
            }
            if let message { Text(message).foregroundStyle(CinemaPalette.copper) }
            HStack(spacing: 10) {
                if importing { ProgressView().controlSize(.small).accessibilityLabel("Import de l’historique") }
                Spacer()
                Button("Terminé") { dismiss() }.disabled(importing)
                Button("Importer le fichier…") { choosing = true }.disabled(importing)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 470)
        .interactiveDismissDisabled(importing)
        .task {
            status = try? await model.api.get("api/google/watch-history")
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.json]) { result in
            Task {
                importing = true
                defer { importing = false }
                do {
                    status = try await model.importYouTubeHistory(result.get())
                    message = nil
                } catch { message = error.localizedDescription }
            }
        }
    }
}
