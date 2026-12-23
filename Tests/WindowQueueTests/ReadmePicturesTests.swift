import XCTest
@testable import WindowQueue

/// The README's pictures are all there, none is left over, and each feature with keys shows them.
final class ReadmePicturesTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func picturesInReadme() throws -> [String] {
        let readme = try String(contentsOf: root.appendingPathComponent("README.md"), encoding: .utf8)
        return readme.components(separatedBy: "docs/assets/").dropFirst().compactMap { $0.components(separatedBy: "\"").first }
    }

    func testReadmeUsesExactlyThePicturesInTheFolder() throws {
        let kept = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("docs/assets").path)
        XCTAssertEqual(Set(try picturesInReadme()), Set(kept.filter { !$0.hasPrefix(".") }))
    }

    func testEveryFeatureHasItsKeysAndItsAnimation() throws {
        let named = try picturesInReadme()
        XCTAssertEqual(named.filter { $0.hasPrefix("keys-") }, ReadmeRenderer.keys.map { "keys-\($0.name).svg" })
        XCTAssertEqual(named.filter { $0.hasSuffix(".webp") }, ReadmeRenderer.keys.map { "\($0.name).webp" })
    }

    /// The saved key pictures say what the code would draw now.
    func testKeyPicturesAreUpToDate() throws {
        for keys in ReadmeRenderer.keys {
            let saved = try String(contentsOf: root.appendingPathComponent("docs/assets/keys-\(keys.name).svg"), encoding: .utf8)
            for row in keys.rows { XCTAssertTrue(saved.contains(">\(row.text)</text>"), "\(keys.name) lacks \(row.text)") }
        }
    }

    func testTilingKeysSayGoToTheLayouts() throws {
        let tiling = try XCTUnwrap(ReadmeRenderer.keys.first { $0.name == "tiling" })
        XCTAssertEqual(tiling.rows.first { $0.groups == [["→"]] }?.text, "Go to the layouts")
    }
}
