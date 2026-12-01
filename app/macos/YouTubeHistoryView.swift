import SwiftUI

struct YouTubeHistoryStatus: Decodable {
    let profile: String
    let syncedAt: Double?
    let syncedVideoCount: Int
    let syncState: String
    let syncMessage: String
}

struct YouTubeHistoryView: View {
    @ObservedObject var model: CatalogueModel
    @Environment(\.dismiss) private var dismiss
    @State private var removing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            sectionHeading("Historique YouTube")
            Text("Fauteuil utilise l’activité YouTube fournie par Google pour reconnaître les vidéos déjà vues. Seuls leurs identifiants et dates de visionnage sont conservés, chiffrés sur ce Mac, dans le profil actif.")
                .fixedSize(horizontal: false, vertical: true)
            connection
            if let message = model.historyNotice, !message.isEmpty {
                Text(message).foregroundStyle(CinemaPalette.copper)
            }
            HStack(spacing: 10) {
                if hasAuthorization {
                    Button("Supprimer l’historique synchronisé", role: .destructive) { removing = true }
                        .disabled(model.connectingGoogle)
                }
                Spacer()
                Button("Terminé") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 485)
        .task { await model.refreshYouTubeHistory() }
        .confirmationDialog("Supprimer l’historique synchronisé sur ce Mac ?", isPresented: $removing, titleVisibility: .visible) {
            Button("Supprimer et arrêter la synchronisation", role: .destructive) {
                Task { await model.disconnectYouTubeHistory() }
            }
        }
    }

    private var hasAuthorization: Bool {
        guard let status = model.youtubeHistory else { return false }
        return status.syncState != "idle"
    }

    @ViewBuilder private var connection: some View {
        if let status = model.youtubeHistory, let updated = status.syncedAt {
            let date = Date(timeIntervalSince1970: updated).formatted(date: .abbreviated, time: .shortened)
            Text("\(status.syncedVideoCount.formatted()) vidéos vues sur YouTube · mis à jour le \(date)")
                .foregroundStyle(CinemaPalette.quiet)
        }

        if model.connectingYouTubeHistory {
            ProgressView("Autorisation Google en cours…").controlSize(.small)
        } else if let status = model.youtubeHistory {
            switch status.syncState {
            case "syncing":
                ProgressView("Google prépare l’historique…").controlSize(.small)
            case "error":
                Text(status.syncMessage).foregroundStyle(CinemaPalette.quiet)
                if status.syncMessage.contains("Data Portability API") {
                    Link("Ouvrir Data Portability dans Google Cloud", destination: URL(string:
                        "https://console.cloud.google.com/apis/library/dataportability.googleapis.com")!)
                }
            case "ready":
                Label("Synchronisation automatique active", systemImage: "checkmark.circle")
            case "expired", "one_time":
                Text(status.syncMessage.isEmpty
                     ? "Google demande une nouvelle autorisation pour les prochaines mises à jour."
                     : status.syncMessage)
                    .foregroundStyle(CinemaPalette.quiet)
                authorizationButton("Renouveler l’accès")
            default:
                Text("Choisis le compte YouTube que tu utilises pour tes abonnements et un accès de 30 ou 180 jours pour les mises à jour automatiques.")
                    .foregroundStyle(CinemaPalette.quiet)
                authorizationButton("Autoriser l’historique YouTube")
            }
        } else {
            ProgressView().controlSize(.small).accessibilityLabel("Vérification de l’historique")
        }
    }

    private func authorizationButton(_ title: String) -> some View {
        Button(title) { model.connectGoogle(history: true) }
            .buttonStyle(CinemaButtonStyle(prominent: true))
            .disabled(model.connectingGoogle)
    }
}
