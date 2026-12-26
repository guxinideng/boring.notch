import AppKit
import SwiftUI
import XCTest
@testable import boringNotch

@MainActor
final class SettingsQuitKeyTests: XCTestCase {
    private func key(_ character: String, _ flags: NSEvent.ModifierFlags, window: NSWindow? = nil) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window?.windowNumber ?? 0, context: nil, characters: character,
            charactersIgnoringModifiers: character, isARepeat: false, keyCode: 12))
    }

    func testOnlyPlainCommandQCounts() throws {
        XCTAssertTrue(SettingsWindowController.isQuitKey(try key("q", .command)))
        XCTAssertTrue(SettingsWindowController.isQuitKey(try key("Q", [.command, .capsLock])))
        XCTAssertFalse(SettingsWindowController.isQuitKey(try key("q", [])))
        XCTAssertFalse(SettingsWindowController.isQuitKey(try key("q", [.command, .option])))
        XCTAssertFalse(SettingsWindowController.isQuitKey(try key("w", .command)))
    }

    /// 真的按一次：窗口关掉，应用还活着，并且还能再打开。
    func testCommandQClosesSettingsAndKeepsTheAppRunning() async throws {
        var isQuitting = false
        let observer = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in isQuitting = true }
        defer { NotificationCenter.default.removeObserver(observer) }
        let settings = SettingsWindowController.shared
        for _ in 0..<2 {
            settings.showWindow()
            try await Task.sleep(for: .seconds(0.3))
            let window = try XCTUnwrap(settings.window)
            XCTAssertTrue(window.isVisible)
            NSApp.sendEvent(try key("q", .command, window: window))
            try await Task.sleep(for: .seconds(0.3))
            XCTAssertFalse(window.isVisible)
            XCTAssertEqual(NSApp.activationPolicy(), .accessory)
        }
        XCTAssertFalse(isQuitting)
    }

    @MainActor
    func testHiddenSettingsWindowHoldsNoContent() {
        let controller = SettingsWindowController.shared
        XCTAssertFalse(controller.window?.contentView is NSHostingView<SettingsView>)
    }
}
