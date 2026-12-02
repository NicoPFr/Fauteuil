import AppKit
import AVFoundation
import SwiftUI

struct PlaybackIntro: View {
    let api: CatalogueAPI
    let artwork: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var teaser: AVPlayer?
    @State private var visible = false
    @State private var prolongedWait = false

    private static let resource = "ouverture-fauteuil"
    private static let clip = Bundle.main.url(forResource: resource, withExtension: "mp4")
    private static let poster = Bundle.main.url(forResource: resource, withExtension: "jpg")
        .flatMap { NSImage(contentsOf: $0) }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Color.black
            if visible {
                if let teaser {
                    NativeVideoView(player: teaser)
                } else if let poster = Self.poster {
                    Image(nsImage: poster).resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if !reduceMotion, let url = api.url(for: artwork),
                      let still = ArtworkCache.shared.cached(url, size: .feature) ?? ArtworkCache.shared.cached(url, size: .card) {
                GeometryReader { geometry in
                    Image(nsImage: still).resizable().scaledToFit()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .opacity(0.37)
                }
                .transition(.opacity)
            }
            if prolongedWait {
                ProgressView().controlSize(.small).padding(18)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Ouverture de la vidéo")
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: visible)
        .task(id: reduceMotion) { await present() }
        .onDisappear(perform: stop)
    }

    @MainActor private func present() async {
        stop()
        // Give fast sources time to start before allocating a second decoder.
        do { try await Task.sleep(for: .milliseconds(210)) } catch { return }
        guard !Task.isCancelled else { return }
        visible = true
        if !reduceMotion, let url = Self.clip {
            let player = AVPlayer(url: url)
            player.isMuted = true
            player.actionAtItemEnd = .pause
            teaser = player
            player.play()
        }
        do { try await Task.sleep(for: .milliseconds(2_650)) } catch { return }
        guard !Task.isCancelled else { return }
        if teaser?.currentItem?.status == .failed { releaseClip() }
        prolongedWait = true
    }

    @MainActor private func stop() {
        releaseClip()
        visible = false
        prolongedWait = false
    }

    @MainActor private func releaseClip() {
        teaser?.pause()
        teaser?.replaceCurrentItem(with: nil)
        teaser = nil
    }
}
