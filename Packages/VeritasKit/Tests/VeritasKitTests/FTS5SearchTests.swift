import XCTest
import DocumentModel
@testable import SearchCore

final class FTS5SearchTests: XCTestCase {
    func testHandwritingFTS5BoundingBoxSearchAndFuzzyMatch() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dbURL = tmpDir.appendingPathComponent("test_fts5.sqlite3")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let index = try SQLiteFTS5Index(databaseURL: dbURL)
        let noteID = UUID()
        try index.replacePageIndex(
            noteID: noteID,
            noteTitle: "Physics Lecture",
            pageIndex: 2,
            snippets: [
                RecognizedPageSnippet(
                    text: "Thermodynamics Entropy Equations",
                    normalizedRect: RectD(x: 0.12, y: 0.34, width: 0.45, height: 0.08),
                    sourceType: "handwriting"
                )
            ]
        )

        // Prefix search
        let prefixHits = try index.search(query: "Thermo")
        XCTAssertEqual(prefixHits.count, 1)
        XCTAssertEqual(prefixHits[0].noteID, noteID)
        XCTAssertEqual(prefixHits[0].pageIndex, 2)
        XCTAssertEqual(prefixHits[0].normalizedRect.x, 0.12, accuracy: 1e-6)
        XCTAssertEqual(prefixHits[0].normalizedRect.y, 0.34, accuracy: 1e-6)

        // Partial / fuzzy character drop match
        let fuzzyHits = try index.search(query: "Entpy")
        XCTAssertEqual(fuzzyHits.count, 1)
        XCTAssertEqual(fuzzyHits[0].pageIndex, 2)

        // Missing unrelated words must return zero hits (no spurious `%c%h%...` LIKE matches)
        let missHits = try index.search(query: "teq")
        XCTAssertTrue(missHits.isEmpty)
        let missLong = try index.search(query: "Thermostatics")
        XCTAssertTrue(missLong.isEmpty)
    }
}
