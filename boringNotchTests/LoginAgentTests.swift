import XCTest
@testable import boringNotch

final class LoginAgentTests: XCTestCase {
    func testTurningOnAndOffWritesAndRemovesTheFile() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let agent = LoginAgent(folder: folder)
        XCTAssertFalse(agent.isEnabled)
        XCTAssertNoThrow(try agent.disable())

        try agent.enable(app: URL(filePath: "/Applications/Boring Notch.app"))
        XCTAssertTrue(agent.isEnabled)
        let saved = try PropertyListSerialization.propertyList(from: Data(contentsOf: agent.file), format: nil)
        let contents = try XCTUnwrap(saved as? [String: Any])
        XCTAssertEqual(contents["Label"] as? String, LoginAgent.label)
        XCTAssertEqual(contents["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(contents["ProgramArguments"] as? [String], ["/usr/bin/open", "-g", "/Applications/Boring Notch.app"])

        try agent.disable()
        XCTAssertFalse(agent.isEnabled)
    }
}
