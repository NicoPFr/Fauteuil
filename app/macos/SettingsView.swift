import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var model: CatalogueModel
    @Environment(\.dismiss) private var dismiss
    @State private var profileName = ""
    @State private var playlistURL = ""
    @State private var importingCredentials = false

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
                    GoogleAccountSummary(model: model) { importingCredentials = true }
                    if model.google?.configured != true {
                        Button("Activer l’API YouTube dans Google Cloud…") {
                            Task { await model.command("api/google/setup", body: ["step": "api"], refresh: false) }
                        }
                        Link("Consulter le guide de connexion", destination: URL(string:
                            "https://github.com/NicoPFr/Fauteuil/blob/main/docs/CONFIGURER_GOOGLE.md")!)
                    } else if model.google?.connected == true {
                        Button("Se déconnecter") { Task { await model.disconnectGoogle() } }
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
            let _: APIReply = try await model.api.post("api/google/settings", body: ["client_id": id, "client_secret": secret])
            await model.refreshGoogle()
            if model.google?.connected != true { model.connectGoogle() }
        } catch { model.report(error) }
    }
}

struct GoogleAccountSummary: View {
    @ObservedObject var model: CatalogueModel
    let configure: () -> Void

    var body: some View {
        let status = model.google
        VStack(alignment: .leading, spacing: 9) {
            if model.connectingGoogle || status?.status == "pending" || status?.status == "exchanging" {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Confirme la connexion dans ton navigateur.")
                }
            } else if let status {
                if !status.configured {
                    Button(status.status == "configuration_required" ? "Réimporter la configuration Google…" : "Configurer Google…",
                           systemImage: "person.crop.circle.badge.plus", action: configure)
                } else if !status.connected || model.subscriptionNeedsConsent {
                    let reconnect = status.status == "reauthorize" || model.subscriptionNeedsConsent
                    Button(reconnect ? "Reconnecter Google" : "Connecter Google", systemImage: "person.crop.circle.badge.plus") {
                        model.connectGoogle()
                    }
                } else {
                    Label("Google connecté", systemImage: "checkmark.circle")
                }
                if let notice = model.googleNotice, !notice.isEmpty {
                    Text(notice).font(.callout).foregroundStyle(CinemaPalette.quiet)
                } else if status.status != "connected", !status.message.isEmpty {
                    Text(status.message).font(.callout).foregroundStyle(CinemaPalette.quiet)
                }
            } else {
                Button("Vérifier la connexion Google") { Task { await model.refreshGoogle() } }
            }
        }
        .buttonStyle(CinemaButtonStyle(prominent: false))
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
                Button("Actualiser les épisodes suivis") { Task { await model.refreshEpisodes(force: true) } }
                    .disabled(model.refreshingEpisodes)
            }
        }.frame(maxWidth: 450)
    }
}

struct PlayerScreen: View {
    let video: Video
    @ObservedObject var model: CatalogueModel
    @ObservedObject var playback: Playback

    @State private var fullScreenControlsHovered = false
    @StateObject private var windowedControls = WindowedControlsVisibility()

    private var playbackActive: Bool { playback.playing || playback.waiting }
    private var opening: Bool { model.openingVideo != nil || (playback.waiting && !playback.hasStarted) }

    private var controlsVisible: Bool {
        model.fullScreen ? fullScreenControlsHovered : windowedControls.visible || !playbackActive
    }

    var body: some View {
        ZStack {
            Color.black
            NativeVideoView(player: playback.player)
            if opening {
                ArtworkBackdrop(api: model.api, artwork: video.thumbnail, wide: false)
                Color.black.opacity(0.5).allowsHitTesting(false)
                ProgressView().controlSize(.large).accessibilityLabel("Ouverture de la vidéo")
                Color.clear.overlay(alignment: .topLeading) {
                    Button { Task { await model.closePlayer() } } label: {
                        Image(systemName: "chevron.left").frame(width: 36, height: 36)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Revenir à la fiche")
                    .padding(16)
                }
            } else {
                playbackFeedback
            }
        }
        .overlay(alignment: .bottom) {
            if !opening && !playback.finished && playback.error == nil {
                controls
                    .opacity(controlsVisible ? 1 : 0)
                    .allowsHitTesting(controlsVisible)
                    .accessibilityHidden(!controlsVisible)
                    .modifier(PlayerControlsHover(fullScreen: model.fullScreen, visible: controlsVisible,
                                                  onHover: { fullScreenControlsHovered = $0 }))
                    .animation(model.fullScreen ? nil : .easeOut(duration: 0.2), value: controlsVisible)
            }
        }
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            guard !model.fullScreen else { return }
            switch phase {
            case .active(let location):
                if playbackActive { windowedControls.pointerMoved(to: location) }
            case .ended:
                windowedControls.pointerExited()
            }
        }
        .onAppear {
            if playbackActive && !model.fullScreen { windowedControls.reveal() }
        }
        .onChange(of: playbackActive) { active in
            if active && !model.fullScreen { windowedControls.reveal() }
        }
        .onChange(of: model.fullScreen) { fullScreen in
            fullScreenControlsHovered = false
            windowedControls.reset()
            if !fullScreen && playbackActive { windowedControls.reveal() }
        }
        .onDisappear { windowedControls.reset() }
    }

    @ViewBuilder private var playbackFeedback: some View {
        if let subtitle = playback.subtitle {
            VStack {
                Spacer()
                Text(subtitle).multilineTextAlignment(.center).font(.title3.weight(.semibold))
                    .padding(8).background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 4))
                    .padding(.bottom, controlsVisible && !playback.finished && playback.error == nil ? 85 : 25)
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
            ZStack(alignment: .bottomTrailing) {
                LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)
                endScreen.padding(20)
            }
        } else if playback.waiting {
            ProgressView().controlSize(.large).allowsHitTesting(false).accessibilityLabel("Mise en mémoire tampon")
        }
    }

    private var controls: some View {
        PlayerControls(playback: playback, title: video.title, fullScreen: model.fullScreen,
                       back: { Task { await model.closePlayer() } }, toggleFullScreen: { model.toggleFullScreen?() },
                       onEditingChanged: { editing in
                           if !model.fullScreen { windowedControls.setEditing(editing) }
                       })
    }

    private var endScreen: some View {
        ViewThatFits(in: .vertical) {
            endContent.fixedSize(horizontal: false, vertical: true)
            ScrollView { endContent }
        }
        .frame(maxWidth: 370, alignment: .leading)
        .padding(18)
        .background(CinemaPalette.panel, in: RoundedRectangle(cornerRadius: 15))
        .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(CinemaPalette.line) }
    }

    private var endContent: some View {
        VStack(alignment: .leading, spacing: 13) {
            if let next = playback.next {
                Cover(api: model.api, path: next.thumbnail)
                    .frame(height: 108)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                Text("Épisode suivant")
                    .font(.system(size: 10, weight: .bold)).tracking(2)
                    .textCase(.uppercase).foregroundStyle(CinemaPalette.copper)
                Text(next.title).font(CinemaPalette.display(29)).lineLimit(2)
                if let episode = next.episodeLabel {
                    Text(episode).font(.caption.weight(.medium)).foregroundStyle(CinemaPalette.quiet)
                }
                if let seconds = playback.countdown {
                    ProgressView("Lecture dans \(seconds) s", value: Double(Playback.autoplayDelay - seconds),
                                 total: Double(Playback.autoplayDelay))
                        .font(.callout).monospacedDigit()
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { endActions(next) }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 8) { endActions(next) }
                }
            } else if playback.recommendations.isEmpty {
                Text("Fin de la lecture").font(CinemaPalette.display(33))
            }
            if !playback.recommendations.isEmpty {
                Text("À regarder ensuite").font(.headline)
                ForEach(playback.recommendations) { suggestion in
                    Button { playback.onNext?(suggestion) } label: {
                        HStack(spacing: 9) {
                            Cover(api: model.api, path: suggestion.thumbnail)
                                .frame(width: 68, height: 38)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                            Text(suggestion.title).lineLimit(2)
                            Spacer(minLength: 0)
                            Image(systemName: "play.fill").font(.caption)
                        }
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            HStack(spacing: 16) {
                Button("Revoir") {
                    playback.stopAutoplay()
                    model.play(video, from: 0, playlist: model.collection?.playlistID, fromEnd: true)
                }
                Button("Revenir à la fiche") { Task { await model.closePlayer() } }
            }.buttonStyle(.plain).foregroundStyle(CinemaPalette.quiet)
        }
    }

    @ViewBuilder private func endActions(_ next: Video) -> some View {
        primaryButton("Lire l’épisode suivant", icon: "play.fill") { playback.onNext?(next) }
        if playback.countdown != nil {
            Button("Annuler le décompte", action: playback.stopAutoplay)
                .buttonStyle(CinemaButtonStyle(prominent: false))
        }
    }
}

private struct PlayerControlsHover: ViewModifier {
    let fullScreen: Bool
    let visible: Bool
    let onHover: (Bool) -> Void

    func body(content: Content) -> some View {
        if fullScreen {
            content
                .frame(height: visible ? nil : 24, alignment: .bottom)
                .clipped()
                .background(.black.opacity(0.001))
                .contentShape(Rectangle())
                .onHover(perform: onHover)
        } else {
            content
        }
    }
}
