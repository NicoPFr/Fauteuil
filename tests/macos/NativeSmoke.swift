import AppKit
import AVKit
import ScreenCaptureKit
import SwiftUI

@main
@MainActor
struct NativeSmoke {
    private static let hostedCI = ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true"

    static func main() {
        let args = CommandLine.arguments
        let offlineOnly = args.contains("--offline-playback-only")
        let twitchOnly = args.contains("--twitch-only")
        if offlineOnly || twitchOnly {
            Task {
                do {
                    if twitchOnly {
                        let api = CatalogueAPI(origin: URL(string: args[1])!, token: args[2])
                        try await testTwitchReplaySearch(api)
                        print("PASS: native Twitch replay search and details")
                    }
                    if offlineOnly {
                        try await testOfflinePlaybackDuringDownload()
                        print("PASS: offline playback during a sequential download queue")
                    }
                    exit(0)
                } catch {
                    FileHandle.standardError.write(Data(("FAIL: " + String(describing: error) + "\n").utf8))
                    exit(1)
                }
            }
            RunLoop.main.run()
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(hostedCI ? .accessory : .prohibited)
        Task {
            do {
                try testSeasonCalendar()
                try testSeasonalIcons()
                try testSeasonalIconRotation()
                try testCinemaCopy()
                try testReleaseMetadata()
                try testInstallationPrompt()
                try testCompiledInstallation()
                try testRankedProgramme()
                try testShelfPaging()
                try testOrangeTVNavigation()
                try testOrangeCaptureDiagnostics()
                try await testPlayerControls()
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

    private static func testReleaseMetadata() throws {
        let stable = URL(string: "https://github.com/NicoPFr/Fauteuil/releases/tag/v1.5.29")!
        let beta = URL(string: "https://github.com/NicoPFr/Fauteuil/releases/tag/v1.5.30-beta")!
        let other = URL(string: "https://github.com/Autre/Fauteuil/releases/tag/v1.5.29")!
        try require(FauteuilRelease(redirect: stable)?.tag == "v1.5.29" &&
                    FauteuilRelease(redirect: beta) == nil && FauteuilRelease(redirect: other) == nil,
                    "Seule une release stable du dépôt Fauteuil peut servir de mise à jour.")
        try require(FauteuilVersion("1.5.10")! > FauteuilVersion("1.5.9")!,
                    "La comparaison des versions doit traiter les composants comme des nombres.")
        let digest = String(repeating: "a", count: 64)
        let asset = "Fauteuil-macOS-Intel.zip"
        let entry = "\(digest)  \(asset)"
        try require(FauteuilRelease.checksum(named: asset, in: entry) == digest &&
                    FauteuilRelease.checksum(named: asset, in: entry + "\n" + entry) == nil,
                    "L’empreinte retenue doit correspondre à une seule entrée du manifeste.")
    }

    private static func testInstallationPrompt() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("fauteuil-install-prompt-" + UUID().uuidString)
        let suite = "fauteuil.install-prompt-test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? files.removeItem(at: root)
        }
        let applications = root.appendingPathComponent("Applications", isDirectory: true)
        let source = root.appendingPathComponent("Downloads/Fauteuil.app", isDirectory: true)
        let installed = applications.appendingPathComponent("Fauteuil.app", isDirectory: true)

        func writeBundle(_ url: URL, build: String) throws {
            let contents = url.appendingPathComponent("Contents", isDirectory: true)
            try files.createDirectory(at: contents, withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: [
                "CFBundleIdentifier": AppDeployment.identifier,
                "CFBundleShortVersionString": "1.5.31",
                "CFBundleVersion": build,
            ], format: .xml, options: 0)
            try data.write(to: contents.appendingPathComponent("Info.plist"))
        }

        func offers(_ url: URL, manual: Bool = false, arguments: [String] = ["Fauteuil"]) -> Bool {
            AppDeployment.canOfferInstallation(for: url, manual: manual, arguments: arguments,
                                              in: [applications], defaults: defaults)
        }

        try writeBundle(source, build: "67")
        try writeBundle(installed, build: "67")
        try require(offers(source) && !offers(installed),
                    "La proposition d’installation doit concerner uniquement la copie téléchargée.")
        let launch = AppDeployment.relaunchConfiguration()
        try require(launch.createsNewApplicationInstance && !launch.allowsRunningApplicationSubstitution,
                    "La relance doit empêcher macOS de substituer une copie déjà ouverte.")
        try require(AppDeployment.offer(for: source, in: [applications], includeInstalledCopy: false) == nil,
                    "Une copie déjà à jour ne doit pas provoquer de relance automatique.")
        try require(!offers(source, arguments: ["Fauteuil", "-psn_0_1"] + launch.arguments),
                    "Une relance après installation ne doit jamais rouvrir l’assistant.")
        AppDeployment.deferInstallation(of: source, defaults: defaults)
        try require(!offers(source) && offers(source, manual: true),
                    "Plus tard doit mémoriser le choix tout en laissant la commande du menu disponible.")
        try writeBundle(source, build: "68")
        try require(offers(source), "Un nouveau build peut à nouveau proposer l’installation.")
        guard case .replace(let destination) = AppDeployment.offer(for: source, in: [applications], includeInstalledCopy: false) else {
            throw CatalogueAPI.Failure(text: "Un build plus récent doit remplacer la copie installée.")
        }
        try require(destination == installed, "Le build plus ancien doit être remplacé dans Applications.")
    }

    private static func testCompiledInstallation() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("fauteuil-installation-\(UUID().uuidString)")
        defer { try? files.removeItem(at: root) }
        let installed = root.appendingPathComponent("Applications/Fauteuil.app")
        let candidate = root.appendingPathComponent("Downloads/Fauteuil.app")
        let runtimePath = "Contents/Resources/runtime/\(AppDeployment.architecture)/bin"

        func writeBundle(_ bundle: URL, build: String, compiled: Bool, tools: [String]) throws {
            let executableFolder = bundle.appendingPathComponent("Contents/MacOS")
            let runtime = bundle.appendingPathComponent(runtimePath)
            try files.createDirectory(at: executableFolder, withIntermediateDirectories: true)
            try files.createDirectory(at: runtime, withIntermediateDirectories: true)
            let plist: [String: Any] = [
                "CFBundleIdentifier": AppDeployment.identifier,
                "CFBundlePackageType": "APPL",
                "CFBundleExecutable": "Cinema",
                "CFBundleShortVersionString": "1.5.33",
                "CFBundleVersion": build,
                "FauteuilCompiledService": compiled,
            ]
            let info = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try info.write(to: bundle.appendingPathComponent("Contents/Info.plist"))
            let standIn = URL(fileURLWithPath: "/usr/bin/true")
            try files.copyItem(at: standIn, to: executableFolder.appendingPathComponent("Cinema"))
            for tool in tools {
                try files.copyItem(at: standIn, to: runtime.appendingPathComponent(tool))
            }
            let codesign = Process()
            codesign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            codesign.arguments = ["--force", "--sign", "-", bundle.path]
            try codesign.run()
            codesign.waitUntilExit()
            try require(codesign.terminationStatus == 0, "Impossible de signer le bundle de test.")
        }

        try writeBundle(installed, build: "72", compiled: false, tools: ["python3"])
        try AppDeployment.validate(installed, requiresRuntime: true)
        try writeBundle(candidate, build: "73", compiled: true, tools: ["fauteuil-service", "ffmpeg"])
        do {
            try AppDeployment.install(candidate, at: installed, replacing: true)
            throw CatalogueAPI.Failure(text: "Une candidate sans FFprobe a remplacé l’ancienne version.")
        } catch let error as AppDeployment.Failure {
            try require(error.message == "Cette mise à jour ne correspond pas à ton Mac." &&
                        AppDeployment.installedIdentity(installed)?.build == 72,
                        "Une mise à jour incomplète doit laisser la version précédente en place.")
        }

        try files.removeItem(at: candidate)
        try writeBundle(candidate, build: "73", compiled: true, tools: ["fauteuil-service", "ffmpeg", "ffprobe"])
        try AppDeployment.install(candidate, at: installed, replacing: true)
        try AppDeployment.validate(installed, requiresRuntime: true)
        try require(AppDeployment.installedIdentity(installed)?.build == 73 &&
                    !files.fileExists(atPath: installed.appendingPathComponent(runtimePath + "/python3").path),
                    "La candidate doit remplacer intégralement l’ancien bundle.")
    }

    private static func testShelfPaging() throws {
        let shelf = ShelfPaging(count: 10, cardWidth: 208, viewport: 640)
        try require(shelf.page(from: 0, forward: true) == 2 && shelf.page(from: 440, forward: false) == 0,
                    "Une page doit avancer jusqu’à la première vignette coupée et revenir au début.")
        try require(shelf.page(from: 315, forward: true) == 4 && shelf.page(from: 315, forward: false) == 0,
                    "Les deux flèches doivent tenir compte d’un défilement partiel au trackpad.")
        try require(shelf.encompasses(9, at: shelf.end) && !shelf.encompasses(9, at: shelf.end - 64),
                    "Le défilement final doit rendre la dernière vignette entièrement visible.")
        let resized = ShelfPaging(count: 10, cardWidth: 208, viewport: 930)
        try require(resized.page(from: 0, forward: true) == 4 && resized.clamp(shelf.end) == resized.end,
                    "Le nombre de vignettes par page et la butée doivent suivre la largeur de la rangée.")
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

    private static func testSeasonalIconRotation() throws {
        let atmosphere = CinemaAtmosphere()
        let iso = ISO8601DateFormatter()
        let paris = TimeZone(identifier: "Europe/Paris")!
        let transitions: [(String, CinemaSeason)] = [
            ("2026-11-30T22:59:00Z", .automne),
            ("2026-11-30T23:00:00Z", .noel),
            ("2026-12-26T23:00:00Z", .reveillon),
            ("2027-01-03T23:00:00Z", .hiver),
        ]
        let previousIcon = NSApp.applicationIconImage
        defer { NSApp.applicationIconImage = previousIcon }
        var dockImages: [CinemaSeason: Data] = [:]
        // AppKit resamples application icons, so compare the Dock representations.
        for (_, season) in transitions {
            NSApp.applicationIconImage = SeasonalAppIcon.image(for: season)
            dockImages[season] = NSApp.applicationIconImage?.tiffRepresentation
        }
        for (index, transition) in transitions.enumerated() {
            let (time, season) = transition
            atmosphere.advanceCalendar(forceIcon: index == 0, at: iso.date(from: time)!, timeZone: paris)
            guard let expected = dockImages[season] else {
                throw CatalogueAPI.Failure(text: "Illustration du Dock introuvable.")
            }
            try require(atmosphere.season == season && NSApp.applicationIconImage?.tiffRepresentation == expected,
                        "L’icône du Dock doit suivre la date locale à chaque changement de thème.")
        }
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

    private static func testOrangeCaptureDiagnostics() throws {
        if #available(macOS 15, *) {
            let capture = OrangeCapture()
            capture.start(window: nil, background: true)
            try require(capture.phase == .idle && capture.notice?.contains("fenêtre") == true,
                        "Une fenêtre indisponible doit donner une explication sans démarrer la capture.")
        }
        let refused = NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.userDeclined.rawValue)
        let audio = NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.failedToStartAudioCapture.rawValue)
        try require(OrangeCapture.captureMessage(for: refused).contains("Confidentialité et sécurité"),
                    "Un refus de capture doit indiquer où vérifier l’autorisation.")
        try require(OrangeCapture.captureMessage(for: audio).contains("son de Fauteuil"),
                    "Une erreur de capture audio doit être distinguée d’une erreur de fenêtre.")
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

    private static func testOfflinePlaybackDuringDownload() async throws {
        let args = CommandLine.arguments
        let api = CatalogueAPI(origin: URL(string: args[1])!, token: args[2])
        let model = CatalogueModel(api: api)
        let _: APIReply = try await api.post("api/native-smoke/prepare-offline-copy")
        let items: [Video] = try await api.get("api/library")
        guard let local = items.first(where: { $0.local == true }),
              let cached = items.first(where: { $0.id == "cachedId111" && $0.downloaded == true && $0.kept == true }) else {
            throw CatalogueAPI.Failure(text: "Les vidéos hors ligne de test sont introuvables.")
        }
        let pending = try JSONDecoder().decode(Video.self, from: Data(#"{"id":"pendingId11","title":"Téléchargement de test"}"#.utf8))
        async let download: Void = model.keepOffline(pending)
        try await until("Le téléchargement de test n’a pas démarré.") { model.percentage == 37 }
        let failed = try JSONDecoder().decode(Video.self, from: Data(#"{"id":"failureId11","title":"Échec de test"}"#.utf8))
        let queued = try JSONDecoder().decode(Video.self, from: Data(#"{"id":"queuedId111","title":"Vidéo en attente"}"#.utf8))
        await model.keepOffline(failed)
        await model.keepOffline(queued)
        await model.keepOffline(failed)
        try require(model.queuedOfflineDownloadIDs == [failed.id, queued.id], "La file a perdu l’ordre ou a accepté un doublon.")
        struct DownloadTrace: Decodable { let ids: [String]; let maxParallel: Int }
        let blocked: DownloadTrace = try await api.get("api/native-smoke/download-trace")
        try require(blocked.ids == [pending.id], "Une vidéo en attente a démarré trop tôt.")

        model.play(cached, from: 0)
        try await until("La vidéo téléchargée ne démarre pas pendant le transfert.") {
            (model.playing?.id == cached.id && model.playback.hasStarted)
                || model.failure != nil || model.playback.error != nil
        }
        try require(model.playback.hasStarted, model.failure ?? model.playback.error ?? "Lecture du téléchargement indisponible.")
        model.play(local, from: 0)
        try await until("Le fichier local ne démarre pas pendant le transfert.") {
            (model.playing?.id == local.id && model.playback.hasStarted)
                || model.failure != nil || model.playback.error != nil
        }
        try require(model.playback.hasStarted, model.failure ?? model.playback.error ?? "Lecture du fichier local indisponible.")
        try require(model.offlineDownloadID == pending.id && model.percentage == 37,
                    "La lecture d’un fichier hors ligne a interrompu le téléchargement.")
        let _: APIReply = try await api.post("api/native-smoke/finish-download", body: ["id": pending.id])
        try await until("Le deuxième téléchargement n’a pas démarré.") {
            model.offlineDownloadID == failed.id && model.percentage == 47
        }
        let _: APIReply = try await api.post("api/native-smoke/finish-download", body: ["id": failed.id])
        try await until("La file n’a pas repris après l’échec du deuxième téléchargement.") {
            model.offlineDownloadID == queued.id && model.percentage == 57
        }
        try require(model.offlineDownloadErrors[failed.id] == "Échec de test attendu." && model.failure == nil,
                    "L’échec d’un téléchargement a ouvert une erreur globale.")
        let _: APIReply = try await api.post("api/native-smoke/finish-download", body: ["id": queued.id])
        await download
        let trace: DownloadTrace = try await api.get("api/native-smoke/download-trace")
        try require(trace.ids == [pending.id, failed.id, queued.id] && trace.maxParallel == 1,
                    "Les téléchargements ne se sont pas succédé dans l’ordre.")
        try require(model.playing?.id == local.id && model.offlineDownloadID == nil && model.queuedOfflineDownloadIDs.isEmpty,
                    "La fin de la file a perturbé le lecteur.")
        await model.closePlayer()
    }

    private final class WithheldStartupFrames: AVPlayerItemVideoOutput, @unchecked Sendable {
        private let lock = NSLock()
        private var withheld = true

        func releaseFrames() { lock.withLock { withheld = false } }
        func holdFrames() { lock.withLock { withheld = true } }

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

    private final class DisplacedStartupFrames: AVPlayerItemVideoOutput, @unchecked Sendable {
        override func copyPixelBuffer(forItemTime itemTime: CMTime,
                                      itemTimeForDisplay: UnsafeMutablePointer<CMTime>?) -> CVPixelBuffer? {
            let buffer = super.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: itemTimeForDisplay)
            if buffer != nil, let time = itemTimeForDisplay {
                time.pointee = CMTimeAdd(time.pointee, CMTime(seconds: 40, preferredTimescale: 600))
            }
            return buffer
        }
    }

    private static func testStreamContinuity(_ api: CatalogueAPI) async throws {
        let id = "abcdefghijk"
        let video = try JSONDecoder().decode(Video.self, from: Data("{\"id\":\"\(id)\",\"title\":\"Vidéo HLS\"}".utf8))
        let source = PlaybackSource(id: id, path: "/unavailable/fixture.mp4",
                                    mediaUrl: "/api/stream/0123456789abcdef/index.m3u8", duration: 25, progressive: true)
        let preferences = PlaybackPreferences(autoplay: false, speed: 1)
        let frame = NSRect(x: 0, y: 0, width: 400, height: 225)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let wrongStart = Playback(api: api) { DisplacedStartupFrames(pixelBufferAttributes: nil) }
        window.contentView = VideoSurface(player: wrongStart.player)
        wrongStart.setVolume(0)
        wrongStart.open(video, source: source, start: 0, playlist: nil, preferences: preferences)
        try await until("Une première image décalée doit provoquer une reprise depuis le début du MP4.") {
            wrongStart.hasStarted && (wrongStart.player.currentItem?.asset as? AVURLAsset)?.url.path == "/api/media"
        }
        try require(wrongStart.player.currentTime().seconds < 1.5, "Le lecteur a commencé après le début du MP4.")
        await wrongStart.close()

        let playback = Playback(api: api, stallDelay: .milliseconds(1300))
        window.contentView = VideoSurface(player: playback.player)
        playback.setVolume(0)
        playback.open(video, source: source, start: 19, playlist: nil, preferences: preferences)
        try await until("Le flux doit démarrer au point de reprise demandé.") {
            playback.hasStarted && playback.position >= 19
        }
        let original = playback.player.currentItem
        try require((original?.asset as? AVURLAsset)?.url.path.hasSuffix(".m3u8") == true, "La source HLS de test n’a pas démarré.")
        playback.setPlaying(false)
        try await Task.sleep(for: .seconds(2))
        try require(playback.player.currentItem === original, "Une pause volontaire déclenche une récupération.")
        playback.setPlaying(true)
        // Stop AVPlayer without changing the app's playback intent, as happens during a silent stall.
        playback.player.pause()
        let stoppedAt = playback.player.currentTime().seconds
        try await until("Le lecteur doit basculer vers le MP4 et repartir après un gel sans erreur.") {
            playback.playing && playback.position > stoppedAt + 0.3
                && (playback.player.currentItem?.asset as? AVURLAsset)?.url.path == "/api/media"
        }
        try require(playback.error == nil, "La reprise du flux affiche une erreur.")
        await playback.close()

        let output = WithheldStartupFrames(pixelBufferAttributes: nil)
        output.releaseFrames()
        let frozen = Playback(api: api, stallDelay: .milliseconds(1300), makeStartupOutput: { output })
        frozen.setVolume(0)
        window.contentView = VideoSurface(player: frozen.player)
        frozen.open(video, source: source, start: 16, playlist: nil, preferences: preferences)
        try await until("Le flux doit démarrer avant la simulation du gel d’image.") {
            frozen.hasStarted && frozen.position >= 16
                && (frozen.player.currentItem?.asset as? AVURLAsset)?.url.path.hasSuffix(".m3u8") == true
        }
        let lastFrame = frozen.position
        output.holdFrames()
        try await until("L’image figée doit déclencher une reprise même si le compteur avance.") {
            frozen.playing && (frozen.player.currentItem?.asset as? AVURLAsset)?.url.path == "/api/media"
        }
        try require(abs(frozen.position - lastFrame) < 1.25, "La reprise a dépassé la dernière image affichée.")
        await frozen.close()

        let ready = Playback(api: api)
        ready.setVolume(0)
        window.contentView = VideoSurface(player: ready.player)
        let readyVideo = try JSONDecoder().decode(Video.self, from: Data(#"{"id":"readyVideo1","title":"Fichier terminé"}"#.utf8))
        ready.open(readyVideo, source: source, start: 15, playlist: nil, preferences: preferences)
        try await until("Le fichier terminé doit prendre le relais du flux avant le blocage.") {
            ready.playing && ready.position >= 18
                && (ready.player.currentItem?.asset as? AVURLAsset)?.url.path == "/api/media"
        }
        try require(!ready.finished && ready.error == nil, "Le basculement vers le fichier a interrompu la lecture.")
        await ready.close()
        window.orderOut(nil)
    }

    private static func testPlayerControls() async throws {
        let visibility = PlayerControlsVisibility(idleDelay: .milliseconds(150))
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

    private static func testLocalPlaybackFallback(_ api: CatalogueAPI, video: Video) async throws {
        let valid: PlaybackSource = try await api.post("api/play", body: ["id": video.id])
        let missing = URL(fileURLWithPath: valid.path).deletingLastPathComponent()
            .appendingPathComponent("unavailable-\(UUID().uuidString).mp4").path
        let data = try JSONSerialization.data(withJSONObject: ["id": "local:" + missing, "title": "Vidéo locale", "local": true])
        let inaccessible = try JSONDecoder().decode(Video.self, from: data)
        let source = PlaybackSource(id: nil, path: missing, mediaUrl: valid.mediaUrl,
                                    duration: valid.duration, progressive: false)
        let playback = Playback(api: api)
        playback.setVolume(0)
        playback.open(inaccessible, source: source, start: 5, playlist: nil,
                      preferences: PlaybackPreferences(autoplay: false, speed: 1))
        try await until("La source HTTP de secours ne démarre pas après l’échec de la lecture locale.") {
            playback.hasStarted || playback.error != nil
        }
        try require(playback.error == nil && (playback.player.currentItem?.asset as? AVURLAsset)?.url.scheme == "http",
                    "Le lecteur doit basculer une seule fois vers la source HTTP de secours.")
        await playback.close()
    }

    private static func run() async throws {
        let args = CommandLine.arguments
        let api = CatalogueAPI(origin: URL(string: args[1])!, token: args[2])
        let health: APIReply = try await api.get("api/health")
        try require(health.ok == true, "Le lancement natif n’atteint pas le service local.")
        try await testAutomaticStartupRecovery(api)
        try await testStreamContinuity(api)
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
        // SwiftUI needs a displayed window for appearance tasks on the hosted runner.
        // Local runs stay off screen so they can be run on a working Mac.
        if hostedCI { window.orderFrontRegardless() }
        window.layoutIfNeeded()
        await model.reload()
        try verifySubscriptionCatalogue()
        try verifyViewingStatePropagation()
        try require(model.library.count == 4, "La bibliothèque de test doit contenir trois fichiers et une copie de secours.")
        let local = model.library.filter { $0.local == true }
        try require(local.count == 3, "La bibliothèque doit retrouver les trois vidéos locales.")
        let featured = Set(model.featuredVideos.map(\.id))
        try require(Set(local.map(\.id)).isSubset(of: featured), "Les vidéos locales doivent pouvoir être mises à l’affiche.")
        try require(LibraryOrder.title.sort(local).first?.title == "Épisode 01", "Le tri doit suivre l’ordre des épisodes.")
        try require(local.filter { $0.matchesLibraryFilter("serie + demo") }.count == 2,
                    "Le filtre doit accepter le nom de série sans accents.")
        guard let video = model.library.first(where: { $0.id.hasSuffix("/Épisode 1.mp4") }) else {
            throw CatalogueAPI.Failure(text: "Premier épisode introuvable.")
        }
        try await testLocalPlaybackFallback(api, video: video)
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
        try require(model.detail?.id == video.id && model.detail?.description == "Épisode de démonstration.", "La fiche ne conserve pas les métadonnées.")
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
                    "Le clic doit ouvrir le lecteur avant que la source soit disponible.")
        func introPlayer() -> AVPlayer? {
            window.layoutIfNeeded()
            return videoSurface(in: view) { $0.videoLayer.player !== model.playback.player }?.videoLayer.player
        }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var intro: AVPlayer?
        if !reduceMotion {
            try require(Bundle.main.url(forResource: "ouverture-fauteuil", withExtension: "mp4") != nil,
                        "Le générique est absent des ressources du bundle de test.")
            try await until("Le générique ne se lance pas pendant l’attente.") {
                guard let player = introPlayer() else { return false }
                return player.timeControlStatus == .playing || player.currentTime().seconds > 0.1
            }
            guard let player = introPlayer() else { throw CatalogueAPI.Failure(text: "Générique introuvable.") }
            intro = player
            try require(player.isMuted && model.openingVideo != nil, "Le générique doit être silencieux et réservé à l’attente.")
            try await until("Le générique doit s’arrêter à sa dernière image si l’attente se prolonge.") {
                player.currentTime().seconds > 2.3 && player.rate == 0
            }
        }
        let _: APIReply = try await api.post("api/native-smoke/continue", body: ["start": 7])
        try await until("AVKit n’a pas lu le fichier local à la position demandée.") {
            model.playback.player.currentTime().seconds > 7.1 || model.failure != nil || model.playback.error != nil
        }
        try require(model.failure == nil && model.playback.error == nil && model.playing?.id == video.id,
                    model.failure ?? model.playback.error ?? "La vidéo n’est pas ouverte.")
        try require((model.playback.player.currentItem?.asset as? AVURLAsset)?.url.isFileURL == true,
                    "Le lecteur doit ouvrir la vidéo locale directement depuis le disque.")
        try require(model.openingVideo == nil && model.playback.hasStarted,
                    "Le générique doit disparaître au début de la lecture.")
        try await until("Le générique doit libérer son lecteur après le démarrage du film.") {
            introPlayer() == nil && intro?.currentItem == nil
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
        if !reduceMotion {
            try await until("Le générique ne se lance pas à la seconde ouverture.") { introPlayer() != nil }
        }
        let cancelledIntro = introPlayer()
        await model.closePlayer()
        let _: APIReply = try await api.post("api/native-smoke/continue", body: ["start": 8])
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
        try await testTwitchReplaySearch(api)
        try await testOfflinePlaybackDuringDownload()
    }

    private static func testTwitchReplaySearch(_ api: CatalogueAPI) async throws {
        let model = CatalogueModel(api: api)
        model.query = "https://www.twitch.tv/videos/123456"
        model.search()
        try await until("Un lien Twitch doit ouvrir la fiche du replay.") {
            model.detail?.id == "twitch:123456" && !model.loadingDetails
        }
        try require(model.detail?.description == "Un replay de démonstration." && model.playerVideo == nil,
                    "La fiche Twitch doit afficher le synopsis avant toute lecture.")
    }
}
