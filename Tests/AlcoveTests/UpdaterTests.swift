import XCTest

@testable import AlcoveApp

final class UpdaterTests: XCTestCase {
    func testNewerVersions() {
        for (new, old) in [
            ("0.3.0", "0.2.0"), ("0.10.0", "0.9.1"), ("1.0", "0.9.9"), ("0.3.0", "0.3.0-beta.1"), ("0.2.0.1", "0.2.0"),
        ] {
            XCTAssertTrue(Release.isNewer(new, than: old), "\(new) should replace \(old)")
            XCTAssertFalse(Release.isNewer(old, than: new), "\(old) should not replace \(new)")
        }
        XCTAssertFalse(Release.isNewer("0.2.0", than: "0.2.0"))
        XCTAssertFalse(Release.isNewer("1.0", than: "1.0.0"))
    }
    func testReadingTheLatestRelease() throws {
        func page(_ tag: String, _ files: [String]) -> Data {
            let assets = files.map { #"{"name": "\#($0)", "browser_download_url": "https://github.com/\#($0)"}"# }
            return Data(#"{"tag_name": "\#(tag)", "assets": [\#(assets.joined(separator: ","))]}"#.utf8)
        }
        let files = ["alcove.zip.sha256", "alcove.zip"]
        let release = try XCTUnwrap(Release(page("v0.3.0", files), newerThan: "0.2.0"))
        XCTAssertEqual(release.version, "0.3.0")
        XCTAssertEqual(release.zip.lastPathComponent, "alcove.zip")
        XCTAssertEqual(release.checksum.lastPathComponent, "alcove.zip.sha256")
        XCTAssertNil(try Release(page("v0.2.0", files), newerThan: "0.2.0"))
        XCTAssertNil(try Release(page("v0.3.0", []), newerThan: "0.2.0"), "The files may still be uploading")
        let elsewhere = String(decoding: page("v0.3.0", files), as: UTF8.self)
        for other in ["file:///", "http://github.com/", "https://example.com/"] {
            let moved = Data(elsewhere.replacingOccurrences(of: "https://github.com/", with: other).utf8)
            XCTAssertNil(try Release(moved, newerThan: "0.2.0"), other)
        }
        XCTAssertThrowsError(try Release(Data("<html>".utf8), newerThan: "0.2.0"), "Not the same as being up to date")
    }
    func testChecksum() {
        let sum = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
        XCTAssertTrue(Updater.matches(Data("hello".utf8), sum + "  alcove.zip\n"))
        XCTAssertFalse(Updater.matches(Data("hello!".utf8), sum + "  alcove.zip\n"))
        XCTAssertFalse(Updater.matches(Data("hello".utf8), ""))
    }
    /// Every release is signed by the same certificate, so the signature alone would let an old one back in.
    func testOnlyTheVersionThatWasAnnouncedGoesIn() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let info: NSDictionary = ["CFBundleIdentifier": "test.app", "CFBundleShortVersionString": "0.3.0"]
        try info.write(to: folder.appendingPathComponent("Contents/Info.plist"))
        XCTAssertTrue(Updater.isVersion("0.3.0", folder, id: "test.app"))
        XCTAssertFalse(Updater.isVersion("0.4.0", folder, id: "test.app"))
        XCTAssertFalse(Updater.isVersion("0.3.0", folder, id: "another.app"))
        XCTAssertFalse(Updater.isVersion("0.3.0", folder.appendingPathComponent("gone"), id: "test.app"))
    }
    func testOnlyTheSameAppReplacesItself() throws {
        let apps = URL(fileURLWithPath: "/System/Applications")
        let one = apps.appendingPathComponent("Calculator.app")
        XCTAssertTrue(try Updater.isSameApp(one, as: one))
        XCTAssertFalse(try Updater.isSameApp(apps.appendingPathComponent("Stickies.app"), as: one))

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let changed = folder.appendingPathComponent("Calculator.app")
        try FileManager.default.copyItem(at: one, to: changed)
        try Data("changed".utf8).write(to: changed.appendingPathComponent("Contents/Resources/added.txt"))
        XCTAssertThrowsError(try Updater.isSameApp(changed, as: one), "Someone changed it after it was signed")
    }
}
