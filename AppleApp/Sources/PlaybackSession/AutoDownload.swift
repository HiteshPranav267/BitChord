import Foundation
import BitChordShared

/// Keeps a song for offline listening once it has been played often enough.
///
/// Asked for by listeners who lose signal on the road: the songs they return to
/// are the ones worth having. Off unless a number of plays is chosen. Wi-Fi-only
/// downloads and the chosen quality apply as they do to any other download.
@MainActor
enum AutoDownload {
    static let settingKey = "auto_download_plays"
    static let choices = [0, 2, 3, 5, 10]
    private static let doneKey = "auto_downloaded_ids"
    private static let remembered = 2_000

    /// Plays needed, or 0 for off.
    static var threshold: Int {
        get { Int(PlatformSettings.shared.getInt(key: settingKey, default: 0)) }
        set { PlatformSettings.shared.putInt(key: settingKey, value: Swift.Int32(newValue)) }
    }

    /// Once per song: one deleted by hand is not fetched again by the next play.
    static func playCounted(_ entry: QueueEntry, plays: Int) {
        let threshold = threshold
        guard threshold > 0, plays >= threshold, !entry.isLocal, entry.videoId != nil,
              !DownloadStore.shared.isDownloaded(entry) else { return }
        var done = UserDefaults.standard.stringArray(forKey: doneKey) ?? []
        guard !done.contains(entry.id) else { return }
        done.append(entry.id)
        UserDefaults.standard.set(Array(done.suffix(remembered)), forKey: doneKey)
        PlaybackDebugLog.shared.record("auto-download: \(plays) plays", about: entry.id)
        DownloadStore.shared.download(entry)
    }
}
