import Foundation
import Observation

struct DashboardShelf: Identifiable, Sendable {
    let group: RoleGroup
    let items: [DeckItem]
    var id: String { group.id }
}

struct DashboardData: Sendable {
    var shelves: [DashboardShelf] = []
    var customKaomoji: [DeckItem] = []
    var builtinKaomoji: [DeckItem] = []
}

extension LibraryStore {
    // One horizontal shelf per user role. Only the leading items are resolved; the shelf's
    // count comes from libraryIndex so large groups do not load every media row.
    func dashboardData(limitPerShelf: Int = 18) throws -> DashboardData {
        let index = try libraryIndex()
        var data = DashboardData()
        for group in index.groups {
            try Task.checkCancellation()
            let ids = try mediaIndex(scope: .group(group.id)).prefix(max(0, limitPerShelf)).map(\.id)
            let details = try mediaDetails(ids: ids)
            data.shelves.append(DashboardShelf(group: group, items: ids.compactMap { details[$0] }))
        }
        let snapshot = try load()
        let kaomoji = snapshot.entries.filter { $0.deck == .kaomoji }
        data.customKaomoji = kaomoji.filter(\.isCustomKaomoji)
        data.builtinKaomoji = kaomoji.filter { !$0.isCustomKaomoji }
        return data
    }
}

@MainActor @Observable
final class DashboardModel {
    let playback = GIFPlayback()
    var shelves: [DashboardShelf] = []
    var kaomoji: [DeckItem] = []
    var kaomojiTotal = 0
    var showsCustomKaomoji = false
    var loading = false
    var error: String?
    private(set) var loaded = false

    func load(store: LibraryStore) async {
        loading = true
        error = nil
        do {
            let data = try await store.dashboardData(limitPerShelf: 18)
            try Task.checkCancellation()
            shelves = data.shelves
            showsCustomKaomoji = !data.customKaomoji.isEmpty
            let all = showsCustomKaomoji ? data.customKaomoji : data.builtinKaomoji
            kaomojiTotal = all.count
            kaomoji = Array(all.prefix(18))
            loaded = true
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
        loading = false
    }

    var totalMedia: Int { shelves.reduce(0) { $0 + $1.group.count } }
}
