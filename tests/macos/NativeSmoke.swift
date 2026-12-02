import AppKit
import AVKit
import SwiftUI

@main
@MainActor
struct NativeSmoke {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                try testSeasonCalendar()
                try testSeasonalIcons()
                try testCinemaCopy()
                try testRankedProgramme()
                try testOrangeTVNavigation()
                try await testWindowedControls()
                try await run()
                print("PASS: native catalogue, opening clip, AVKit startup recovery, keyboard controls, return and saved position")
                exit(0)
            } catch {
                FileHandle.standardError.write(Data(("FAIL: " + String(describing: error) + "\n").utf8))
                exit(1)
            }
        }
        app.run()
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ reason: String) throws {
        if !condition() { throw CatalogueAPI.Failure(text: reason) }
    }

    private static func testSeasonCalendar() throws {
        let iso = ISO8601DateFormatter()
        let paris = TimeZone(identifier: "Europe/Paris")!
        let dates: [(String, CinemaSeason)] = [
            ("2026-11-30T23:15:00Z", .noel),
            ("2026-12-27T14:00:00Z", .reveillon),
            ("2027-01-03T22:59:00Z", .reveillon),
            ("2027-01-03T23:00:00Z", .hiver),
            ("2026-03-26T14:00:00Z", .printemps),
            ("2026-04-05T14:00:00Z", .paques),
            ("2027-03-28T14:00:00Z", .paques),
            ("2026-06-21T14:00:00Z", .musique),
            ("2026-07-14T14:00:00Z", .ete),
            ("2026-10-04T14:00:00Z", .automne),
            ("2026-10-31T14:00:00Z", .halloween),
            ("2026-11-03T14:00:00Z", .automne),
        ]
        for (text, expected) in dates {
            let date = iso.date(from: text)!
            try require(CinemaSeason.forDate(date, timeZone: paris) == expected, "Saison incorrecte le \(text).")
        }
    }

    private static func testSeasonalIcons() throws {
        var images = Set<Data>()
        for season in CinemaSeason.allCases {
            guard let icon = SeasonalAppIcon.image(for: season),
                  let pixels = icon.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let data = pixels.dataProvider?.data else {
                throw CatalogueAPI.Failure(text: "L’icône saisonnière ne peut pas être rendue.")
            }
            let bitmap = NSBitmapImageRep(cgImage: pixels)
            try require(bitmap.pixelsWide == 512 && bitmap.pixelsHigh == 512
                        && bitmap.colorAt(x: 0, y: 0)?.alphaComponent == 0,
                        "L’icône du Dock doit rester nette et entourée de transparence.")
            if let seat = bitmap.colorAt(x: 256, y: 256)?.usingColorSpace(.deviceRGB) {
                try require(seat.redComponent > seat.greenComponent + 0.25, "Le fauteuil doit rester rouge au centre de l’icône.")
            }
            images.insert(data as Data)
        }
        try require(images.count == CinemaSeason.allCases.count, "Chaque saison doit fournir une illustration distincte.")
    }

    private static func testCinemaCopy() throws {
        try require(CinemaCopy.label("  Épisode  12\n : les falaises   !  ") == "Épisode 12\u{202F}: les falaises\u{202F}!",
                    "Les titres doivent pouvoir revenir à la ligne sans conserver les espaces du catalogue.")
        let detail = CinemaHeadline.Style.detail
        try require(detail.pointSize(240) < detail.pointSize(430) && detail.pointSize(1_200) == 59,
                    "La taille du titre doit suivre sa colonne et rester bornée.")
    }

    private static func testRankedProgramme() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let sample = try decoder.decode([Video].self, from: Data("""
        [
          {"id":"a","title":"A","view_count":12},
          {"id":"b","title":"B","view_count":1000},
          {"id":"c","title":"C"},
          {"id":"b","title":"B","view_count":1000}
        ]
        """.utf8))
        let ranked = RankedProgramme(subscriptions: sample, trends: [])
        try require(ranked.fromSubscriptions && ranked.videos.map(\.id) == ["b", "a"],
                    "Les vues doivent classer les abonnements sans doublon.")
        let charts = RankedProgramme(subscriptions: [sample[2]], trends: Array(sample.prefix(2)))
        try require(!charts.fromSubscriptions && charts.videos.map(\.id) == ["a", "b"],
                    "Les tendances doivent conserver l’ordre publié par YouTube.")
    }

    private static func testOrangeTVNavigation() throws {
        try require(OrangeTVSection.allCases.map(\.url.path) == ["/en-direct/programmes-en-cours", "/replay", "/enregistreur"],
                    "Les raccourcis doivent viser les rubriques du portail Orange.")
        for section in OrangeTVSection.allCases {
            try require(OrangeTVBrowser.allows(section.url, topLevel: true), "Une page Orange est bloquée.")
        }
        try require(OrangeTVBrowser.allows(URL(string: "https://login.orange.fr/")!, topLevel: true),
                    "Orange doit pouvoir afficher son identification dans Fauteuil.")
        for text in ["https://orange.fr.example.org/", "https://tv.orange.fr@sub.example.org/",
                     "http://tv.orange.fr/", "https://tv.orange.fr:8765/", "http://127.0.0.1:8765/"] {
            try require(!OrangeTVBrowser.allows(URL(string: text)!, topLevel: true), "La vue Orange accepte une navigation externe.")
        }
        try require(OrangeTVBrowser.safariProduct(version: "27.2") == "Version/27.2 Safari/605.1.15",
                    "Orange doit reconnaître le produit WebKit compatible avec son lecteur Safari.")
        let current = URL(string: "https://tv.orange.fr/enregistreur/programme?code=interne#lecture")
        let browserURL = OrangeTVBrowser.handoffURL(current, section: .recordings)
        try require(browserURL.absoluteString == "https://tv.orange.fr/enregistreur/programme",
                    "La reprise dans Safari doit conserver le chemin du programme et utiliser sa session.")
        let login = URL(string: "https://login.orange.fr/?return_url=https://tv.orange.fr/enregistreur")
        try require(OrangeTVBrowser.handoffURL(login, section: .recordings) == OrangeTVSection.recordings.url,
                    "La reprise externe doit renvoyer à Orange depuis un éventuel écran de connexion.")
    }

    private static func videoSurface(in view: NSView, matching: @escaping (VideoSurface) -> Bool = { _ in true }) -> VideoSurface? {
        if let surface = view as? VideoSurface, matching(surface) { return surface }
        return view.subviews.lazy.compactMap { videoSurface(in: $0, matching: matching) }.first
    }

    private static func until(_ description: String, _ check: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(12)
        while !check() {
            try require(clock.now < deadline, description)
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private final class WithheldStartupFrames: AVPlayerItemVideoOutput, @unchecked Sendable {
        private let lock = NSLock()
        private var withheld = true

        func releaseFrames() { lock.withLock { withheld = false } }

        override func hasNewPixelBuffer(forItemTime itemTime: CMTime) -> Bool {
            lock.withLock { !withheld } && super.hasNewPixelBuffer(forItemTime: itemTime)
        }
    }

    private static func testAutomaticStartupRecovery(_ api: CatalogueAPI) async throws {
        let output = WithheldStartupFrames(pixelBufferAttributes: nil)
        let playback = Playback(api: api, makeStartupOutput: { output })
        playback.setVolume(0)
        let frame = NSRect(x: 0, y: 0, width: 400, height: 225)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = VideoSurface(player: playback.player)
        let id = "abcdefghijk"
        let video = try JSONDecoder().decode(Video.self, from: Data("{\"id\":\"\(id)\",\"title\":\"Vidéo HLS\"}".utf8))
        let source = PlaybackSource(id: id, path: "/unavailable/fixture.mp4",
                                    mediaUrl: "/api/stream/0123456789abcdef/index.m3u8", duration: 25, progressive: true)
        let start = 5.4
        playback.open(video, source: source, start: start, playlist: nil,
                      preferences: PlaybackPreferences(autoplay: false, speed: 1))
        var furthest = start
        try await until("Le lecteur ne se repositionne pas lorsque l’horloge avance sans nouvelles images.") {
            let position = playback.player.currentTime().seconds
            guard position.isFinite else { return false }
            furthest = max(furthest, position)
            return furthest > start + 0.8 && abs(position - start) < 0.35
        }
        try require(!playback.hasStarted && playback.waiting && playback.position <= start + 0.2,
                    "Un démarrage figé ne doit pas faire avancer la position affichée.")
        output.releaseFrames()
        try await until("Le flux doit démarrer après le repositionnement, sans interaction.") {
            playback.hasStarted && playback.playing && playback.position > start + 0.15
        }
        try require(playback.error == nil && playback.audioTracks.count == 2,
                    "Le démarrage du flux doit conserver les pistes audio.")
        await playback.close()
        window.orderOut(nil)
    }

    private static func testWindowedControls() async throws {
        let visibility = WindowedControlsVisibility(idleDelay: .milliseconds(150))
        let overControls = CGPoint(x: 220, y: 318)
        visibility.reveal()
        visibility.pointerMoved(to: overControls)
        try await until("Le curseur immobile au-dessus de la barre garde les commandes visibles.") {
            !visibility.visible
        }
        visibility.pointerMoved(to: overControls)
        try require(!visibility.visible, "Un survol répété à la même position réaffiche les commandes.")
        visibility.pointerMoved(to: CGPoint(x: 225, y: 318))
        try require(visibility.visible, "Bouger le curseur ne réaffiche pas les commandes.")
        visibility.setEditing(true)
        try await Task.sleep(for: .milliseconds(350))
        try require(visibility.visible, "Les commandes disparaissent pendant le réglage d’un curseur.")
        visibility.setEditing(false)
        try await until("Les commandes restent visibles après le réglage.") { !visibility.visible }
    }

    private static func verifySeriesBrowse(video: Video, group: CatalogueGroup) throws {
        var themedVideo = video
        themedVideo.theme = "Cinéma et animation"
        let themed = CatalogueGroup(id: group.id, title: group.title, videos: [themedVideo])
        let unknown = CatalogueGroup(id: "unknown", title: "Carnet du Nord", videos: [])
        let tracked = FollowedSeries(id: 1, title: group.title, channel: "@demonstration", episode: 1, video: video)
        let catalogue = SeriesBrowseCatalogue(groups: [unknown, themed], followed: [tracked])
        try require(catalogue.entries.count == 2, "Les séries suivies ne doivent pas apparaître en double.")
        try require(catalogue.featured?.id == group.id, "Une série suivie devrait pouvoir ouvrir l’aperçu.")
        try require(catalogue.themes.map(\.title) == ["Cinéma et animation"],
                    "L’aperçu ne doit pas créer un rayon fourre-tout.")
        try require(catalogue.filtered(by: .unclassified, query: "nord").map(\.id) == [unknown.id],
                    "Les séries sans thème doivent rester accessibles dans le catalogue.")
        try require(catalogue.filtered(by: .theme("Cinéma et animation"), query: "serie").map(\.id) == [group.id],
                    "Le catalogue combine le filtre par thème et la recherche sans accents.")
    }

    private static func verifySubscriptionCatalogue() throws {
        func video(_ properties: [String: Any]) throws -> Video {
            let item = properties.merging(["title": "Titre", "channel": "Créations du lac", "channelId": "lake"]) { current, _ in current }
            return try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject: item))
        }

        let fresh = try video(["id": "fresh", "publishedAt": "2026-12-01T10:01:00Z"])
        let old = try video(["id": "old", "publishedAt": "2026-11-12"])
        let watched = try video(["id": "watched", "publishedAt": "2026-11-07", "finishedAt": 90])
        let watchedOnYouTube = try video(["id": "youtubeWatch", "publishedAt": "2026-12-01", "youtubeWatchedAt": 100])
        let source = try video(["id": "resume", "finishedAt": 200])
        let local = try video(["id": "local:/film.mp4", "sourceId": "resume", "local": true,
                               "progress": ["current": 70, "duration": 120, "updated": 250]])
        let personal = try video(["id": "local:/personal.mp4", "local": true])
        let foreign = try video(["id": "foreign", "channelId": "other"])

        let catalogue = SubscriptionCatalogue(latest: [fresh],
            channels: [SubscriptionChannel(id: "lake", title: "Créations du lac")],
            library: [personal, local, source, old, watched, watchedOnYouTube, foreign],
            now: try Date("2026-12-01T18:00:00Z", strategy: .iso8601))
        try require(catalogue.items(in: .new, channel: "").map(\.id) == ["fresh"], "Une publication récente doit être une nouveauté.")
        try require(catalogue.items(in: .toWatch, channel: "lake").map(\.id) == ["old"], "Une ancienne vidéo non lue doit rester à voir.")
        try require(catalogue.items(in: .watched, channel: "").map(\.id) == ["youtubeWatch", "watched"], "Les vidéos vues dans Fauteuil ou sur YouTube doivent sortir des nouveautés.")
        let inProgress = catalogue.items(in: .inProgress, channel: "")
        try require(inProgress.count == 1 && inProgress.first?.video.id == local.id,
                    "Une reprise plus récente doit préférer la copie locale à sa fiche distante.")
        try require(catalogue.items(in: .overview, channel: "other").isEmpty,
                    "Le catalogue ne doit pas mélanger différentes chaînes qui portent le même nom.")
    }

    private static func verifyViewingStatePropagation() throws {
        func video(_ properties: [String: Any]) throws -> Video {
            let item = properties.merging(["title": "Titre"]) { current, _ in current }
            return try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject: item))
        }

        let model = CatalogueModel(api: CatalogueAPI(origin: URL(string: "http://127.0.0.1:8765")!, token: ""))
        let remote = try video(["id": "abcdefghijk"])
        let earlier = try video(["id": "abcdefghijk", "youtubeWatchedAt": 200])
        let offline = try video(["id": "local:/film.mp4", "sourceId": "abcdefghijk", "local": true,
                                 "progress": ["current": 70, "duration": 120, "updated": 100]])
        model.library = [offline, earlier]
        try require(model.indexedViewingState(for: remote).viewingState == .watched,
                    "Une vignette issue du flux doit afficher l’état enregistré dans la bibliothèque.")
        try require(model.resume.isEmpty, "Un visionnage YouTube plus récent prime sur une ancienne reprise.")
        let reprise = try video(["id": "local:/film.mp4", "sourceId": "abcdefghijk", "local": true,
                                  "progress": ["current": 75, "duration": 120, "updated": 300]])
        model.library = [earlier, reprise]
        try require(model.indexedViewingState(for: remote).viewingState == .inProgress,
                    "Une reprise locale plus récente doit remonter sur la fiche YouTube correspondante.")
        try require(model.resume.count == 1, "Les copies offline ne doivent pas dupliquer une reprise.")
    }

    private static func run() async throws {
        let args = CommandLine.arguments
        let api = CatalogueAPI(origin: URL(string: args[1])!, token: args[2])
        let health: APIReply = try await api.get("api/health")
        try require(health.ok == true, "Le lancement natif n’atteint pas le service local.")
        try await testAutomaticStartupRecovery(api)
        let (_, root) = try await api.session.data(from: api.origin)
        try require((root as? HTTPURLResponse)?.statusCode == 404, "La version native sert une interface web.")
        let model = CatalogueModel(api: api)
        let view = NSHostingView(rootView: CatalogueView(model: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 760),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        func key(_ text: String, code: UInt16 = 0, modifiers: NSEvent.ModifierFlags = [], repeatKey: Bool = false) -> Bool {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: repeatKey, keyCode: code)
            else { return false }
            return PlayerKeyboard.handle(event, in: window, model: model)
        }
        // Keep the test window off screen. The same hosting view is built by the installed application.
        window.layoutIfNeeded()
        await model.reload()
        try verifySubscriptionCatalogue()
        try verifyViewingStatePropagation()
        try require(model.library.count == 3, "La bibliothèque de test doit contenir les trois vidéos.")
        try require(model.featuredVideos.count == 3, "Les vidéos doivent pouvoir être mises à l’affiche.")
        let local = model.library.filter(LibraryScope.downloaded.includes)
        try require(local.count == 3, "La bibliothèque doit retrouver les trois vidéos locales.")
        try require(LibraryOrder.title.sort(local).first?.title == "Épisode 01", "Le tri doit suivre l’ordre des épisodes.")
        try require(local.filter { $0.matchesLibraryFilter("serie + demo") }.count == 2,
                    "Le filtre doit accepter le nom de série sans accents.")
        guard let video = model.library.first(where: { $0.id.hasSuffix("/Épisode 1.mp4") }) else {
            throw CatalogueAPI.Failure(text: "Premier épisode introuvable.")
        }
        model.open(video)
        guard let linkedSeries = model.seriesGroup(for: video) else {
            throw CatalogueAPI.Failure(text: "La fiche ne peut pas retrouver sa série.")
        }
        try verifySeriesBrowse(video: video, group: linkedSeries)
        model.detail = nil
        model.destination = .series
        window.layoutIfNeeded()
        model.destination = .home
        model.openSeries(linkedSeries, from: video)
        try require(model.detail == nil && model.collection?.catalogueID == linkedSeries.id,
                    "Le lien de la fiche doit ouvrir la série.")
        model.back()
        try require(model.detail?.id == video.id, "Le retour depuis la série doit retrouver sa fiche.")
        try await until("La fiche n’a pas été chargée.") { !model.loadingDetails }
        try require(model.detail?.id == video.id && model.detail?.description?.isEmpty == false, "La fiche ne conserve pas les métadonnées.")
        try require(model.playing == nil, "Ouvrir une fiche a lancé la lecture.")
        try await until("Les recommandations de la fiche n’ont pas été chargées.") { model.detailRecommendations != nil }
        guard let following = model.detailRecommendations?.next,
              following.id.hasSuffix("/Épisode 2.mp4") else {
            throw CatalogueAPI.Failure(text: "La fiche ne propose pas l’épisode suivant.")
        }
        try require(model.detailRecommendations?.recommendations?.first?.title == "Un autre film",
                    "La fiche doit proposer d’autres vidéos même si un épisode suivant existe.")
        model.open(following)
        try require(model.detail?.id == following.id, "La vignette liée n’ouvre pas sa fiche.")
        model.back()
        try await until("Impossible de revenir à la fiche précédente.") { !model.loadingDetails && model.detail?.id == video.id }
        let next: NextVideo = try await api.get("api/next", query: ["id": video.id])
        try require(next.next?.id.hasSuffix("/Épisode 2.mp4") == true, "L’épisode suivant n’a pas été identifié.")
        model.query = ""
        model.search()
        try require(model.searchTerm == nil, "Une recherche vide ne doit pas interroger le catalogue.")
        model.query = "https://www.youtube.com/shorts/abcdefghijk"
        model.search()
        try await until("La recherche n’affiche pas l’état d’erreur.") { !model.searching }
        try require(model.searchNotice?.contains("Shorts") == true && model.failure == nil, "Le résultat devrait rester dans la page de recherche.")
        model.back()
        model.open(video)
        try await until("La fiche n’a pas été rechargée après la recherche.") { !model.loadingDetails }
        model.play(video, from: 7)
        try require(model.playerVideo?.id == video.id && model.openingVideo?.id == video.id,
                    "Le clic doit ouvrir le lecteur avant que la source HTTP soit disponible.")
        func introPlayer() -> AVPlayer? {
            window.layoutIfNeeded()
            return videoSurface(in: view) { $0.videoLayer.player !== model.playback.player }?.videoLayer.player
        }
        try await until("Le générique ne se lance pas pendant l’attente.") {
            introPlayer()?.timeControlStatus == .playing
        }
        guard let intro = introPlayer() else { throw CatalogueAPI.Failure(text: "Générique introuvable.") }
        try require(intro.isMuted && model.openingVideo != nil, "Le générique doit être silencieux et réservé à l’attente.")
        try await until("Le générique doit s’arrêter à sa dernière image si l’attente se prolonge.") {
            intro.currentTime().seconds > 2.3 && intro.rate == 0
        }
        try await until("AVKit n’a pas lu le fichier HTTP local à la position demandée.") {
            model.playback.player.currentTime().seconds > 7.1 || model.failure != nil || model.playback.error != nil
        }
        try require(model.failure == nil && model.playback.error == nil && model.playing?.id == video.id,
                    model.failure ?? model.playback.error ?? "La vidéo n’est pas ouverte.")
        try require(model.openingVideo == nil && model.playback.hasStarted,
                    "Le générique doit disparaître au début de la lecture.")
        try await until("Le générique doit libérer son lecteur après le démarrage du film.") {
            introPlayer() == nil && intro.currentItem == nil
        }
        try await until("Le fichier de sous-titres n’est pas disponible.") { model.playback.hasSidecar }
        model.playback.toggleSubtitles()
        try require(model.playback.subtitle == "Sous-titre de test.", "Le lecteur ne synchronise pas les sous-titres.")
        try await until("La surface vidéo n’est pas montée dans la fenêtre.") {
            window.layoutIfNeeded()
            return videoSurface(in: view) != nil
        }
        let surface = videoSurface(in: view)
        let item = model.playback.player.currentItem
        let positionBeforeResizing = model.playback.player.currentTime().seconds
        for fullScreen in [true, false, true, false, true, false] {
            model.fullScreenTransitioning = true
            window.setContentSize(fullScreen ? NSSize(width: 1280, height: 760) : NSSize(width: 520, height: 360))
            model.fullScreen = fullScreen
            model.fullScreenTransitioning = false
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            try require(videoSurface(in: view) === surface && surface?.videoLayer.player === model.playback.player,
                        "Le passage entre les formats recrée la surface vidéo.")
            try require(model.playback.player.currentItem === item, "Le redimensionnement a remplacé la vidéo.")
        }
        try await until("La vidéo n’avance plus après les changements de format.") {
            model.playback.player.currentTime().seconds > positionBeforeResizing + 0.3
        }
        try require(model.playback.error == nil, "La lecture a échoué pendant le redimensionnement.")
        try require(!key("c", modifiers: .command) && !key("v", modifiers: .command)
                    && !key("f", modifiers: .command),
                    "Les commandes d’édition doivent rester dans la chaîne des raccourcis macOS.")
        var fullScreenRequests = 0
        model.toggleFullScreen = { fullScreenRequests += 1 }
        try require(key("f") && key("f", repeatKey: true) && fullScreenRequests == 1,
                    "Plein écran doit répondre une seule fois à une touche maintenue.")
        model.fullScreen = true
        try require(key("\u{1B}", code: 53) && fullScreenRequests == 2 && model.playing?.id == video.id,
                    "Échap doit sortir du plein écran en gardant la vidéo ouverte.")
        model.fullScreen = false
        try require(key(" ", code: 49), "Espace doit être interceptée par la fenêtre du lecteur.")
        try await until("La commande de pause est restée sans effet.") { !model.playback.playing }
        let pausedAt = model.playback.position
        try require(key("\u{F703}", code: 124), "La flèche droite doit être interceptée.")
        try await until("La flèche droite n’avance pas de dix secondes.") {
            abs(model.playback.position - (pausedAt + 10)) < 0.7
        }
        try require(key("\u{F702}", code: 123), "La flèche gauche doit être interceptée.")
        try await until("La flèche gauche ne recule pas de dix secondes.") {
            abs(model.playback.position - pausedAt) < 0.7
        }
        await model.playback.seek(12)
        try require(abs(model.playback.position - 12) < 1.5, "La barre de lecture ne permet pas de changer de position.")
        model.playback.setVolume(0.35)
        try require(abs(model.playback.player.volume - 0.35) < 0.01, "La commande de volume ne pilote pas le lecteur.")
        model.playback.toggleMute()
        try require(model.playback.player.isMuted && model.playback.muted, "La commande de sourdine ne pilote pas le lecteur.")
        let playerView = NSHostingView(rootView: NativeVideoView(player: model.playback.player))
        playerView.frame = NSRect(x: 0, y: 0, width: 960, height: 540)
        playerView.layoutSubtreeIfNeeded()
        try require(key("\u{1B}", code: 53), "Échap doit fermer le lecteur en mode fenêtre.")
        try await until("Quitter le lecteur au clavier doit revenir à la fiche.") {
            model.playing == nil && !model.loading
        }
        try require(model.playing == nil && model.detail?.id == video.id, "Quitter le lecteur doit revenir à la fiche.")
        let refreshed: Video = try await api.get("api/details", query: ["id": video.id])
        try require((refreshed.progress?.current ?? 0) >= 11, "La position AVKit n’a pas été enregistrée.")
        model.play(video, from: 8)
        try await until("Le générique ne se lance pas à la seconde ouverture.") { introPlayer() != nil }
        let cancelledIntro = introPlayer()
        await model.closePlayer()
        try await until("Le retour à la fiche doit libérer le générique.") {
            introPlayer() == nil && cancelledIntro?.currentItem == nil
        }
        try await Task.sleep(for: .seconds(1.6))
        try require(model.detail?.id == video.id && model.playerVideo == nil,
                    "La vidéo ne doit pas se rouvrir après une annulation.")
        try require(model.localSearchMatches("serie + demo").count == 2, "La recherche instantanée doit retrouver les deux épisodes.")
        try require(Video.suggestedEpisode(in: model.library)?.id == video.id, "La fiche de série doit reprendre l’épisode en cours.")
        model.play(video, from: 45.2)
        try await until("Le lecteur ne signale pas la fin de la vidéo.") { model.playback.finished }
        try await until("Le lecteur ne propose pas l’épisode suivant.") {
            model.playback.next?.id == next.next?.id && model.playback.countdown != nil
        }
        model.playback.stopAutoplay()
        await model.closePlayer()
        try require(model.library.first { $0.id == video.id }?.finishedAt != nil, "La fin de lecture n’a pas été enregistrée.")
        try require(Video.suggestedEpisode(in: model.library)?.id == next.next?.id,
                    "La série doit proposer l’épisode suivant après la fin de lecture.")
        guard let second = next.next else { throw CatalogueAPI.Failure(text: "Second épisode introuvable.") }
        model.play(video, from: 45.2)
        try await until("Le compte à rebours de cinq secondes n’a pas démarré.") {
            model.playback.countdown == 5
        }
        try await Task.sleep(for: .seconds(4))
        try require(model.playing?.id == video.id, "Le lecteur a enchaîné avant la fin du compte à rebours.")
        try await until("Le second épisode ne s’enchaîne pas automatiquement.") {
            model.playing?.id == second.id && model.playback.hasStarted
        }
        model.play(second, from: 45.2)
        try await until("Le lecteur ne recommande aucun autre titre après le dernier épisode.") {
            model.playback.recommendations.contains { $0.title == "Un autre film" }
        }
        try require(model.playing?.id == second.id && model.playback.countdown == nil,
                    "La fin de série doit laisser le choix dans le lecteur.")
        await model.closePlayer()
        for width in [480.0, 800, 1280] {
            view.frame.size.width = width
            view.layoutSubtreeIfNeeded()
            try require(view.fittingSize.width.isFinite, "La vue ne prend pas en charge le redimensionnement.")
        }
        try require(model.failure == nil, model.failure ?? "")
        window.orderOut(nil)
    }
}
