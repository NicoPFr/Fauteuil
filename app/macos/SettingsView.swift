import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var model: CatalogueModel
    @Environment(\.dismiss) private var dismiss
    @State private var profileName = ""
    @State private var playlistURL = ""
    @State private var importingCredentials = false
    @State private var oauthPending = false

    var body: some View {
        VStack(spacing: 13) {
            HStack {
                Text("Réglages").font(CinemaPalette.display(32))
                Spacer()
                Button("Terminé") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Form {
                Section("Profils") {
                    ForEach(model.profiles?.profiles ?? []) { profile in
                        HStack {
                            Text(profile.avatar + " " + profile.name)
                            Spacer()
                            if profile.id == model.profiles?.active { Image(systemName: "checkmark") }
                            else { Button("Utiliser") { Task { await model.selectProfile(profile.id) } } }
                            if profile.id != "default" {
                                Button("Supprimer", role: .destructive) {
                                    Task { await model.command("api/profiles/delete", body: ["id": profile.id]) }
                                }
                            }
                        }
                    }
                    HStack {
                        TextField("Nouveau profil", text: $profileName)
                        Button("Créer") {
                            Task {
                                await model.command("api/profiles", body: ["name": profileName])
                                profileName = ""
                            }
                        }.disabled(profileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                Section("Lecture") {
                    Toggle("Lire automatiquement l’épisode suivant", isOn: Binding(
                        get: { model.preferences.autoplay },
                        set: { value in Task { await model.setPreferences(autoplay: value) } }
                    ))
                    Picker("Vitesse", selection: Binding(
                        get: { model.preferences.speed },
                        set: { value in Task { await model.setPreferences(speed: value) } }
                    )) {
                        ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 2], id: \.self) { speed in
                            Text(speed.formatted() + "×").tag(speed)
                        }
                    }
                }
                Section("Compte Google") {
                    if let connection = model.google {
                        Text(connection.connected ? "Compte connecté" : "Compte déconnecté")
                        if !connection.message.isEmpty { Text(connection.message).font(.caption) }
                        if !connection.configured {
                            Button("Ouvrir la configuration Google Cloud…") {
                                Task { await model.command("api/google/setup", refresh: false) }
                            }
                            Button("Importer le fichier de configuration…") { importingCredentials = true }
                        } else if connection.connected {
                            Button("Se déconnecter") {
                                Task {
                                    await model.command("api/google/disconnect", refresh: false)
                                    await model.refreshGoogle()
                                    model.refreshFeed()
                                }
                            }
                        } else {
                            Button("Se connecter avec Google…") {
                                Task {
                                    await model.command("api/google/start", refresh: false)
                                    oauthPending = true
                                }
                            }
                        }
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                Section("Playlists") {
                    HStack {
                        TextField("Lien YouTube de la playlist", text: $playlistURL)
                        Button("Importer") {
                            Task {
                                await model.importPlaylist(playlistURL)
                                if model.failure == nil { dismiss() }
                            }
                        }.disabled(playlistURL.isEmpty)
                    }
                }
                Section("Stockage") {
                    if let storage = model.storage {
                        LabeledContent("Libre sur le volume", value: bytes(storage.availableBytes))
                        LabeledContent("Téléchargements conservés", value: bytes(storage.retainedVideoBytes))
                        LabeledContent("Téléchargements temporaires", value: bytes(storage.temporaryBytes))
                        LabeledContent("Jaquettes", value: bytes(storage.coverBytes))
                        Button("Nettoyer les jaquettes inutilisées") {
                            Task {
                                await model.command("api/storage/clean-covers", refresh: false)
                                await model.loadStorage()
                            }
                        }
                    }
                    ForEach(model.imports) { file in
                        HStack {
                            Text(file.title + (file.available ? "" : " (introuvable)"))
                            Spacer()
                            Button("Retirer le lien") {
                                Task {
                                    await model.command("api/local/unlink", body: ["path": file.path])
                                    await model.loadStorage()
                                }
                            }
                        }
                    }
                }
            }.formStyle(.grouped)
        }
        .padding(20)
        .frame(minWidth: 475, idealWidth: 550, minHeight: 420, idealHeight: 620)
        .task {
            async let usage: Void = model.loadStorage()
            await model.refreshGoogle()
            await usage
        }
        .task(id: oauthPending) {
            guard oauthPending else { return }
            repeat {
                await model.refreshGoogle()
                if model.google?.connected == true { model.refreshFeed(force: true); break }
                if model.google?.status == "error" { break }
                try? await Task.sleep(for: .seconds(2))
            } while !Task.isCancelled
        }
        .fileImporter(isPresented: $importingCredentials, allowedContentTypes: [.json]) { result in
            Task { await importGoogle(result) }
        }
        .alert("Fauteuil", isPresented: Binding(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } })) {
            Button("OK") { model.failure = nil }
        } message: { Text(model.failure ?? "") }
    }

    private func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }

    private func importGoogle(_ result: Result<URL, Error>) async {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            let json = try JSONSerialization.jsonObject(with: data) as? [String: [String: Any]]
            guard let installed = json?["installed"],
                  let id = installed["client_id"] as? String, let secret = installed["client_secret"] as? String else {
                throw CatalogueAPI.Failure(text: "Sélectionne le fichier OAuth d’une application de bureau.")
            }
            await model.command("api/google/settings", body: ["client_id": id, "client_secret": secret], refresh: false)
            await model.refreshGoogle()
        } catch { model.report(error) }
    }
}

struct SeriesForm: View {
    @ObservedObject var model: CatalogueModel
    @State private var title = ""
    @State private var channel = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeading("Suivre une série YouTube")
            TextField("Titre de la série", text: $title)
            TextField("Lien de la chaîne", text: $channel)
            HStack {
                Button("Suivre") {
                    Task {
                        await model.command("api/series/follow", body: ["title": title, "channel": channel])
                        if model.failure == nil { title = ""; channel = "" }
                    }
                }.disabled(title.isEmpty || channel.isEmpty)
                Button("Vérifier les nouveaux épisodes") { Task { await model.command("api/series/check") } }
            }
        }.frame(maxWidth: 450)
    }
}

struct PlayerScreen: View {
    let video: Video
    @ObservedObject var model: CatalogueModel
    @ObservedObject var playback: Playback

    @State private var controlsHovered = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                NativeVideoView(player: playback.player)
                if let subtitle = playback.subtitle {
                    VStack {
                        Spacer()
                        Text(subtitle).multilineTextAlignment(.center).font(.title3.weight(.semibold))
                            .padding(8).background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 4))
                            .padding(.bottom, model.fullScreen && controlsHovered ? 85 : 25)
                    }.allowsHitTesting(false)
                }
                if let error = playback.error {
                    VStack(spacing: 14) {
                        Text(error).multilineTextAlignment(.center)
                        Button("Revenir à la fiche") { Task { await model.closePlayer() } }
                    }
                    .padding(24)
                    .background(CinemaPalette.panel, in: RoundedRectangle(cornerRadius: 12))
                } else if playback.finished {
                    endScreen
                        .padding(20)
                } else if playback.waiting {
                    ProgressView().controlSize(.large).allowsHitTesting(false).accessibilityLabel("Mise en mémoire tampon")
                }
                if model.fullScreen && !playback.finished && playback.error == nil {
                    VStack {
                        Spacer()
                        controls
                            .opacity(controlsHovered ? 1 : 0)
                            .allowsHitTesting(controlsHovered)
                            .accessibilityHidden(!controlsHovered)
                            .frame(height: controlsHovered ? nil : 24, alignment: .bottom)
                            .clipped()
                            .background(.black.opacity(0.001))
                            .contentShape(Rectangle())
                            .onHover { controlsHovered = $0 }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            if !model.fullScreen && !playback.finished && playback.error == nil { controls }
        }
        .onChange(of: model.fullScreen) { _ in controlsHovered = false }
        .onExitCommand {
            if model.fullScreen { model.toggleFullScreen?() }
            else { Task { await model.closePlayer() } }
        }
    }

    private var controls: some View {
        PlayerControls(playback: playback, title: video.title, fullScreen: model.fullScreen,
                       back: { Task { await model.closePlayer() } }, toggleFullScreen: { model.toggleFullScreen?() })
    }

    private var endScreen: some View {
        VStack(alignment: .leading, spacing: 13) {
            if let next = playback.next {
                Cover(api: model.api, path: next.thumbnail)
                    .frame(height: 140)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                Text("Épisode suivant")
                    .font(.system(size: 10, weight: .bold)).tracking(2)
                    .textCase(.uppercase).foregroundStyle(CinemaPalette.copper)
                Text(next.title).font(CinemaPalette.display(33)).lineLimit(2)
                if let seconds = playback.countdown {
                    ProgressView("Lecture dans \(seconds) s", value: Double(15 - seconds), total: 15)
                        .font(.callout).monospacedDigit()
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { endActions(next) }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 8) { endActions(next) }
                }
            } else {
                Text("Fin de la lecture").font(CinemaPalette.display(33))
            }
            Button("Revenir à la fiche") { Task { await model.closePlayer() } }
                .buttonStyle(.plain).foregroundStyle(CinemaPalette.quiet)
        }
        .frame(maxWidth: 424, alignment: .leading)
        .padding(18)
        .background(CinemaPalette.panel, in: RoundedRectangle(cornerRadius: 15))
        .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(CinemaPalette.line) }
    }

    @ViewBuilder private func endActions(_ next: Video) -> some View {
        primaryButton("Lire l’épisode suivant", icon: "play.fill") { playback.onNext?(next) }
        if playback.countdown != nil {
            Button("Annuler le décompte", action: playback.stopAutoplay)
                .buttonStyle(CinemaButtonStyle(prominent: false))
        }
    }
}
