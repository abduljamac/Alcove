import AppKit
import XCTest

@testable import AlcoveApp

final class IslandLayoutTests: XCTestCase {
    func testCameraWidthAndMenuItems() throws {
        let frame = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let left = CGRect(x: 0, y: 1085, width: 771.5, height: 32)
        let right = CGRect(x: 956.5, y: 1085, width: 771.5, height: 32)
        let visible = CGRect(x: 0, y: 75, width: 1728, height: 1005)
        let layout = try XCTUnwrap(
            IslandLayout(frame: frame, visible: visible, inset: 32, left: left, right: right, multiple: false)
        )
        let bridge = try XCTUnwrap(layout.bridge)
        XCTAssertEqual(layout.compact.width, 185)
        XCTAssertEqual(layout.compact.height, 24)
        XCTAssertEqual(layout.compact.maxY, visible.maxY)
        XCTAssertEqual(layout.compact.midX, bridge.midX)
        XCTAssertEqual(bridge.minY, visible.maxY)
        XCTAssertEqual(bridge.maxY, frame.maxY)
        for rect in [bridge, layout.compact, layout.inspector] {
            XCTAssertFalse(rect.intersects(left))
            XCTAssertFalse(rect.intersects(right))
        }
        XCTAssertTrue(visible.contains(layout.inspector))
        XCTAssertEqual(layout.inspector.maxY, layout.compact.maxY)
        let small = layout.outline(expanded: false, in: layout.inspector)
        let large = layout.outline(expanded: true, in: layout.inspector)
        XCTAssertEqual(small.boundingBoxOfPath.size, layout.compact.size)
        XCTAssertEqual(large.boundingBoxOfPath.size, layout.inspector.size)
        XCTAssertTrue(large.contains(CGPoint(x: 300, y: 1)))
        XCTAssertFalse(large.contains(CGPoint(x: 50, y: 1)))
        XCTAssertTrue(small.contains(CGPoint(x: 210, y: 1)))
        XCTAssertFalse(small.contains(CGPoint(x: 210, y: 23)))
    }

    func testOffsetMonitorAndAutoHiddenMenu() throws {
        let frame = CGRect(x: -1512, y: 120, width: 1512, height: 982)
        let left = CGRect(x: -1512, y: 1070, width: 662, height: 32)
        let right = CGRect(x: -680, y: 1070, width: 680, height: 32)
        let layout = try XCTUnwrap(
            IslandLayout(frame: frame, visible: frame, inset: 32, left: left, right: right, multiple: true))
        XCTAssertEqual(layout.compact.midX, -765)
        XCTAssertEqual(layout.inspector.midX, -765)
        XCTAssertEqual(layout.compact.maxY, 1070)
        XCTAssertEqual(layout.inspector.maxY, 1070)
        XCTAssertTrue(frame.contains(layout.inspector))
    }

    func testExternalScreenAndMissingCameraData() throws {
        let frame = CGRect(x: 1440, y: -200, width: 1920, height: 1080)
        let visible = CGRect(x: 1510, y: -200, width: 1850, height: 1056)
        for top: CGFloat in [0, 32] {
            let layout = try XCTUnwrap(
                IslandLayout(
                    frame: frame, visible: visible, inset: top, left: nil, right: nil, multiple: false))
            XCTAssertNil(layout.bridge)
            XCTAssertEqual(layout.compact.midX, visible.midX)
            XCTAssertLessThan(layout.compact.maxY, visible.maxY)
            XCTAssertTrue(visible.contains(layout.inspector))
        }
    }

    func testSmallScreens() throws {
        for width in [480, 512, 600, 800] {
            let rect = CGRect(x: 0, y: 0, width: width, height: 400)
            let layout = IslandLayout(
                frame: rect, visible: rect, inset: 0, left: nil, right: nil, multiple: true)
            if width < 512 {
                XCTAssertNil(layout)
            } else {
                XCTAssertTrue(rect.contains(try XCTUnwrap(layout).inspector))
            }
        }
    }
}
