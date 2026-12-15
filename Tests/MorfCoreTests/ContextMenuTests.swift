import Foundation
import XCTest
@testable import MorfCore

final class ContextMenuTests: XCTestCase {
    func testCopyPathRequestRoundTripAndValidation() throws {
        let urls = [
            URL(fileURLWithPath: "/tmp/folder with spaces/a & b.txt"),
            URL(fileURLWithPath: "/tmp/another/dir"),
        ]
        let request = try XCTUnwrap(CopyPathRequest.url(for: urls))
        let parsed = try XCTUnwrap(CopyPathRequest.parse(from: request))
        XCTAssertEqual(parsed.map(\.path), urls.map(\.path))
        XCTAssertEqual(
            CopyPathRequest.clipboardText(for: parsed),
            "\"/tmp/folder with spaces/a & b.txt\"\n/tmp/another/dir"
        )
        XCTAssertEqual(
            CopyPathRequest.formattedPath("/tmp/my \"quoted\" dir"),
            "\"/tmp/my \\\"quoted\\\" dir\""
        )

        for malformed in [
            "morf://copy-path",
            "morf://copy-path?path=relative.txt",
            "morf://copy-path?path=/tmp/a.txt&extra=1",
            "https://copy-path?path=/tmp/a.txt",
        ] {
            XCTAssertNil(CopyPathRequest.parse(from: URL(string: malformed)!), "Expected nil for \(malformed)")
        }
    }

    func testCustomActionRequestRoundTripAndValidation() throws {
        let actionID = UUID()
        let urls = [
            URL(fileURLWithPath: "/tmp/my file.txt"),
            URL(fileURLWithPath: "/tmp/second.md"),
        ]
        let request = try XCTUnwrap(CustomActionRequest.url(for: urls, actionID: actionID))
        let parsed = try XCTUnwrap(CustomActionRequest.parse(from: request))
        XCTAssertEqual(parsed.actionID, actionID)
        XCTAssertEqual(parsed.urls.map(\.path), urls.map(\.path))

        for malformed in [
            "morf://custom-action?path=/tmp/a.txt",
            "morf://custom-action?id=not-a-uuid&path=/tmp/a.txt",
            "morf://custom-action?id=\(actionID.uuidString)",
            "morf://custom-action?id=\(actionID.uuidString)&path=relative.txt",
            "morf://custom-action?id=\(actionID.uuidString)&path=/tmp/a.txt&extra=1",
        ] {
            XCTAssertNil(CustomActionRequest.parse(from: URL(string: malformed)!), "Expected nil for \(malformed)")
        }
    }

    func testCustomActionValidationAndMatching() throws {
        XCTAssertThrowsError(try CustomAction(name: "  ", command: "echo hi").validated())
        XCTAssertThrowsError(try CustomAction(name: "Test", command: "  \n ").validated())

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pngFile = dir.appendingPathComponent("image.PNG")
        let txtFile = dir.appendingPathComponent("note.txt")
        let subFolder = dir.appendingPathComponent("sub", isDirectory: true)
        try Data().write(to: pngFile)
        try Data().write(to: txtFile)
        try FileManager.default.createDirectory(at: subFolder, withIntermediateDirectories: true)

        let filesOnly = CustomAction(name: "Optimize", command: "true", scope: .files, fileExtensions: ".png, jpg")
        XCTAssertEqual(filesOnly.normalizedExtensions, ["png", "jpg"])
        XCTAssertTrue(filesOnly.matches(urls: [pngFile], isContainer: false))
        XCTAssertFalse(filesOnly.matches(urls: [txtFile], isContainer: false))
        XCTAssertFalse(filesOnly.matches(urls: [pngFile, txtFile], isContainer: false))
        XCTAssertFalse(filesOnly.matches(urls: [subFolder], isContainer: false))
        XCTAssertFalse(filesOnly.matches(urls: [dir], isContainer: true))

        let foldersOnly = CustomAction(name: "Git Status", command: "git status", scope: .folders)
        XCTAssertTrue(foldersOnly.matches(urls: [dir], isContainer: true))
        XCTAssertTrue(foldersOnly.matches(urls: [subFolder], isContainer: false))
        XCTAssertFalse(foldersOnly.matches(urls: [pngFile], isContainer: false))

        let allItems = CustomAction(name: "Touch", command: "true", scope: .all)
        XCTAssertTrue(allItems.matches(urls: [pngFile], isContainer: false))
        XCTAssertTrue(allItems.matches(urls: [subFolder], isContainer: false))
        XCTAssertTrue(allItems.matches(urls: [dir], isContainer: true))
    }

    func testContextMenuConfigurationReorderingAndNormalization() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let custom = CustomAction(name: "Zip", command: "zip -r out.zip {paths}", scope: .all)
        let config = ContextMenuConfiguration(
            entries: [
                ContextMenuActionEntry(kind: .builtIn(.copyPath), isEnabled: true),
                ContextMenuActionEntry(kind: .custom(custom.id), isEnabled: true),
                ContextMenuActionEntry(kind: .builtIn(.openIn), isEnabled: true),
                ContextMenuActionEntry(kind: .builtIn(.convertTo), isEnabled: false),
                ContextMenuActionEntry(kind: .builtIn(.imageTools), isEnabled: true),
                ContextMenuActionEntry(kind: .builtIn(.newFile), isEnabled: true),
            ],
            customActions: [custom]
        )

        let fileURL = dir.appendingPathComponent("context-menu.json")
        try config.save(to: [fileURL])

        let loaded = ContextMenuConfiguration.load(from: fileURL)
        XCTAssertEqual(loaded, config)

        // Normalization adds missing built-ins and removes stale custom action IDs.
        let stale = ContextMenuConfiguration(
            entries: [
                ContextMenuActionEntry(kind: .custom(UUID()), isEnabled: true),
                ContextMenuActionEntry(kind: .builtIn(.copyPath), isEnabled: false),
            ],
            customActions: [custom]
        ).normalized()

        XCTAssertEqual(stale.entries.first, ContextMenuActionEntry(kind: .builtIn(.copyPath), isEnabled: false))
        XCTAssertTrue(stale.entries.contains(ContextMenuActionEntry(kind: .custom(custom.id), isEnabled: true)))
        XCTAssertEqual(stale.entries.count, BuiltInContextMenuAction.allCases.count + 1)
    }

    func testCustomActionRunnerExecutesCommandWithQuotingAndEnv() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("it's a file.txt")
        try Data("hello".utf8).write(to: file)

        let action = CustomAction(
            name: "Echo",
            command: "printf '%s|%s|%s|%s' {name} \"$1\" \"$MORF_DIR\" \"$PWD\""
        )
        let output = try await CustomActionRunner.run(action, urls: [file])
        let expectedDir = dir.standardizedFileURL.resolvingSymlinksInPath().path
        let parts = output.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        XCTAssertEqual(parts.count, 4)
        XCTAssertEqual(parts[0], "it's a file.txt")
        XCTAssertEqual(parts[1], file.path)
        XCTAssertEqual(URL(fileURLWithPath: parts[2]).resolvingSymlinksInPath().path, expectedDir)
        XCTAssertEqual(URL(fileURLWithPath: parts[3]).resolvingSymlinksInPath().path, expectedDir)

        let failing = CustomAction(name: "Fail", command: "echo 'boom' >&2; exit 2")
        do {
            _ = try await CustomActionRunner.run(failing, urls: [file])
            XCTFail("Expected failing command to throw")
        } catch let error as CustomActionError {
            XCTAssertEqual(error.localizedDescription, "boom")
        }
    }
}
