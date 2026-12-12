import Foundation
import Testing
@testable import QobuzCore

struct SearchSortTests {
    private let json = #"""
    {
      "albums": {"total": 2, "items": [
        {"id": "z", "title": "Zulu", "release_date_original": "2020-01-01"},
        {"id": "a", "title": "Alpha", "release_date_original": "2024-06-01"}
      ]},
      "tracks": {"total": 2, "items": [
        {"id": 1, "title": "Old", "album": {"id": "z", "title": "Zulu", "release_date_original": "2010-01-01"}},
        {"id": 2, "title": "New", "album": {"id": "a", "title": "Alpha", "release_date_original": "2022-01-01"}}
      ]},
      "artists": {"total": 2, "items": [{"id": 1, "name": "Zed"}, {"id": 2, "name": "Amy"}]},
      "playlists": {"total": 2, "items": [{"id": "p1", "name": "Zeta"}, {"id": "p2", "name": "Alpha"}]},
      "labels": {"total": 2, "items": [{"id": 1, "name": "Zed Label"}, {"id": 2, "name": "Alpha Label"}]}
    }
    """#

    @Test func sortsEachSectionByNameAndReleaseDate() throws {
        let results = try JSONDecoder().decode(SearchResults.self, from: Data(json.utf8))

        let nameAscending = results.sorted(by: .name)
        #expect(nameAscending.albums?.items.map(\.title) == ["Alpha", "Zulu"])
        #expect(nameAscending.artists?.items.compactMap(\.name) == ["Amy", "Zed"])
        #expect(nameAscending.playlists?.items.map(\.name) == ["Alpha", "Zeta"])
        #expect(nameAscending.labels?.items.compactMap(\.name) == ["Alpha Label", "Zed Label"])
        #expect(nameAscending.albums?.total == 2)

        let nameDescending = results.sorted(by: .name, ascending: false)
        #expect(nameDescending.albums?.items.map(\.title) == ["Zulu", "Alpha"])
        #expect(nameDescending.artists?.items.compactMap(\.name) == ["Zed", "Amy"])

        let dateAscending = results.sorted(by: .releaseDate)
        #expect(dateAscending.albums?.items.map(\.title) == ["Zulu", "Alpha"])
        #expect(dateAscending.tracks?.items.map(\.title) == ["Old", "New"])

        let dateDescending = results.sorted(by: .releaseDate, ascending: false)
        #expect(dateDescending.albums?.items.map(\.title) == ["Alpha", "Zulu"])
        #expect(dateDescending.tracks?.items.map(\.title) == ["New", "Old"])
    }

    @Test func sectionsWithoutDatesFallBackToAlphabeticalOrder() throws {
        let results = try JSONDecoder().decode(SearchResults.self, from: Data(json.utf8))
        let sorted = results.sorted(by: .releaseDate)
        #expect(sorted.playlists?.items.map(\.name) == ["Alpha", "Zeta"])
        #expect(sorted.artists?.items.compactMap(\.name) == ["Amy", "Zed"])
    }
}
