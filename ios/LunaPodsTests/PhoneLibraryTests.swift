import XCTest
@testable import LunaPods

final class PhoneLibraryTests: XCTestCase {
    func testOldPhotoRecordDecodesIntoCurrentSchema() throws {
        let id = UUID()
        let json = """
        {"id":"\(id.uuidString)","date":0,"keep":true}
        """.data(using: .utf8)!
        let item = try JSONDecoder().decode(StationPhoto.self, from: json)
        XCTAssertEqual(item.id, id)
        XCTAssertTrue(item.favorite)
        XCTAssertEqual(item.kind, .photo)
        XCTAssertEqual(item.fileExtension, "jpg")
        XCTAssertTrue(item.tags.isEmpty)
    }

    @MainActor
    func testRawAndCameraJPGSurviveEditingReimportAndRelaunch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let raw = root.appendingPathComponent("capture.dng")
        let jpg = root.appendingPathComponent("capture.jpg")
        let rawBytes = Data([1, 3, 5]), cameraBytes = Data([2, 4, 6])
        try rawBytes.write(to: raw)
        try cameraBytes.write(to: jpg)
        let libraryRoot = root.appendingPathComponent("Library")
        let library = PhoneLibrary(directory: libraryRoot)
        // Import is independent of rendering. Deliberately invalid image bytes
        // represent a photographed original that the editor cannot decode.
        let item = try await library.registerCapture(raw: raw, companion: jpg, captureDate: Date())
        let context = LookContext(scope: .initial, light: .balanced)
        let classified = try library.classifyCapture(item.id, context: context, allowDraft: true)
        XCTAssertEqual(classified.rawCapture?.context, context)
        let grade = MyLookValues.baseline(.initial)
        _ = try library.confirmCapture(item.id, jpeg: Data([7]), grade: grade, reusable: nil)
        _ = try library.confirmCapture(item.id, jpeg: Data([8]), grade: grade, reusable: nil)
        let duplicate = try await library.registerCapture(raw: raw, companion: jpg, captureDate: Date())
        XCTAssertEqual(duplicate.id, item.id)
        try FileManager.default.removeItem(at: raw)
        try FileManager.default.removeItem(at: jpg)
        let reopened = PhoneLibrary(directory: libraryRoot)
        let files = try XCTUnwrap(reopened.rawFiles(item.id))
        XCTAssertEqual(reopened.items.count, 1)
        XCTAssertEqual(try Data(contentsOf: files.raw), rawBytes)
        XCTAssertEqual(try Data(contentsOf: files.jpeg), cameraBytes)
    }

    func testAlbumCombinesKindFavoriteUntaggedAndAllTags() {
        let matching = StationPhoto(favorite: true, kind: .photo, tags: ["people", "indoors"])
        let missingTag = StationPhoto(favorite: true, kind: .photo, tags: ["people"])
        let album = StationAlbum(name: "People indoors", kinds: ["photo"], favoritesOnly: true,
                                 requiredTags: ["people", "indoors"])
        XCTAssertTrue(album.matches(item: matching))
        XCTAssertFalse(album.matches(item: missingTag))
        XCTAssertFalse(album.matches(item: StationPhoto(favorite: false, tags: ["people", "indoors"])))
        XCTAssertFalse(StationAlbum(name: "Untagged", untaggedOnly: true).matches(item: matching))
    }

    @MainActor
    func testOriginalImportCopiesBytesDeduplicatesAndBumpsRevision() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let source = root.appendingPathComponent("sample.mp4")
        let libraryDirectory = root.appendingPathComponent("library", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data([0, 1, 2, 3, 4, 255])
        try payload.write(to: source)
        let library = PhoneLibrary(directory: libraryDirectory)
        let initialRevision = library.revision
        let item = try await library.importOriginal(source, sourceID: "test:sample")
        XCTAssertEqual(item.kind, .video)
        XCTAssertEqual(item.fileExtension, "mp4")
        XCTAssertEqual(try Data(contentsOf: library.url(item.id)), payload)
        XCTAssertNotEqual(initialRevision, library.revision)
        let revisionAfterImport = library.revision
        let duplicate = try await library.importOriginal(source, sourceID: "test:sample")
        XCTAssertEqual(duplicate.id, item.id)
        XCTAssertEqual(library.items.count, 1)
        XCTAssertEqual(library.revision, revisionAfterImport)
    }

    @MainActor
    func testAlbumAndManualTagsPersistAcrossLaunch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = PhoneLibrary(directory: root)
        let source = root.appendingPathComponent("source.jpg")
        try Data([255, 216, 255, 217]).write(to: source)
        let imported = try await library.importOriginal(source, sourceID: "test:photo")
        library.setTags([" PEOPLE ", "indoors"], for: imported.id)
        try library.saveAlbum(StationAlbum(name: "Indoor people", kinds: ["photo"], requiredTags: ["people", "indoors"]))
        let relaunched = PhoneLibrary(directory: root)
        XCTAssertEqual(relaunched.items.first?.tags, ["indoors", "people"])
        XCTAssertEqual(relaunched.albums.first?.name, "Indoor people")
        XCTAssertTrue(relaunched.albums.first?.matches(item: relaunched.items[0]) == true)
    }

}
