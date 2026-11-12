import Foundation
import XCTest
@testable import GhosttyFinderCore

final class OpenRequestTests: XCTestCase {
    func testRequestPreservesUnusualFileNames() throws {
        let urls = [URL(fileURLWithPath: "/tmp/a #?&%=+ café/quote\"'\n.txt"), URL(fileURLWithPath: "/")]
        let request = try XCTUnwrap(OpenRequest.url(for: urls))
        XCTAssertEqual(try XCTUnwrap(OpenRequest.paths(from: request)).map(\.path), urls.map(\.path))
    }

    func testRejectsMalformedRequests() {
        for request in ["https://open?path=/tmp", "open-in-ghostty://other?path=/tmp",
                        "open-in-ghostty://open?path=relative", "open-in-ghostty://open",
                        "open-in-ghostty://open?path=/tmp&command=echo"] {
            XCTAssertNil(OpenRequest.paths(from: URL(string: request)!))
        }
        XCTAssertNil(OpenRequest.url(for: []))
        XCTAssertNil(OpenRequest.url(for: [URL(string: "https://example.com")!]))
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
