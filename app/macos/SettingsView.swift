import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: CatalogueModel
    @Environment(\.dismiss) private var dismiss
    @State private var profileName = ""
    @State private var playlistURL = ""
    @State private var googleSetup = false
    @AppStorage(CinemaAtmosphere.soundSetting) private var seasonalEntranceSound = true

    var body: some View {
        VStack(spacing: 13) {
            ProgrammeHeader(title: "Réglages")
            HStack {
                Spacer()
                Button("Terminé") { dismiss() }.keyboardShortcut(.defaultAction)
                    .buttonStyle(CinemaButtonStyle(prominent: true))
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
                Section("Son de l’application") {
                    Toggle("Son d’accueil", isOn: $seasonalEntranceSound)
                }
                Section("Compte Google") {
                    GoogleAccountSummary(model: model, configure: { googleSetup = true })
                    if model.google?.connected == true {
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
        .background(CinemaPalette.background)
        .task {
            async let usage: Void = model.loadStorage()
            await model.refreshGoogle()
            await usage
        }
        .sheet(isPresented: $googleSetup) { GoogleConnectionView(model: model) }
        .alert("Fauteuil", isPresented: Binding(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } })) {
            Button("OK") { model.failure = nil }
        } message: { Text(model.failure ?? "") }
    }

    private func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }

}

struct GoogleAccountSummary: View {
    @ObservedObject var model: CatalogueModel
    let configure: () -> Void
    var prominent = false

    var body: some View {
        let status = model.google
        VStack(alignment: .leading, spacing: 9) {
            if model.connectingGoogle || status?.status == "pending" || status?.status == "exchanging" {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Autorisation Google en cours…")
                }
            } else if let status {
                if !status.configured {
                    Button(status.status == "configuration_required" ? "Réparer la connexion…" : "Options de connexion…",
                           systemImage: "person.crop.circle.badge.plus", action: configure)
                } else if !status.connected || model.subscriptionNeedsConsent {
                    let reconnect = status.status == "reauthorize" || model.subscriptionNeedsConsent
                    Button(reconnect ? "Reconnecter Google" : "Continuer avec Google", systemImage: "person.crop.circle.badge.plus") {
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
                ProgressView().controlSize(.small).accessibilityLabel("Vérification de la connexion Google")
            }
        }
        .buttonStyle(CinemaButtonStyle(prominent: prominent))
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
                        if model.failure == nil {
                            title = ""
                            channel = ""
                            await model.refreshEpisodes()
                        }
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

    @StateObject private var visibility = PlayerControlsVisibility()
    @State private var expandsFinalFrame = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var opening: Bool { model.openingVideo != nil || (playback.waiting && !playback.hasStarted) }
    private var showsEnding: Bool { playback.finished && !opening && playback.error == nil && !expandsFinalFrame }
    private var leadSuggestion: Video? { playback.next ?? playback.recommendations.first }
    private var canAutoHide: Bool { playback.playing && !opening && !playback.finished && playback.error == nil }
    private var controlsVisible: Bool { visibility.visible || !canAutoHide }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let margin: CGFloat = size.width < 660 ? 16 : 28
            let insetWidth = min(236, size.width * 0.34, size.height * 0.48)
            let insetHeight = insetWidth * 9 / 16
            ZStack(alignment: .topLeading) {
                Color.black
                if showsEnding { endingBackdrop }
                NativeVideoView(player: playback.player)
                    .frame(width: showsEnding ? insetWidth : size.width,
                           height: showsEnding ? insetHeight : size.height)
                    .background {
                        if showsEnding { Cover(api: model.api, path: video.thumbnail) }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: showsEnding ? 8 : 0))
                    .overlay { if showsEnding { expandFinalFrameButton } }
                    .padding(showsEnding ? margin : 0)
                if opening {
                    PlaybackIntro(api: model.api, artwork: video.thumbnail).allowsHitTesting(false)
                    Color.clear.overlay(alignment: .topLeading) {
                        Button { Task { await model.closePlayer() } } label: {
                            Image(systemName: "chevron.left").frame(width: 36, height: 36)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Revenir à la fiche")
                        .padding(16)
                    }
                } else if showsEnding {
                    endScreen.frame(maxWidth: 650, maxHeight: .infinity, alignment: .bottomLeading)
                        .padding(.top, margin + insetHeight + 14)
                        .padding([.horizontal, .bottom], margin)
                } else if playback.finished && playback.error == nil {
                    Button("Afficher les suggestions") { expandsFinalFrame = false }
                        .buttonStyle(CinemaButtonStyle(prominent: false))
                        .padding(margin)
                } else {
                    playbackFeedback.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(width: size.width, height: size.height)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: showsEnding)
        }
        .background {
            PlayerPointerTracking(hideCursor: canAutoHide && !visibility.visible,
                                  moved: visibility.pointerMoved, exited: visibility.pointerExited)
        }
        .overlay(alignment: .bottom) {
            if !opening && !playback.finished && playback.error == nil {
                controls
                    .frame(maxWidth: 760)
                    .padding(.horizontal, 12).padding(.bottom, 14)
                    .opacity(controlsVisible ? 1 : 0)
                    .allowsHitTesting(controlsVisible)
                    .accessibilityHidden(!controlsVisible)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: controlsVisible)
            }
        }
        .onAppear { if canAutoHide { visibility.reveal() } }
        .onChange(of: canAutoHide) { active in
            if active { visibility.reveal() }
            else { visibility.reset() }
        }
        .onChange(of: model.fullScreen) { _ in
            visibility.reset()
            if canAutoHide { visibility.reveal() }
        }
        .onChange(of: playback.finished) { finished in
            if !finished { expandsFinalFrame = false }
        }
        .onDisappear { visibility.reset() }
    }

    @ViewBuilder private var playbackFeedback: some View {
        if let subtitle = playback.subtitle {
            VStack {
                Spacer()
                Text(subtitle).multilineTextAlignment(.center).font(.title3.weight(.semibold))
                    .padding(8).background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 4))
                    .padding(.bottom, controlsVisible && !playback.finished && playback.error == nil ? 107 : 25)
            }.allowsHitTesting(false)
        }
        if let error = playback.error {
            VStack(spacing: 14) {
                Text(error).multilineTextAlignment(.center)
                Button("Réessayer") { model.play(video, from: playback.position, playlist: playback.playlistID, fromEnd: true) }
                    .buttonStyle(CinemaButtonStyle(prominent: true))
                Button("Revenir à la fiche") { Task { await model.closePlayer() } }
                    .buttonStyle(CinemaButtonStyle(prominent: false))
            }
            .padding(24)
            .background(CinemaPalette.panel, in: RoundedRectangle(cornerRadius: 12))
        } else if playback.waiting {
            ProgressView().controlSize(.large).allowsHitTesting(false).accessibilityLabel("Mise en mémoire tampon")
        }
    }

    private var controls: some View {
        PlayerControls(playback: playback, title: video.title, fullScreen: model.fullScreen,
                       back: { Task { await model.closePlayer() } }, toggleFullScreen: { model.toggleFullScreen?() },
                       onEditingChanged: visibility.setEditing)
    }

    private var endScreen: some View {
        ViewThatFits(in: .vertical) {
            endContent.fixedSize(horizontal: false, vertical: true)
            ScrollView { endContent }
        }
    }

    private var endingBackdrop: some View {
        ZStack {
            AuditoriumBackdrop()
            if let artwork = leadSuggestion?.thumbnail ?? video.thumbnail {
                Cover(api: model.api, path: artwork, size: .feature)
            }
            LinearGradient(colors: [.black.opacity(0.80), .black.opacity(0.36), .clear],
                           startPoint: .leading, endPoint: .trailing)
            LinearGradient(colors: [.clear, .black.opacity(0.24), .black.opacity(0.95)],
                           startPoint: .top, endPoint: .bottom)
        }
        .accessibilityHidden(true).allowsHitTesting(false)
    }

    private var expandFinalFrameButton: some View {
        Button {
            playback.stopAutoplay()
            expandsFinalFrame = true
        } label: {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(.white.opacity(0.38))
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(8).background(.black.opacity(0.75), in: Circle()).padding(6)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Agrandir le lecteur")
        .accessibilityLabel("Agrandir le lecteur du programme terminé")
    }

    private var endContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let suggestion = leadSuggestion {
                Text(playback.next == nil ? "À regarder ensuite" : "Épisode suivant")
                    .font(.caption.weight(.semibold)).tracking(1.6)
                    .textCase(.uppercase).foregroundStyle(CinemaPalette.copper)
                Text(suggestion.title).font(CinemaPalette.display(44)).lineLimit(2).minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
                let context = suggestion.episodeLabel ?? suggestion.context
                if !context.isEmpty {
                    Text(context).font(.callout.weight(.medium)).lineLimit(1).foregroundStyle(.white.opacity(0.82))
                }
                if let description = suggestion.description?.trimmingCharacters(in: .whitespacesAndNewlines), !description.isEmpty {
                    Text(description).font(.callout).lineLimit(2).foregroundStyle(.white.opacity(0.86))
                }
                if let seconds = playback.countdown {
                    ProgressView("Lecture dans \(seconds) s", value: Double(Playback.autoplayDelay - seconds),
                                 total: Double(Playback.autoplayDelay))
                        .font(.callout).monospacedDigit().frame(maxWidth: 280)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { endActions(suggestion) }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 8) { endActions(suggestion) }
                }
            } else {
                Text("Fin de la lecture").font(CinemaPalette.display(38)).accessibilityAddTraits(.isHeader)
            }
            let alternatives = playback.recommendations.filter { $0.id != leadSuggestion?.id }
            if !alternatives.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(alternatives) { suggestion in
                            Button { playback.onNext?(suggestion) } label: {
                                HStack(spacing: 7) {
                                    Cover(api: model.api, path: suggestion.thumbnail)
                                        .frame(width: 58, height: 34)
                                        .clipShape(RoundedRectangle(cornerRadius: 4))
                                    Text(suggestion.title).font(.caption).lineLimit(2)
                                        .frame(width: 99, alignment: .leading)
                                }
                                .padding(5)
                                .background(.black.opacity(0.46), in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
                .accessibilityLabel("Autres suggestions")
            }
            HStack(spacing: 16) {
                Button("Revoir") {
                    playback.stopAutoplay()
                    model.play(video, from: 0, playlist: model.collection?.playlistID, fromEnd: true)
                }
                Button("Revenir à la fiche") { Task { await model.closePlayer() } }
            }.buttonStyle(.plain).font(.callout.weight(.medium)).foregroundStyle(.white.opacity(0.83))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func endActions(_ suggestion: Video) -> some View {
        let title = playback.next != nil ? "Lire l’épisode suivant"
            : ((suggestion.start ?? 0) > 0 ? "Reprendre" : "Lire")
        ProjectionPlayButton(title: title) { playback.onNext?(suggestion) }
        if playback.countdown != nil {
            Button("Annuler le décompte", action: playback.stopAutoplay)
                .buttonStyle(CinemaButtonStyle(prominent: false))
        }
    }
}
