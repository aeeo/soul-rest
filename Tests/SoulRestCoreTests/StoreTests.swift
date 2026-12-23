import XCTest
import SoulRestCore

final class StoreTests: XCTestCase {
    private func tempDirectory(_ name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("soul-rest-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    func testUpdatePersistsSettingsAndIncrementsRevision() throws {
        let directory = try tempDirectory("store")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try StateStore(directory: directory)
        let initial = try store.read()
        XCTAssertEqual(initial.revision, 0)

        let written = try store.update { state in
            state.settings.workMinutes = 50
            state.phase = .paused
            return state.revision
        }
        XCTAssertEqual(written, 0)
        let state = try store.read()
        XCTAssertEqual(state.revision, 1)
        XCTAssertEqual(state.settings.workMinutes, 50)
        XCTAssertEqual(state.phase, .paused)

        _ = try store.update { state in
            state.settings.restMinutes = 7
        }
        let updated = try store.read()
        XCTAssertEqual(updated.revision, 2)
        XCTAssertEqual(updated.settings.restMinutes, 7)
    }

    func testCorruptFileIsPreservedAndDefaultsUsed() throws {
        let directory = try tempDirectory("corrupt")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try StateStore(directory: directory)
        try Data("{ not valid json".utf8).write(to: store.stateURL)

        let state = try store.read()
        XCTAssertEqual(state.settings, Settings())
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        let backups = names.filter { $0.hasPrefix("state.corrupt-") }
        XCTAssertEqual(backups.count, 1)

        _ = try store.update { state in
            state.settings.workMinutes = 60
        }
        let afterUpdate = try store.read()
        XCTAssertEqual(afterUpdate.settings.workMinutes, 60)
    }

    func testFutureVersionIsNotOverwritten() throws {
        let directory = try tempDirectory("future")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try StateStore(directory: directory)
        let contents = Data(#"{"version":2,"settings":{}}"#.utf8)
        try contents.write(to: store.stateURL)
        XCTAssertThrowsError(try store.read())
        let afterRead = try Data(contentsOf: store.stateURL)
        XCTAssertEqual(afterRead, contents)
    }
}
