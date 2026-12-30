#if os(iOS)
import BitChordShared
import CarPlay
import UIKit

// The Now Playing screen's own buttons, and the queue behind it. The title,
// cover and transport come from the media session the phone already publishes.
extension CarPlayCoordinator: CPNowPlayingTemplateObserver {
    func startNowPlaying() {
        let template = CPNowPlayingTemplate.shared
        template.add(self)
        template.upNextTitle = String(localized: "Playing Next")
        refreshNowPlaying()
    }

    func stopNowPlaying() {
        CPNowPlayingTemplate.shared.remove(self)
    }

    func refreshNowPlaying() {
        let template = CPNowPlayingTemplate.shared
        template.isUpNextButtonEnabled = !controller.queue.isEmpty
        template.isAlbumArtistButtonEnabled = controller.current?.videoId != nil
        template.updateNowPlayingButtons(buttons)
        if upNext != nil, upNextDrawn != upNextKey { drawUpNext() }
        updateUpNextBar()
    }

    private var buttons: [CPNowPlayingButton] {
        let controller = controller
        let repeating = controller.repeatMode
        return [
            button("shuffle", selected: controller.shuffleEnabled) { controller.toggleShuffle() },
            button("gobackward.10") { controller.skip(by: -PlaybackController.skipInterval) },
            button(
                controller.isLiked ? "heart.fill" : "heart", selected: controller.isLiked,
                enabled: auth.signedIn && controller.current?.videoId != nil
            ) { controller.toggleLike() },
            button("goforward.10") { controller.skip(by: PlaybackController.skipInterval) },
            button(repeating == .one ? "repeat.1" : "repeat", selected: repeating != .off) { controller.cycleRepeat() },
        ]
    }

    private func button(
        _ symbol: String, selected: Bool = false, enabled: Bool = true, action: @escaping @MainActor () -> Void
    ) -> CPNowPlayingButton {
        let image = UIImage(systemName: symbol) ?? UIImage()
        let button = CPNowPlayingImageButton(image: image) { _ in Task { @MainActor in action() } }
        button.isSelected = selected
        button.isEnabled = enabled
        return button
    }

    // MARK: Playing Next

    nonisolated func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        Task { @MainActor in await self.openUpNext() }
    }

    nonisolated func nowPlayingTemplateAlbumArtistButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        Task { @MainActor in await self.openAlbumOrArtist() }
    }

    private func openUpNext() async {
        let list = CarPlayList(
            title: String(localized: "Playing Next"), emptyText: String(localized: "Nothing is up next"), artwork: artwork,
            isCurrent: { _ in false }, load: { [weak self] in self?.upNextBlocks() ?? [] }
        )
        upNext = list
        drawUpNext()
        updateUpNextBar()
        await push(list.template)
    }

    private var upNextKey: [String] {
        controller.queue.dropFirst(controller.playingIndex + 1).map { "\($0.fromAutoplay)|\($0.id)" }
    }

    private func drawUpNext() {
        upNextDrawn = upNextKey
        upNext?.show(upNextBlocks())
    }

    private func upNextBlocks() -> [CarBlock] {
        let next = Array(controller.queue.enumerated()).dropFirst(controller.playingIndex + 1)
        guard !next.isEmpty else { return [] }
        func item(_ index: Int, _ entry: QueueEntry) -> CarItem {
            CarItem(
                title: entry.title, subtitle: entry.artist, art: Self.art(entry), explicit: entry.isExplicit ?? false
            ) { [weak self] in
                guard let self else { return }
                // The queue may have moved on since this row was drawn.
                let queue = self.controller.queue
                let place = queue.indices.contains(index) && queue[index].id == entry.id
                    ? index : queue.firstIndex { $0.id == entry.id }
                guard let place else { return }
                self.controller.playQueueItem(at: place)
                await self.push(CPNowPlayingTemplate.shared)
            }
        }
        let own = next.filter { !$0.element.fromAutoplay }.map { item($0.offset, $0.element) }
        let suggested = next.filter(\.element.fromAutoplay).map { item($0.offset, $0.element) }
        return [
            .rows(header: controller.playbackContext.map(\.localizedLabel), items: own),
            .rows(header: String(localized: "Autoplay"), items: suggested),
        ]
    }

    /// AutoPlay, and stopping when this song ends.
    private func updateUpNextBar() {
        guard let upNext else { return }
        let controller = controller
        func bar(_ symbol: String, _ on: Bool, _ action: @escaping @MainActor () -> Void) -> CPBarButton {
            let image = UIImage(systemName: on ? symbol + ".circle.fill" : symbol + ".circle") ?? UIImage()
            return CPBarButton(image: image) { _ in Task { @MainActor in action() } }
        }
        upNext.template.trailingNavigationBarButtons = [
            bar("infinity", controller.autoplayEnabled) { controller.toggleAutoplay() },
            bar("moon.zzz", controller.sleepAfterTrack) {
                if controller.sleepAfterTrack { controller.cancelSleep() } else { controller.startSleepAfterTrack() }
            },
        ]
    }

    private func openAlbumOrArtist() async {
        guard let current = controller.current else { return }
        if let album = await AppModel.lookUpAlbum(of: current) {
            await openPage(browseId: album.id, title: album.name ?? current.albumName ?? String(localized: "Album"))
        } else if let artist = current.artistId, !artist.isEmpty {
            await openPage(browseId: artist, title: current.artist)
        }
    }
}
#endif
