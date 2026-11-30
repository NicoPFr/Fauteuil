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
                try await run()
                print("PASS: native catalogue, search, JavaScript-free window, AVKit playback, return and saved position")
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

    private static func until(_ description: String, _ check: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(12)
        while !check() {
            try require(clock.now < deadline, description)
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private static func run() async throws {
        let args = CommandLine.arguments
        let api = CatalogueAPI(origin: URL(string: args[1])!, token: args[2])
        let health: APIReply = try await api.get("api/health")
        try require(health.ok == true, "Le lancement natif n’atteint pas le service local.")
        let (_, root) = try await api.session.data(from: api.origin)
        try require((root as? HTTPURLResponse)?.statusCode == 404, "La version native sert une interface web.")
        let model = CatalogueModel(api: api)
        let view = NSHostingView(rootView: CatalogueView(model: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 760),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = view
        // Keep the test window off screen. The same hosting view is built by the installed application.
        window.layoutIfNeeded()
        await model.reload()
        try require(model.library.count == 2, "La bibliothèque de test doit contenir les deux épisodes.")
        try require(model.featuredVideos.count == 2, "Les deux épisodes doivent pouvoir être mis à l’affiche.")
        let local = model.library.filter(LibraryScope.downloaded.includes)
        try require(local.count == 2, "La bibliothèque doit retrouver les deux vidéos locales.")
        try require(LibraryOrder.title.sort(local).first?.title == "Épisode 01", "Le tri doit suivre l’ordre des épisodes.")
        try require(local.allSatisfy { $0.matchesLibraryFilter("serie + demo") }, "Le filtre doit accepter le nom de série sans accents.")
        guard let video = model.library.first(where: { $0.id.hasSuffix("/Épisode 1.mp4") }) else {
            throw CatalogueAPI.Failure(text: "Premier épisode introuvable.")
        }
        model.open(video)
        try await until("La fiche n’a pas été chargée.") { !model.loadingDetails }
        try require(model.detail?.id == video.id && model.detail?.description?.isEmpty == false, "La fiche ne conserve pas les métadonnées.")
        try require(model.playing == nil, "Ouvrir une fiche a lancé la lecture.")
        guard let related = model.detail.flatMap({ model.relatedVideos(for: $0).first }) else {
            throw CatalogueAPI.Failure(text: "La fiche ne propose pas les épisodes de la série.")
        }
        model.open(related)
        try require(model.detail?.id == related.id, "La vignette liée n’ouvre pas sa fiche.")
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
        try await until("AVKit n’a pas lu le fichier HTTP local à la position demandée.") {
            model.playback.player.currentTime().seconds > 7.1 || model.failure != nil || model.playback.error != nil
        }
        try require(model.failure == nil && model.playback.error == nil && model.playing?.id == video.id,
                    model.failure ?? model.playback.error ?? "La vidéo n’est pas ouverte.")
        try await until("Le fichier de sous-titres n’est pas disponible.") { model.playback.hasSidecar }
        model.playback.toggleSubtitles()
        try require(model.playback.subtitle == "Sous-titre de test.", "Le lecteur ne synchronise pas les sous-titres.")
        let surface = NativeVideoView.makePlayerView(player: model.playback.player)
        try require(surface.controlsStyle == .none, "Le lecteur affiche une deuxième couche de commandes AVKit.")
        model.playback.togglePlayback()
        try await until("La commande de pause est restée sans effet.") { !model.playback.playing }
        await model.playback.seek(12)
        try require(abs(model.playback.position - 12) < 1.5, "La barre de lecture ne permet pas de changer de position.")
        model.playback.setVolume(0.35)
        try require(abs(model.playback.player.volume - 0.35) < 0.01, "La commande de volume ne pilote pas le lecteur.")
        model.playback.toggleMute()
        try require(model.playback.player.isMuted && model.playback.muted, "La commande de sourdine ne pilote pas le lecteur.")
        let playerView = NSHostingView(rootView: NativeVideoView(player: model.playback.player))
        playerView.frame = NSRect(x: 0, y: 0, width: 960, height: 540)
        playerView.layoutSubtreeIfNeeded()
        await model.closePlayer()
        try require(model.playing == nil && model.detail?.id == video.id, "Quitter le lecteur doit revenir à la fiche.")
        let refreshed: Video = try await api.get("api/details", query: ["id": video.id])
        try require((refreshed.progress?.current ?? 0) >= 11, "La position AVKit n’a pas été enregistrée.")
        model.play(video, from: 43)
        try await until("Le lecteur ne signale pas la fin de la vidéo.") { model.playback.finished }
        try await until("Le lecteur ne propose pas l’épisode suivant.") { model.playback.countdown != nil }
        model.playback.stopAutoplay()
        await model.closePlayer()
        try require(model.library.first { $0.id == video.id }?.finishedAt != nil, "La fin de lecture n’a pas été enregistrée.")
        for width in [480.0, 800, 1280] {
            view.frame.size.width = width
            view.layoutSubtreeIfNeeded()
            try require(view.fittingSize.width.isFinite, "La vue ne prend pas en charge le redimensionnement.")
        }
        try require(model.failure == nil, model.failure ?? "")
        window.orderOut(nil)
    }
}
