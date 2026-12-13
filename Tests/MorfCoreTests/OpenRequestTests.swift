import Foundation
import XCTest
@testable import MorfCore

final class OpenRequestTests: XCTestCase {
    func testRequestPreservesUnusualFileNames() throws {
        let urls = [URL(fileURLWithPath: "/tmp/a #?&%=+ café/quote\"'\n.txt"), URL(fileURLWithPath: "/")]
        let targetID = UUID()
        let request = try XCTUnwrap(OpenRequest.url(for: urls, targetID: targetID))
        XCTAssertEqual(request.scheme, "morf")
        let parsed = try XCTUnwrap(OpenRequest.parse(from: request))
        XCTAssertEqual(parsed.targetID, targetID)
        XCTAssertEqual(parsed.urls.map(\.path), urls.map(\.path))

        // Legacy scheme without target ID remains supported.
        let legacy = try XCTUnwrap(URL(string: "open-in-ghostty://open?path=/tmp"))
        let legacyParsed = try XCTUnwrap(OpenRequest.parse(from: legacy))
        XCTAssertNil(legacyParsed.targetID)
        XCTAssertEqual(legacyParsed.urls.map(\.path), ["/tmp"])
    }

    func testRejectsMalformedRequests() {
        for request in ["https://open?path=/tmp", "morf://other?path=/tmp",
                        "morf://open?path=relative", "morf://open",
                        "morf://open?target=not-a-uuid&path=/tmp",
                        "morf://open?path=/tmp&command=echo"] {
            XCTAssertNil(OpenRequest.paths(from: URL(string: request)!))
        }
        XCTAssertNil(OpenRequest.url(for: []))
        XCTAssertNil(OpenRequest.url(for: [URL(string: "https://example.com")!]))
    }

    func testOpenTargetStoreRoundTripAndModeRecommendations() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileA = dir.appendingPathComponent("host/targets.json")
        let fileB = dir.appendingPathComponent("ext/targets.json")

        let targets = [
            OpenTarget.ghosttyDefault,
            OpenTarget(name: "Cursor", appPath: "/Applications/Cursor.app", bundleIdentifier: "com.todesktop.230313mzl4w4u92", mode: .selection),
        ]
        try OpenTargetStore.save(targets, to: [fileA, fileB])
        XCTAssertEqual(OpenTargetStore.load(from: fileA), targets)
        XCTAssertEqual(OpenTargetStore.load(from: fileB), targets)

        XCTAssertEqual(OpenTarget.recommendedMode(bundleIdentifier: "com.mitchellh.ghostty", name: "Ghostty"), .directory)
        XCTAssertEqual(OpenTarget.recommendedMode(bundleIdentifier: "com.apple.Terminal", name: "Terminal"), .directory)
        XCTAssertEqual(OpenTarget.recommendedMode(bundleIdentifier: "com.microsoft.VSCode", name: "Visual Studio Code"), .selection)
    }

    func testFilesResolveToParentsAndSelectionsAreDeduplicated() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("A folder # & café", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("run.sh")
        try Data("echo never execute this".utf8).write(to: file)
        let result = try DirectoryResolver.directories(for: [file, folder, root])
        XCTAssertEqual(result.map(\.path), [folder.path, root.path])
        XCTAssertTrue(try result.allSatisfy { try $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true })
    }

    func testMissingFileFailsRatherThanOpeningAnUnrelatedDirectory() {
        XCTAssertThrowsError(try DirectoryResolver.directories(for: [URL(fileURLWithPath: "/missing-\(UUID())/file")]))
    }

    func testRootRemainsRoot() throws {
        XCTAssertEqual(try DirectoryResolver.directories(for: [URL(fileURLWithPath: "/")]).map(\.path), ["/"])
    }

    func testSymbolicLinkToDirectoryOpensThatDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("target", isDirectory: true)
        let link = root.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        XCTAssertEqual(try DirectoryResolver.directories(for: [link]).map(\.path), [link.path])
    }
}
