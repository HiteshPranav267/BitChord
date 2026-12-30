#if os(iOS)
import BitChordShared
import CarPlay
import Observation
import UIKit

/// BitChord in the car: four tabs, the pages behind them and what is playing.
///
/// It drives the same player and session as the phone's window, and works when
/// there is no window: iOS starts the app for the car with the phone locked.
@MainActor
final class CarPlayCoordinator: NSObject {
    let interface: CPInterfaceController
    let controller = AppServices.shared.controller
    let auth = AppServices.shared.auth
    let artwork: CarPlayArtwork

    private var home: CarPlayList!
    private var explore: CarPlayList!
    private var radio: CarPlayList!
    private var library: CarPlayList!
    private var tabs: [CarPlayList] { [home, explore, radio, library].compactMap { $0 } }
    /// Lists pushed over the tabs, forgotten once they leave the screen's stack.
    private var pushed: [CarPlayList] = []
    var upNext: CarPlayList?
    /// The queue the list above was drawn from.
    var upNextDrawn: [String] = []
    private var active = false
    private var seenEpoch = 0
    private var seenConnected = true

    /// The deepest stack an audio app may build, the tabs included.
    private static let deepest = 5

    init(interface: CPInterfaceController) {
        self.interface = interface
        artwork = CarPlayArtwork(scale: interface.carTraitCollection.displayScale)
        super.init()
    }

    // MARK: Starting and stopping

    func start() {
        AppServices.shared.wire()
        active = true
        seenEpoch = auth.sessionEpoch
        interface.delegate = self
        buildTabs()
        startNowPlaying()
        home.reload()
        library.reload()
        watchPlayer()
        watchSession()
        Task {
            // The window's launch work, for the times there is no window.
            await AppServices.shared.waitUntilReady()
            if !LocalLibrary.shared.scanned { LocalLibrary.shared.restore() }
            DownloadStore.shared.refresh()
        }
    }

    func stop() {
        active = false
        (tabs + pushed).forEach { $0.stop() }
        upNext?.stop()
        pushed = []
        upNext = nil
        stopNowPlaying()
    }

    private func buildTabs() {
        home = list(String(localized: "Home")) { [weak self] in try await self?.homeBlocks() ?? [] }
        explore = list(String(localized: "New")) { [weak self] in try await self?.newBlocks() ?? [] }
        radio = list(
            String(localized: "Radio"),
            emptyText: String(localized: "No mixes yet. Keep listening and YouTube Music will make some for you.")
        ) { [weak self] in try await self?.radioBlocks() ?? [] }
        library = list(String(localized: "Library")) { [weak self] in await self?.libraryBlocks() ?? [] }
        let marked: [(CarPlayList, String)] = [
            (home, "house.fill"), (explore, "square.grid.2x2.fill"),
            (radio, "dot.radiowaves.left.and.right"), (library, "music.note.list"),
        ]
        for (list, symbol) in marked {
            list.template.tabTitle = list.template.title
            list.template.tabImage = UIImage(systemName: symbol)
        }
        let bar = CPTabBarTemplate(templates: tabs.prefix(CPTabBarTemplate.maximumTabCount).map(\.template))
        bar.delegate = self
        interface.setRootTemplate(bar, animated: false, completion: nil)
    }

    private func list(
        _ title: String, emptyText: String = String(localized: "Nothing here yet"),
        load: @escaping @MainActor () async throws -> [CarBlock]
    ) -> CarPlayList {
        CarPlayList(
            title: title, emptyText: emptyText, artwork: artwork,
            isCurrent: { [weak self] in self?.isCurrent($0) ?? false },
            fallback: { [weak self] in self?.offlineRows() ?? [] },
            load: load
        )
    }

    private func isCurrent(_ mark: String) -> Bool {
        controller.current?.id == mark || (controller.current != nil && controller.playbackContextID == mark)
    }

    // MARK: Watching

    /// Redraws what depends on the player. Observation reports the first change
    /// only, so each report asks again.
    private func watchPlayer() {
        guard active else { return }
        withObservationTracking {
            _ = controller.current?.id
            _ = controller.playbackContextID
            _ = controller.queue
            _ = controller.playingIndex
            _ = controller.shuffleEnabled
            _ = controller.repeatMode
            _ = controller.autoplayEnabled
            _ = controller.sleepAfterTrack
            _ = controller.isLiked
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.active else { return }
                self.playerChanged()
                self.watchPlayer()
            }
        }
    }

    private func playerChanged() {
        (tabs + pushed).forEach { $0.markPlaying() }
        refreshNowPlaying()
    }

    /// Signing in or out, and the network coming back.
    private func watchSession() {
        guard active else { return }
        withObservationTracking {
            _ = auth.sessionEpoch
            _ = NetworkQuality.shared.connected
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.active else { return }
                self.sessionChanged()
                self.watchSession()
            }
        }
    }

    private func sessionChanged() {
        let connected = NetworkQuality.shared.connected
        defer { seenEpoch = auth.sessionEpoch; seenConnected = connected }
        if auth.sessionEpoch != seenEpoch {
            tabs.forEach { $0.reload(clearing: true) }
        } else if connected, !seenConnected {
            // Only the ones that failed: a filled list is left as it is.
            tabs.forEach { $0.refreshIfNeeded(olderThan: .greatestFiniteMagnitude) }
        }
    }

    // MARK: Going places

    /// Adds a page, first making room where the car's limit is reached. Pushing
    /// past the limit is a crash rather than an error.
    func push(_ template: CPTemplate) async {
        guard active else { return }
        if interface.templates.contains(where: { $0 === template }) {
            if interface.topTemplate !== template {
                await finish { interface.pop(to: template, animated: true, completion: $0) }
            }
            return
        }
        if interface.templates.count >= Self.deepest {
            await finish { interface.popToRootTemplate(animated: false, completion: $0) }
        }
        await finish { interface.pushTemplate(template, animated: true, completion: $0) }
    }

    private func finish(_ change: (@escaping (Bool, (any Error)?) -> Void) -> Void) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            change { _, _ in done.resume() }
        }
    }

    func open(
        _ title: String, emptyText: String = String(localized: "Nothing here yet"),
        load: @escaping @MainActor () async throws -> [CarBlock]
    ) async {
        let page = list(title, emptyText: emptyText, load: load)
        pushed.append(page)
        page.reload()
        await push(page.template)
    }

    func openPage(browseId: String, title: String) async {
        await open(title) { [weak self] in try await self?.pageBlocks(browseId: browseId, title: title) ?? [] }
    }

    // MARK: Playing

    func play(
        _ entries: [QueueEntry], at index: Int = 0, context: String, contextID: String,
        shuffled: Bool? = nil, continuation: String? = nil
    ) async {
        guard entries.indices.contains(index) else { return }
        controller.play(
            entries, at: index, context: context, contextID: contextID,
            shuffleRequested: shuffled, shuffleStart: shuffled == true,
            boundedContext: true, continuationToken: continuation
        )
        await push(CPNowPlayingTemplate.shared)
    }
}

extension CarPlayCoordinator: CPTabBarTemplateDelegate {
    func tabBarTemplate(_ tabBarTemplate: CPTabBarTemplate, didSelect selectedTemplate: CPTemplate) {
        tabs.first { $0.template === selectedTemplate }?.refreshIfNeeded()
    }
}

extension CarPlayCoordinator: CPInterfaceControllerDelegate {
    func templateDidDisappear(_ aTemplate: CPTemplate, animated: Bool) {
        let shown = interface.templates
        pushed.removeAll { list in
            guard !shown.contains(where: { $0 === list.template }), list.template === aTemplate else { return false }
            list.stop()
            return true
        }
        if let list = upNext, list.template === aTemplate, !shown.contains(where: { $0 === aTemplate }) {
            list.stop()
            upNext = nil
        }
    }
}
#endif
