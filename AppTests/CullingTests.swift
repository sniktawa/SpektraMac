import Foundation
import Testing
@testable import SpektraMac

/// Culling a project's photos (Culling.swift): the keys set the stars, the flag and the label on
/// the photos selected, the filters show by them, and a project saved before there were any opens.
@MainActor
struct CullingTests {
    private let folder = URL.temporaryDirectory.appending(path: "CullingTests-\(UUID().uuidString)")

    private func makeLibrary(photos count: Int) throws -> LibraryModel {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = folder.appending(path: "Settings.plist").path
        let defaults = try #require(UserDefaults(suiteName: suite))
        let library = LibraryModel(photos: PhotoModel(defaults: defaults, addsToRecentPhotos: false),
                                   project: folder.appending(path: "Test.spektramac"))
        library.autoAdvances = false
        library.items = (1...count).map {
            LibraryItem(bookmark: Data(), name: "Photo \($0).jpg", path: "/nowhere/Photo \($0).jpg",
                        importDate: Date(timeIntervalSince1970: Double($0)))
        }
        return library
    }

    @Test(.tags(.logic)) func arrowsFollowVisibleSelection() throws {
        let library = try makeLibrary(photos: 6)
        let visible = [5, 3, 2, 1].map { library.items[$0] }
        library.moveInGrid(by: 1, among: [])
        #expect(library.selection.isEmpty)
        library.moveInGrid(by: 1, among: visible)
        #expect(library.primarySelection == visible[0].id)
        library.moveInGrid(by: -1, among: visible)
        #expect(library.selection == [visible[0].id])
        library.selection.insert(visible[2].id)
        library.primarySelection = visible[2].id
        library.moveInGrid(by: 1, among: visible)
        #expect(library.selection == [visible[3].id])
        library.moveInGrid(by: 1, among: visible)
        #expect(library.primarySelection == visible[3].id)
        library.moveInGrid(by: -2, among: visible)
        #expect(library.selection == [visible[1].id])
        #expect(library.cull(key: "5", shift: false))
        #expect(library.items.map(\.stars) == [0, 0, 0, 5, 0, 0])
        #expect(library.step == .importing)
        #expect(library.currentID == nil)
    }

    @Test(.tags(.logic)) func keysRateFlagAndLabelTheSelection() throws {
        let library = try makeLibrary(photos: 3)
        library.selection = [library.items[0].id, library.items[1].id]
        #expect(library.cull(key: "4", shift: false))
        #expect(library.cull(key: "p", shift: false))
        #expect(library.cull(key: "8", shift: false))
        #expect(library.items.map(\.stars) == [4, 4, 0])
        #expect(library.items.map(\.flag) == [.pick, .pick, nil])
        #expect(library.items.map(\.label) == [.green, .green, nil])
        // The label's key again takes it off, 0 the stars, and U the flag.
        #expect(library.cull(key: "8", shift: false))
        #expect(library.cull(key: "0", shift: false))
        #expect(library.cull(key: "u", shift: false))
        #expect(library.items.allSatisfy { $0.rating == nil && $0.flag == nil && $0.label == nil })
        // Not a culling key, and none with nothing selected.
        #expect(!library.cull(key: "q", shift: false))
        library.selection = []
        #expect(!library.cull(key: "3", shift: false))
    }

    @Test(.tags(.logic)) func shiftMovesOnToTheNextPhoto() throws {
        let library = try makeLibrary(photos: 3)
        library.selection = [library.items[0].id]
        #expect(library.cull(key: "x", shift: true))
        #expect(library.items[0].flag == .reject)
        #expect(library.selection == [library.items[1].id])
        // Without Shift or Auto Advance, the selection stays.
        #expect(library.cull(key: "5", shift: false))
        #expect(library.selection == [library.items[1].id])
        library.autoAdvances = true
        #expect(library.cull(key: "2", shift: false))
        #expect(library.selection == [library.items[2].id])
        library.autoAdvances = false
    }

    @Test(.tags(.logic)) func filtersShowByStarsFlagAndLabel() throws {
        let library = try makeLibrary(photos: 4)
        library.items[0].rating = 5
        library.items[0].flag = .pick
        library.items[1].rating = 3
        library.items[1].label = .red
        library.items[2].flag = .reject
        #expect(!library.isFilteringByCull)
        #expect(library.shownItems.count == 4)
        library.minimumRating = 3
        #expect(library.shownItems.map(\.name) == ["Photo 1.jpg", "Photo 2.jpg"])
        library.flagFilter = .picks
        #expect(library.shownItems.map(\.name) == ["Photo 1.jpg"])
        library.clearCullFilters()
        library.flagFilter = .notRejected
        #expect(library.shownItems.map(\.name) == ["Photo 1.jpg", "Photo 2.jpg", "Photo 4.jpg"])
        library.flagFilter = .any
        library.labelFilter = [.red, .blue]
        #expect(library.shownItems.map(\.name) == ["Photo 2.jpg"])
        library.clearCullFilters()
        #expect(library.shownItems.count == 4)
    }

    @Test(.tags(.logic)) func marksAreKeptInTheProjectAndOlderProjectsOpen() throws {
        var item = LibraryItem(bookmark: Data(), name: "Photo.jpg", path: "/nowhere/Photo.jpg", importDate: Date(timeIntervalSince1970: 0))
        item.rating = 4
        item.flag = .reject
        item.label = .purple
        let kept = try JSONDecoder().decode(LibraryItem.self, from: JSONEncoder().encode(item))
        #expect(kept.rating == 4 && kept.flag == .reject && kept.label == .purple)
        // A photo as projects had them before: no rating, flag or label.
        let older = Data(#"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","bookmark":"","name":"Old.jpg","path":"/nowhere/Old.jpg","importDate":0}"#.utf8)
        let old = try JSONDecoder().decode(LibraryItem.self, from: older)
        #expect(old.rating == nil && old.flag == nil && old.label == nil && old.stars == 0)
    }
}
