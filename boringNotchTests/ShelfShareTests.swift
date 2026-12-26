import AppKit
import SwiftUI
import XCTest
@testable import boringNotch

@MainActor
final class ShelfShareTests: XCTestCase {
    func testSharesTheSelectionOrEverything() {
        let items = ["一", "二", "三"].map { ShelfItem(kind: .text(string: $0)) }
        XCTAssertEqual(QuickShareService.itemsToShare(from: items, selected: []), items)
        XCTAssertEqual(QuickShareService.itemsToShare(from: items, selected: [items[1].id]), [items[1]])
        // 选中的已经不在了，就当没选。
        XCTAssertEqual(QuickShareService.itemsToShare(from: items, selected: [UUID()]), items)
        XCTAssertTrue(QuickShareService.itemsToShare(from: [], selected: []).isEmpty)
    }

    func testWaitsForTheRealResultAfterTheNotchIsReleased() async throws {
        let service = try XCTUnwrap(NSSharingService(named: .sendViaAirDrop))
        for shouldShare in [true, false] {
            var released = 0
            var results: [Bool] = []
            let delegate = SharingLifecycleDelegate(
                id: UUID(), holdDuration: .milliseconds(20),
                onEnd: { results.append($0) }, onBegin: {}, onFinish: { released += 1 })
            delegate.markServiceBegan()
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(released, 1)
            XCTAssertTrue(results.isEmpty)
            if shouldShare {
                delegate.sharingService(service, didShareItems: [])
            } else {
                delegate.sharingService(service, didFailToShareItems: [], error: CocoaError(.userCancelled))
            }
            XCTAssertEqual(results, [shouldShare])
            XCTAssertEqual(released, 1)
        }
    }

    func testSharedItemsLeaveTheShelfButTheOriginalStays() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "keep-\(UUID().uuidString).txt")
        try Data("x".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let sent = ShelfItem(kind: .file(bookmark: try url.bookmarkData()))
        let other = ShelfItem(kind: .text(string: UUID().uuidString))
        let shelf = ShelfStateViewModel.shared
        defer { shelf.removeShared([sent, other]) }
        shelf.add([sent, other])
        shelf.removeShared([sent])
        XCTAssertFalse(shelf.items.contains { $0.id == sent.id })
        XCTAssertTrue(shelf.items.contains { $0.id == other.id })
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testDraggingToTheRightEdgeDeletes() {
        let panel = NSRect(x: 100, y: 500, width: 400, height: 130)
        func check(_ x: CGFloat, _ y: CGFloat = 560, from start: CGFloat = 200) -> (closeness: Double, isArmed: Bool) {
            ShelfTrash.evaluate(center: NSPoint(x: x, y: y), start: NSPoint(x: start, y: 560), panel: panel)
        }
        XCTAssertEqual(check(300).closeness, 0)
        XCTAssertGreaterThan(check(360).closeness, 0)
        XCTAssertFalse(check(360).isArmed)
        XCTAssertTrue(check(430).isArmed)
        // 本来就靠右的，动一点点不算；往左拖更不算。
        XCTAssertFalse(check(430, from: 415).isArmed)
        XCTAssertTrue(check(460, from: 415).isArmed)
        XCTAssertEqual(check(405, from: 430).closeness, 0)
        // 拖出方框就是要拖到别处去。
        XCTAssertFalse(check(530).isArmed)
        XCTAssertFalse(check(430, 480).isArmed)
    }

    func testSandTakesTheColorsOfTheFile() {
        let image = NSImage(size: NSSize(width: 40, height: 40), flipped: false) { _ in
            NSColor(deviceRed: 0, green: 1, blue: 0, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: 20, height: 40).fill()
            return true
        }
        let grains = ShelfTrashGrain.sample(image, count: 200)
        XCTAssertEqual(grains.count, 200)
        // 透明的右半边没有沙。
        XCTAssertTrue(grains.allSatisfy { $0.place.x <= 0.5 && $0.color.y > 0.9 && $0.color.x < 0.1 })
    }

    func testNotchStaysOpenUntilTheFileIsGone() async throws {
        let vm = BoringViewModel()
        guard vm.open() else { throw XCTSkip("第一次启动的欢迎页还没过") }
        ShelfTrash.shared.release()
        vm.close()
        XCTAssertEqual(vm.notchState, .open)
        try await Task.sleep(for: .seconds(ShelfTrashFrame.releaseDuration + 0.5))
        XCTAssertFalse(ShelfTrash.shared.isActive)
        vm.close()
        XCTAssertEqual(vm.notchState, .closed)
    }

    func testPages() {
        typealias Pages = ShelfPages<ShelfItem, EmptyView>
        XCTAssertEqual([0, 1, 3, 4, 6].map(Pages.page(leading:)), [0, 1, 1, 2, 2])
    }

    func testRecognizesAirDropUnderItsLocalizedName() async throws {
        let quickShare = QuickShareService.shared
        await quickShare.discoverAvailableProviders()
        try XCTSkipIf(quickShare.availableProviders.count < 2, "系统没有返回分享服务")
        XCTAssertEqual(quickShare.availableProviders.first?.id, QuickShareProvider.airDropId)
        print("AIRDROP-ID \(QuickShareProvider.airDropId)")
    }

    func testAirDropAcceptsSeveralFilesAtOnce() throws {
        let files = try (0..<2).map { index in
            let url = FileManager.default.temporaryDirectory.appending(path: "share-\(UUID().uuidString)-\(index).txt")
            try Data("x".utf8).write(to: url)
            return url
        }
        defer { files.forEach { try? FileManager.default.removeItem(at: $0) } }
        let service = try XCTUnwrap(NSSharingService(named: .sendViaAirDrop))
        XCTAssertTrue(service.canPerform(withItems: files))
    }
}
