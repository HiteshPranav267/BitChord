#if os(iOS)
import BitChordShared
import CarPlay
import UIKit

// What each tab and page holds.
extension CarPlayCoordinator {
    // MARK: Tabs

    func homeBlocks() async throws -> [CarBlock] {
        let page = try await InnertubeFeed.shared.home()
        var shelves = page.shelves
        // The first answer is a few shelves; the phone asks for more on scroll.
        if shelves.count < 6, let token = page.continuation, !token.isEmpty,
           let more = try? await InnertubeFeed.shared.moreHome(token: token) {
            shelves += more.shelves
        }
        return covers(shelves, preferTrack: true)
    }

    func newBlocks() async throws -> [CarBlock] {
        var blocks = covers(try await InnertubeFeed.shared.explore().shelves)
        for section in (try? await InnertubeFeed.shared.moodAndGenres()) ?? [] {
            blocks.append(.rows(header: section.title.localizedLabel, items: section.items.map(moodItem)))
        }
        return blocks
    }

    private func moodItem(_ mood: MoodGenre) -> CarItem {
        CarItem(title: mood.title, opensPage: true) { [weak self] in
            await self?.open(mood.title) { [weak self] in
                let shelves = try await InnertubeFeed.shared.moodGenreShelves(browseId: mood.browseId, params: mood.params)
                return self?.covers(shelves) ?? []
            }
        }
    }

    func radioBlocks() async throws -> [CarBlock] {
        guard auth.signedIn else { return [signInBlock] }
        let cards = try await InnertubeFeed.shared.madeForYou().flatMap(\.items)
        let mixes = RadioMixGrouping.group(cards.map { RadioMix(item: $0, englishTitle: $0.title) })
        var shelves = [
            FeedShelf(title: String(localized: "Stations for You"), items: mixes.stations.map(\.item)),
            FeedShelf(title: String(localized: "Your Mixes"), items: mixes.yours.map(\.item)),
        ]
        shelves += mixes.moods.map { mood in FeedShelf(title: mood.name, items: mood.items.map(\.item)) }
        return covers(shelves, startsMixes: true)
    }

    func libraryBlocks() async -> [CarBlock] {
        var rows = [
            CarItem(title: String(localized: "Downloaded"), art: .symbol("arrow.down.circle.fill"), opensPage: true) { [weak self] in
                await self?.openDownloads()
            },
        ]
        var recent: [QueueEntry] = []
        if auth.signedIn {
            rows += [
                CarItem(title: String(localized: "Liked Music"), art: .symbol("heart.fill"), opensPage: true) { [weak self] in
                    await self?.openPage(browseId: "VLLM", title: String(localized: "Liked Music"))
                },
                shelfRow(String(localized: "Playlists"), "Playlists", "music.note.list"),
                shelfRow(String(localized: "Artists"), "Artists", "music.mic"),
                shelfRow(String(localized: "Albums"), "Albums", "square.stack.fill"),
                songsRow(String(localized: "Songs"), "music.note") { try await InnertubeFeed.shared.librarySongs() },
                songsRow(String(localized: "Recently Played"), "clock.fill") { try await InnertubeFeed.shared.history() },
            ]
            // The rows above need no network; covers of what was last played are extra.
            if NetworkQuality.shared.connected {
                recent = ((try? await InnertubeFeed.shared.history()) ?? []).map(Self.entry)
            }
        }
        if !RecentSearchStore.load().isEmpty {
            rows.append(CarItem(title: String(localized: "Recent Searches"), art: .symbol("magnifyingglass"), opensPage: true) { [weak self] in
                await self?.openRecentSearches()
            })
        }
        if !LocalLibrary.shared.tracks.isEmpty {
            rows.append(CarItem(title: String(localized: "On This Device"), art: .symbol("iphone"), opensPage: true) { [weak self] in
                let title = String(localized: "On This Device")
                await self?.open(title) { [weak self] in
                    self?.songBlocks(LocalLibrary.shared.tracks.map { QueueEntry.from($0) }, context: title, contextID: "local:songs") ?? []
                }
            })
        }
        var blocks: [CarBlock] = [.rows(header: nil, items: rows)]
        if !recent.isEmpty {
            let title = String(localized: "Recently Played")
            blocks.insert(.covers(title: title, items: songItems(recent, context: title, contextID: "history"), showAll: { [weak self] in
                await self?.open(title) { [weak self] in self?.songBlocks(recent, context: title, contextID: "history") ?? [] }
            }), at: 0)
        }
        return blocks
    }

    private var signInBlock: CarBlock {
        .rows(header: nil, items: [CarItem(
            title: String(localized: "Sign In on Your iPhone"),
            subtitle: String(localized: "Your mixes and library appear here after that."), art: .symbol("person.crop.circle")
        ) {}])
    }

    // MARK: Library pages

    private func shelfRow(_ title: String, _ shelf: String, _ symbol: String) -> CarItem {
        CarItem(title: title, art: .symbol(symbol), opensPage: true) { [weak self] in
            await self?.open(title) { [weak self] in
                let shelves = try await InnertubeFeed.shared.library()
                let cards = shelves.first { $0.title == shelf }?.items ?? []
                return [.rows(header: nil, items: self?.cardItems(cards, context: title) ?? [])]
            }
        }
    }

    private func songsRow(
        _ title: String, _ symbol: String, load: @escaping @MainActor () async throws -> [YouTubeSong]
    ) -> CarItem {
        CarItem(title: title, art: .symbol(symbol), opensPage: true) { [weak self] in
            await self?.open(title) { [weak self] in
                let songs = try await load().map(Self.entry)
                return self?.songBlocks(songs, context: title, contextID: "library:\(symbol)") ?? []
            }
        }
    }

    func openDownloads() async {
        let title = String(localized: "Downloaded")
        await open(title, emptyText: String(localized: "Nothing downloaded yet")) { [weak self] in
            let store = DownloadStore.shared
            await store.waitUntilReady()
            if store.items.isEmpty { store.refresh() }
            guard let self else { return [] }
            let collections = store.collections.compactMap { owner -> CarItem? in
                guard let browseId = owner.browseId else { return nil }
                let entries = store.savedEntries(for: browseId)
                guard !entries.isEmpty else { return nil }
                let art = entries.first { $0.thumbnailUrl != nil || $0.artworkData != nil }.map(Self.art)
                return CarItem(
                    title: owner.title, subtitle: Counted.songs(entries.count), art: art ?? .symbol("music.note.list"),
                    opensPage: true, mark: browseId
                ) { [weak self] in
                    await self?.open(owner.title) { [weak self] in
                        self?.songBlocks(entries, context: owner.title, contextID: browseId) ?? []
                    }
                }
            }
            let songs = store.items.map { track in
                QueueEntry.from(LocalTrack(
                    path: track.path, title: track.title, artist: track.artist, album: track.album, durationSeconds: 0,
                    artwork: track.artwork, trackNumber: 0, dateAdded: nil, dateModified: nil, artworkURL: track.artworkURL
                ))
            }
            let blocks = self.songBlocks(songs, context: String(localized: "Downloads"), contextID: "downloads:songs")
            return collections.isEmpty ? blocks : [.rows(header: String(localized: "Playlists and Albums"), items: collections)] + blocks
        }
    }

    /// Offered wherever a page could not be loaded.
    func offlineRows() -> [CarItem] {
        guard !DownloadStore.shared.items.isEmpty else { return [] }
        return [CarItem(title: String(localized: "Downloaded"), art: .symbol("arrow.down.circle.fill"), opensPage: true) { [weak self] in
            await self?.openDownloads()
        }]
    }

    private func openRecentSearches() async {
        let title = String(localized: "Recent Searches")
        await open(title) { [weak self] in
            let items = RecentSearchStore.load().compactMap { recent -> CarItem? in
                let art = CarArt(url: recent.artworkUrl, round: recent.entityType.uppercased() == "ARTIST")
                switch recent.entityType.uppercased() {
                case "TRACK":
                    let entry = QueueEntry.youtube(
                        videoId: recent.id, title: recent.title, artist: recent.subtitle, thumbnailUrl: recent.artworkUrl
                    )
                    return CarItem(title: recent.title, subtitle: recent.subtitle, art: art, mark: recent.id) { [weak self] in
                        await self?.playRadio(entry, context: title)
                    }
                case "QUERY":
                    return CarItem(title: recent.title, art: .symbol("magnifyingglass"), opensPage: true) { [weak self] in
                        await self?.open(recent.title, emptyText: String(localized: "No results")) { [weak self] in
                            let hits = try await InnertubeSearch.shared.search(recent.title, scope: "songs")
                            let songs = hits.filter { $0.isTrack && !$0.id.isEmpty }.map { $0.asEntry() }
                            return self?.songBlocks(songs, context: recent.title, contextID: "search:\(recent.title)") ?? []
                        }
                    }
                default:
                    return CarItem(title: recent.title, subtitle: recent.typeLabel, art: art, opensPage: true, mark: recent.id) { [weak self] in
                        await self?.openPage(browseId: recent.id, title: recent.title)
                    }
                }
            }
            return [.rows(header: nil, items: items)]
        }
    }

    // MARK: Albums, playlists and artists

    func pageBlocks(browseId: String, title: String) async throws -> [CarBlock] {
        let artist = browseId.hasPrefix("UC")
        let page: DetailPageModel
        do {
            page = artist
                ? try await InnertubeDetail.shared.browseArtist(browseId: browseId)
                : try await InnertubeDetail.shared.browse(browseId: browseId)
        } catch {
            // Downloaded music does not need the page it came from.
            guard let saved = DetailPageModel.downloadedCopy(browseId: browseId, from: .shared) else { throw error }
            page = saved
        }
        let name = page.title.isEmpty ? title : page.title
        let songs = page.songs.map { $0.asEntry(fallbackArt: page.thumbnailUrl) }
        // An album's songs all share its cover, so the rows leave it out.
        let blocks = songBlocks(
            songs, context: name, contextID: browseId, continuation: page.continuation,
            pictures: !browseId.hasPrefix("MPRE"), header: artist ? String(localized: "Top Songs") : nil
        )
        return blocks + covers(page.sections)
    }

    // MARK: Building blocks

    /// Play, Shuffle, then the songs.
    func songBlocks(
        _ entries: [QueueEntry], context: String, contextID: String, continuation: String? = nil,
        pictures: Bool = true, header: String? = nil
    ) -> [CarBlock] {
        guard !entries.isEmpty else { return [] }
        let actions = [
            CarItem(title: String(localized: "Play"), art: .symbol("play.fill")) { [weak self] in
                await self?.play(entries, context: context, contextID: contextID, shuffled: false, continuation: continuation)
            },
            CarItem(title: String(localized: "Shuffle"), art: .symbol("shuffle")) { [weak self] in
                await self?.play(entries, context: context, contextID: contextID, shuffled: true, continuation: continuation)
            },
        ]
        return [
            .rows(header: nil, items: actions),
            .rows(header: header ?? String(localized: "Songs"), items: songItems(
                entries, context: context, contextID: contextID, continuation: continuation, pictures: pictures
            )),
        ]
    }

    private func songItems(
        _ entries: [QueueEntry], context: String, contextID: String, continuation: String? = nil, pictures: Bool = true
    ) -> [CarItem] {
        entries.enumerated().map { index, entry in
            CarItem(
                title: entry.title, subtitle: entry.artist, art: pictures ? Self.art(entry) : nil,
                explicit: entry.isExplicit ?? false, mark: entry.id
            ) { [weak self] in
                await self?.play(entries, at: index, context: context, contextID: contextID, continuation: continuation)
            }
        }
    }

    /// Shelves as covers side by side; the title opens the whole shelf.
    func covers(_ shelves: [FeedShelf], preferTrack: Bool = false, startsMixes: Bool = false) -> [CarBlock] {
        shelves.compactMap { shelf in
            let items = cardItems(shelf.items, context: shelf.title, preferTrack: preferTrack, startsMixes: startsMixes)
            guard !items.isEmpty else { return nil }
            let title = shelf.title.localizedLabel
            return .covers(title: title, items: items, showAll: { [weak self] in
                await self?.open(title) { [.rows(header: nil, items: items)] }
            })
        }
    }

    private func cardItems(
        _ cards: [ShelfCard], context: String, preferTrack: Bool = false, startsMixes: Bool = false
    ) -> [CarItem] {
        cards.compactMap { card in
            let videoId = card.videoId.flatMap { $0.isEmpty ? nil : $0 }
            let browseId = card.browseId.flatMap { $0.isEmpty ? nil : $0 }
            var item = CarItem(
                title: card.title, subtitle: card.subtitle,
                art: CarArt(url: card.thumbnailUrl, round: browseId?.hasPrefix("UC") == true && videoId == nil),
                explicit: card.isExplicit ?? false
            ) {}
            if let videoId, preferTrack || browseId == nil {
                item.mark = videoId
                let entry = QueueEntry.youtube(
                    videoId: videoId, title: card.title, artist: card.subtitle ?? "",
                    thumbnailUrl: card.thumbnailUrl, isExplicit: card.isExplicit
                )
                item.action = { [weak self] in await self?.playRadio(entry, context: context) }
            } else if let browseId {
                item.mark = browseId
                item.opensPage = !startsMixes
                item.action = { [weak self] in
                    if startsMixes {
                        await self?.playMix(browseId: browseId, title: card.title)
                    } else {
                        await self?.openPage(browseId: browseId, title: card.title)
                    }
                }
            } else {
                return nil
            }
            return item
        }
    }

    func playRadio(_ entry: QueueEntry, context: String) async {
        controller.playRadio(entry, context: context)
        await push(CPNowPlayingTemplate.shared)
    }

    /// A station starts at a tap, as in Apple Music. One that cannot be fetched
    /// opens as a page instead, which says so and can be tried again.
    private func playMix(browseId: String, title: String) async {
        guard let page = try? await InnertubeDetail.shared.browse(browseId: browseId), !page.songs.isEmpty else {
            await openPage(browseId: browseId, title: title)
            return
        }
        await play(
            page.songs.map { $0.asEntry(fallbackArt: page.thumbnailUrl) },
            context: page.title.isEmpty ? title : page.title, contextID: browseId, continuation: page.continuation
        )
    }

    static func entry(_ song: YouTubeSong) -> QueueEntry {
        QueueEntry.youtube(
            videoId: song.videoId, title: song.title, artist: song.artist, thumbnailUrl: song.thumbnailUrl,
            durationText: song.durationText, albumName: song.albumName, artistId: song.artistId, albumId: song.albumId,
            isExplicit: song.isExplicit
        )
    }

    static func art(_ entry: QueueEntry) -> CarArt { CarArt(url: entry.thumbnailUrl, data: entry.artworkData) }
}
#endif
