import AVKit
import SwiftUI

/// A silent, looping video view with no playback controls — used as the
/// background of the phone-style post previews.
struct PhoneVideoPlayer: NSViewRepresentable {

    let url: URL
    /// How the video fills its frame. Defaults to `.resizeAspect` so that
    /// square (1:1) and non-9:16 shorts are shown in full without cropping.
    /// Callers can override to `.resizeAspectFill` when a crop-fill is desired.
    var gravity: AVLayerVideoGravity = .resizeAspect
    /// Optional trim window (seconds) — the loop plays only [trimStart, trimEnd]
    /// so the preview matches what the manual trim will export. `trimEnd <= 0`
    /// means "until the end".
    var trimStart: Double = 0
    var trimEnd: Double = 0
    var seekTime: Double? = nil
    var isMuted: Bool = true
    var snippetRange: ClosedRange<Double>? = nil
    var onSnippetCompleted: (() -> Void)? = nil

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.videoGravity = gravity

        let queue = AVQueuePlayer()
        queue.isMuted = isMuted
        queue.actionAtItemEnd = .advance
        context.coordinator.player = queue
        context.coordinator.onSnippetCompleted = onSnippetCompleted
        if let snippetRange {
            context.coordinator.playSnippet(url: url, range: snippetRange, isMuted: isMuted)
        } else {
            context.coordinator.rebuildLooper(url: url, trimStart: trimStart, trimEnd: trimEnd)
        }
        view.player = queue
        queue.play()
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        context.coordinator.onSnippetCompleted = onSnippetCompleted
        if let snippetRange {
            context.coordinator.playSnippetIfNeeded(url: url, range: snippetRange, isMuted: isMuted)
        } else {
            context.coordinator.restoreLooperIfNeeded(url: url, trimStart: trimStart, trimEnd: trimEnd, isMuted: isMuted)
            if let seekTime, context.coordinator.lastSeekTime != seekTime {
                context.coordinator.lastSeekTime = seekTime
                let target = CMTime(seconds: seekTime, preferredTimescale: 600)
                context.coordinator.player?.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }
    }

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: Coordinator) {
        coordinator.player?.pause()
        coordinator.looper?.disableLooping()
        coordinator.player?.removeAllItems()
        coordinator.player?.replaceCurrentItem(with: nil)
        coordinator.player = nil
        nsView.player = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var player: AVQueuePlayer?
        var looper: AVPlayerLooper?
        var lastSeekTime: Double?
        var onSnippetCompleted: (() -> Void)?
        private var currentTrim: (Double, Double)?
        private var activeSnippet: ClosedRange<Double>?
        private var timeObserverToken: Any?

        deinit {
            if let token = timeObserverToken, let player {
                player.removeTimeObserver(token)
            }
        }

        func playSnippetIfNeeded(url: URL, range: ClosedRange<Double>, isMuted: Bool) {
            if let active = activeSnippet, active == range { return }
            playSnippet(url: url, range: range, isMuted: isMuted)
        }

        func playSnippet(url: URL, range: ClosedRange<Double>, isMuted: Bool) {
            guard let player else { return }
            activeSnippet = range
            currentTrim = nil
            looper?.disableLooping()
            looper = nil

            if let token = timeObserverToken {
                player.removeTimeObserver(token)
                timeObserverToken = nil
            }

            let item = AVPlayerItem(url: url)
            player.removeAllItems()
            player.replaceCurrentItem(with: item)
            player.isMuted = isMuted

            let startCM = CMTime(seconds: max(0, range.lowerBound), preferredTimescale: 600)
            player.seek(to: startCM, toleranceBefore: .zero, toleranceAfter: .zero)

            let interval = CMTime(seconds: 0.05, preferredTimescale: 600)
            timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self, weak player] time in
                guard let self, let player, let range = self.activeSnippet else { return }
                if CMTimeGetSeconds(time) >= range.upperBound {
                    player.pause()
                    self.activeSnippet = nil
                    if let token = self.timeObserverToken {
                        player.removeTimeObserver(token)
                        self.timeObserverToken = nil
                    }
                    self.onSnippetCompleted?()
                }
            }
            player.play()
        }

        func restoreLooperIfNeeded(url: URL, trimStart: Double, trimEnd: Double, isMuted: Bool) {
            if activeSnippet != nil {
                activeSnippet = nil
                if let token = timeObserverToken, let player {
                    player.removeTimeObserver(token)
                    timeObserverToken = nil
                }
                rebuildLooper(url: url, trimStart: trimStart, trimEnd: trimEnd)
            } else {
                rebuildLooperIfNeeded(url: url, trimStart: trimStart, trimEnd: trimEnd)
            }
            player?.isMuted = isMuted
        }

        func rebuildLooperIfNeeded(url: URL, trimStart: Double, trimEnd: Double) {
            if let current = currentTrim, current == (trimStart, trimEnd) { return }
            rebuildLooper(url: url, trimStart: trimStart, trimEnd: trimEnd)
        }

        func rebuildLooper(url: URL, trimStart: Double, trimEnd: Double) {
            guard let player else { return }
            looper?.disableLooping()
            let item = AVPlayerItem(url: url)
            // Only loop a sub-range when both a start and a real end are set.
            if trimEnd > trimStart + 0.1 {
                let start = CMTime(seconds: max(0, trimStart), preferredTimescale: 600)
                let end = CMTime(seconds: trimEnd, preferredTimescale: 600)
                looper = AVPlayerLooper(
                    player: player, templateItem: item,
                    timeRange: CMTimeRange(start: start, end: end))
            } else {
                looper = AVPlayerLooper(player: player, templateItem: item)
            }
            currentTrim = (trimStart, trimEnd)
            player.play()
        }
    }
}
