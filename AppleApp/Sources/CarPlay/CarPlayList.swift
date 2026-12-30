#if os(iOS)
import BitChordShared
import CarPlay
import UIKit

/// One thing that can be tapped, drawn as a row or as a cover.
struct CarItem {
    var title: String
    var subtitle: String?
    var art: CarArt?
    var explicit = false
    var opensPage = false
    /// The song or collection this stands for, to mark it while it plays.
    var mark: String?
    var action: @MainActor () async -> Void
}

/// A part of a list: covers side by side under a title, or rows.
enum CarBlock {
    case covers(title: String, items: [CarItem], showAll: @MainActor () async -> Void)
    case rows(header: String?, items: [CarItem])
}

/// The mark carried by a row, kept apart from anything else in `userInfo`.
final class CarMark: NSObject {
    let id: String
    init(_ id: String) { self.id = id }
}

/// One list on the car's screen, with the states every list goes through:
/// loading, filled, empty, and failed with a way to try again.
@MainActor
final class CarPlayList {
    let template: CPListTemplate
    private let artwork: CarPlayArtwork
    private let emptyText: String
    private let load: @MainActor () async throws -> [CarBlock]
    private let isCurrent: @MainActor (String) -> Bool
    /// Rows to offer beside "Try Again" when the network is the problem.
    private let fallback: @MainActor () -> [CarItem]
    private var loading: Task<Void, Never>?
    private var pictures: Task<Void, Never>?
    private var loadedAt: Date?

    init(
        title: String,
        emptyText: String = String(localized: "Nothing here yet"),
        artwork: CarPlayArtwork,
        isCurrent: @escaping @MainActor (String) -> Bool,
        fallback: @escaping @MainActor () -> [CarItem] = { [] },
        load: @escaping @MainActor () async throws -> [CarBlock]
    ) {
        template = CPListTemplate(title: title, sections: [])
        self.artwork = artwork
        self.emptyText = emptyText
        self.isCurrent = isCurrent
        self.fallback = fallback
        self.load = load
    }

    /// Loads when there is nothing yet or what there is has gone stale. A list
    /// already on screen stays there until its replacement is ready.
    func refreshIfNeeded(olderThan age: TimeInterval = 1_800) {
        if let loadedAt, Date().timeIntervalSince(loadedAt) < age { return }
        guard loading == nil else { return }
        reload()
    }

    func reload(clearing: Bool = false) {
        loading?.cancel()
        if clearing { loadedAt = nil; template.updateSections([]) }
        if loadedAt == nil {
            setEmptyText(String(localized: "Loading…"), spinning: true)
            if !template.sections.isEmpty { template.updateSections([]) }
        }
        loading = Task { [weak self] in
            guard let load = self?.load else { return }
            do {
                let blocks = try await load()
                guard !Task.isCancelled, let self else { return }
                self.loadedAt = Date()
                self.show(blocks)
            } catch {
                guard !Task.isCancelled, let self else { return }
                PlaybackDebugLog.shared.record("carplay \(self.template.title ?? "list"): \(error.localizedDescription)")
                AuthController.reportIfSessionExpired(error)
                if self.loadedAt == nil { self.showFailure() }
            }
            guard !Task.isCancelled else { return }
            self?.loading = nil
        }
    }

    /// Replaces the contents with something already in hand.
    func show(_ blocks: [CarBlock]) {
        pictures?.cancel()
        setEmptyText(emptyText, spinning: false)
        var wanted: [(CarArt, CGSize, @MainActor (UIImage) -> Void)] = []
        var sections: [CPListSection] = []
        // Cars set their own limits, and lower them while moving.
        var room = CPListTemplate.maximumItemCount
        for block in blocks {
            guard room > 0, sections.count < CPListTemplate.maximumSectionCount else { break }
            switch block {
            case .covers(let title, let items, let showAll):
                guard !items.isEmpty else { continue }
                sections.append(CPListSection(items: [coverRow(title: title, items: items, showAll: showAll, wanted: &wanted)]))
                room -= 1
            case .rows(let header, let items):
                guard !items.isEmpty else { continue }
                let rows = items.prefix(room).map { row($0, wanted: &wanted) }
                sections.append(CPListSection(items: rows, header: header, sectionIndexTitle: nil))
                room -= rows.count
            }
        }
        template.updateSections(sections)
        markPlaying()
        let artwork = artwork
        pictures = Task {
            await withTaskGroup(of: Void.self) { group in
                for (art, size, apply) in wanted.prefix(120) {
                    group.addTask { @MainActor in
                        if let image = await artwork.image(art, size: size), !Task.isCancelled { apply(image) }
                    }
                }
            }
        }
    }

    func showMessage(_ text: String) {
        loading?.cancel(); loading = nil
        loadedAt = nil
        setEmptyText(text, spinning: false)
        template.updateSections([])
    }

    func stop() {
        loading?.cancel(); loading = nil
        pictures?.cancel(); pictures = nil
    }

    func markPlaying() {
        for item in template.sections.flatMap(\.items) {
            guard let row = item as? CPListItem else { continue }
            let playing = (row.userInfo as? CarMark).map { isCurrent($0.id) } ?? false
            if row.isPlaying != playing { row.isPlaying = playing }
        }
    }

    private func showFailure() {
        let retry = CarItem(title: String(localized: "Try Again"), art: .symbol("arrow.clockwise")) { [weak self] in
            self?.reload()
        }
        show([.rows(header: String(localized: "Couldn’t Load"), items: [retry] + fallback())])
    }

    private func setEmptyText(_ text: String, spinning: Bool) {
        template.emptyViewTitleVariants = [text]
        if #available(iOS 18.4, *) { template.showsSpinnerWhileEmpty = spinning }
    }

    // MARK: Rows

    private func row(
        _ item: CarItem, wanted: inout [(CarArt, CGSize, @MainActor (UIImage) -> Void)]
    ) -> CPListItem {
        let size = CPListItem.maximumImageSize
        let row = CPListItem(
            text: item.title, detailText: item.subtitle,
            image: item.art.map { artwork.placeholder($0, size: size) },
            accessoryImage: nil, accessoryType: item.opensPage ? .disclosureIndicator : .none
        )
        row.isExplicitContent = item.explicit
        row.playingIndicatorLocation = .trailing
        if let mark = item.mark { row.userInfo = CarMark(mark) }
        let action = item.action
        row.handler = { _, done in
            Task { @MainActor in await action(); done() }
        }
        if let art = item.art { wanted.append((art, size, { [weak row] in row?.setImage($0) })) }
        return row
    }

    private func coverRow(
        title: String, items: [CarItem], showAll: @escaping @MainActor () async -> Void,
        wanted: inout [(CarArt, CGSize, @MainActor (UIImage) -> Void)]
    ) -> CPListImageRowItem {
        let row: CPListImageRowItem
        let shown: [CarItem]
        if #available(iOS 26, *) {
            shown = Array(items.prefix(10))
            let size = CPListImageRowItemRowElement.maximumImageSize
            let elements = shown.map { item in
                let art = item.art ?? CarArt()
                return CPListImageRowItemRowElement(
                    image: artwork.placeholder(art, size: size), title: item.title, subtitle: item.subtitle
                )
            }
            row = CPListImageRowItem(text: title, elements: elements, allowsMultipleLines: false)
            for (item, element) in zip(shown, elements) {
                wanted.append((item.art ?? CarArt(), size, { [weak element] in element?.image = $0 }))
            }
        } else {
            shown = Array(items.prefix(Int(CPMaximumNumberOfGridImages)))
            let size = CPListImageRowItem.maximumImageSize
            var images = shown.map { artwork.placeholder($0.art ?? CarArt(), size: size) }
            row = CPListImageRowItem(text: title, images: images, imageTitles: shown.map(\.title))
            for (index, item) in shown.enumerated() {
                wanted.append((item.art ?? CarArt(), size, { [weak row] in
                    images[index] = $0
                    row?.update(images)
                }))
            }
        }
        row.handler = { _, done in
            Task { @MainActor in await showAll(); done() }
        }
        row.listImageRowHandler = { _, index, done in
            Task { @MainActor in
                if shown.indices.contains(index) { await shown[index].action() }
                done()
            }
        }
        return row
    }
}
#endif
