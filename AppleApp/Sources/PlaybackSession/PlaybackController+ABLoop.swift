import Foundation

/// The part of a song that repeats: from A to B, for as long as it is set.
struct ABLoop: Equatable {
    /// The song it was set on. Another song playing ends it.
    var entryID: String
    var start: Double
    /// Nil between choosing A and choosing B; nothing repeats until then.
    var end: Double?

    /// Shorter than this is a stutter rather than a passage.
    static let shortest = 1.0

    /// Whether the playhead has run off the end of the passage. A place far past
    /// B is the listener seeking away, which is left alone.
    func shouldReturn(from position: Double) -> Bool {
        guard let end else { return false }
        return position >= end - 0.03 && position < end + 2.5
    }

    /// B for a playhead at `position`, or nil where it would not make a passage.
    static func end(for position: Double, start: Double, duration: Double) -> Double? {
        // The last half second belongs to the hand-over to the next song.
        let limit = duration > 0 ? duration - 0.5 : .greatestFiniteMagnitude
        let end = min(position, limit)
        return end - start >= shortest ? end : nil
    }
}

// Skipping by a few seconds, and repeating a passage.
extension PlaybackController {
    static let skipInterval = 10.0

    /// Move the playhead by `seconds`, within the song.
    func skip(by seconds: Double) {
        guard current != nil else { return }
        let target = max(0, playbackPosition + seconds)
        if seconds > 0, duration > 0, target >= duration - 1 {
            next()
        } else {
            seek(to: target)
        }
    }

    func setLoopStart() {
        guard let current else { return }
        clearLoop()
        abLoop = ABLoop(entryID: current.id, start: max(0, playbackPosition))
    }

    /// Returns false when the passage would be too short to repeat.
    @discardableResult
    func setLoopEnd() -> Bool {
        guard var loop = abLoop, loop.entryID == current?.id,
              let end = ABLoop.end(for: playbackPosition, start: loop.start, duration: duration) else { return false }
        loop.end = end
        abLoop = loop
        // Nothing may blend in over a passage that is going round.
        queueNextRevision &+= 1
        try? engine.holdTrackEnd(hold: true)
        seek(to: loop.start)
        watchLoop()
        return true
    }

    func clearLoop() {
        abLoopTask?.cancel()
        abLoopTask = nil
        guard let loop = abLoop else { return }
        abLoop = nil
        guard loop.end != nil, !sleepAfterTrack else { return }
        try? engine.holdTrackEnd(hold: false)
        syncEngineQueueNext()
    }

    /// The position timer ticks once a second, which is too coarse to come
    /// round on the beat, so this sleeps until just before B instead.
    private func watchLoop() {
        abLoopTask?.cancel()
        abLoopTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, let loop = self.abLoop, let end = loop.end else { return }
                guard loop.entryID == self.current?.id else { self.clearLoop(); return }
                var wait = 0.5
                if self.isPlaying {
                    let position = self.playbackPosition
                    if loop.shouldReturn(from: position) {
                        self.seek(to: loop.start)
                        wait = 0.25
                    } else if position < end {
                        wait = min(0.5, max(0.02, (end - position) / max(self.playbackRate, 0.1)))
                    }
                }
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            }
        }
    }
}
