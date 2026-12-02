import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct CinemaInvitation<Actions: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let actions: () -> Actions
    @Environment(\.cinemaSeason) private var season
    private var ink: Color { season.palette.ink }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                copy.frame(minWidth: 315, idealWidth: 380, maxWidth: 420)
                artwork.frame(minWidth: 300, maxWidth: .infinity).frame(height: 328)
            }
            VStack(alignment: .leading, spacing: 0) {
                artwork.frame(height: 205)
                copy
            }
        }
        .background(ink)
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .overlay {
            RoundedRectangle(cornerRadius: 13).strokeBorder(season.palette.metal.opacity(0.52)).allowsHitTesting(false)
        }
    }

    private var copy: some View {
        VStack(alignment: .leading, spacing: 15) {
            Rectangle().fill(season.palette.metal).frame(width: 38, height: 2)
                .accessibilityHidden(true)
            Text(title)
                .font(CinemaPalette.display(45)).tracking(-1.9)
                .accessibilityAddTraits(.isHeader)
            Text(subtitle)
                .font(.system(size: 15)).foregroundStyle(CinemaPalette.quiet)
                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            actions().padding(.top, 5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(28)
    }

    private var artwork: some View {
        Group {
            if SeasonImages.image(season) != nil {
                SeasonalBackdrop(placement: .lobby, animated: true)
            } else {
                GeometryReader { geometry in
                    if let still = LobbyArtwork.image {
                        Image(nsImage: still).resizable().scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()
                    } else {
                        LinearGradient(colors: [season.palette.cloth, ink], startPoint: .topTrailing, endPoint: .bottomLeading)
                    }
                }
            }
        }
        .overlay { StageOrnaments() }
        .overlay(alignment: .topTrailing) { SeasonalSeal(season: season, size: 50).padding(18) }
        .accessibilityHidden(true)
    }
}

@MainActor private enum LobbyArtwork {
    static let image = Bundle.main.url(forResource: "salle-fauteuil", withExtension: "jpg").flatMap(NSImage.init(contentsOf:))
}

struct GoogleConnectionView: View {
    @ObservedObject var model: CatalogueModel
    @Environment(\.dismiss) private var dismiss
    @State private var choosingFile = false
    @State private var importing = false
    @State private var importError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 19) {
            ProgrammeHeader(title: "Connecter ton compte")
            Text("Fauteuil utilise ton compte Google pour retrouver tes abonnements YouTube.")
                .foregroundStyle(CinemaPalette.quiet)
                .fixedSize(horizontal: false, vertical: true)

            if model.google?.configured == true {
                GoogleAccountSummary(model: model, configure: {})
            } else {
                Text("Cette édition nécessite un fichier de configuration Google pour la première connexion.")
                    .foregroundStyle(CinemaPalette.quiet)
                    .fixedSize(horizontal: false, vertical: true)
                Link("Obtenir un fichier de connexion", destination: URL(string:
                    "https://github.com/NicoPFr/Fauteuil/blob/main/docs/CONFIGURER_GOOGLE.md#premi%C3%A8re-connexion")!)
                if let importError {
                    Text(importError).font(.callout).foregroundStyle(CinemaPalette.copper)
                }
                if importing { ProgressView().accessibilityLabel("Vérification du fichier") }
                else {
                    primaryButton("Choisir le fichier Google", icon: "doc.badge.plus") { choosingFile = true }
                }
            }
            HStack {
                Spacer()
                Button("Fermer") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(26).frame(width: 430)
        .background(CinemaPalette.background)
        .task { await model.refreshGoogle() }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.json]) { result in
            Task { await importClient(result) }
        }
        .onChange(of: model.google?.connected) { connected in
            if connected == true { dismiss() }
        }
    }

    private func importClient(_ result: Result<URL, Error>) async {
        importing = true
        importError = nil
        defer { importing = false }
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            struct File: Decodable {
                struct Client: Decodable { let client_id: String; let client_secret: String }
                let installed: Client
            }
            guard let file = try? JSONDecoder().decode(File.self, from: Data(contentsOf: url)) else {
                throw CatalogueAPI.Failure(text: "Choisis le fichier JSON d’un client Google « Application de bureau ».")
            }
            let _: APIReply = try await model.api.post("api/google/settings", body: [
                "client_id": file.installed.client_id, "client_secret": file.installed.client_secret,
            ])
            await model.refreshGoogle()
            if model.google?.connected != true { model.connectGoogle() }
        } catch { importError = error.localizedDescription }
    }
}
