import XCTest
import SoulRestCore

final class ContractTests: XCTestCase {
    func testStatusReportEncodesSharedContractFieldNames() throws {
        let now = nowMs()
        let state = StateFile(
            revision: 7,
            heartbeatMs: now,
            settings: Settings(workMinutes: 50, restMinutes: 10),
            phase: .focus,
            remainingMs: 600_000,
            cycleMs: 3_000_000,
            signals: Signals(
                mouseAgeMs: 1500,
                keyboardAgeMs: 20_000,
                video: .video,
                videoApp: "Safari",
                videoBasis: .fullscreenAudio
            ),
            today: TodayStats(date: "2026-12-23", focusSeconds: 100, breaks: 2)
        )
        let report = StatusReport(state: state, nowMs: now)
        let data = try JSONEncoder().encode(report)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        XCTAssertEqual(object["app"] as? String, "space.soul.rest")
        XCTAssertEqual(object["platform"] as? String, "macos")
        XCTAssertEqual(object["displayState"] as? String, "video")
        XCTAssertEqual(object["heartbeatAgeMs"] as? Int, 0)
        XCTAssertEqual(object["cycleMs"] as? Int, 3_000_000)
        let settings = try XCTUnwrap(object["settings"] as? [String: Any])
        XCTAssertEqual(settings["workMinutes"] as? Int, 50)
        let signals = try XCTUnwrap(object["signals"] as? [String: Any])
        XCTAssertEqual(signals["videoBasis"] as? String, "fullscreenAudio")
        XCTAssertEqual(signals["videoApp"] as? String, "Safari")
        let today = try XCTUnwrap(object["today"] as? [String: Any])
        XCTAssertEqual(today["focusSeconds"] as? Int, 100)
        XCTAssertEqual(today["breaks"] as? Int, 2)
    }

    func testNilOptionalFieldsAreEncodedAsNullWithKeysPresent() throws {
        let state = StateFile(
            heartbeatMs: 0,
            phase: .focus,
            signals: Signals(
                mouseAgeMs: nil,
                keyboardAgeMs: nil,
                video: .none,
                videoApp: nil,
                videoBasis: .none
            )
        )
        let report = StatusReport(state: state, nowMs: nowMs())
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) as? [String: Any]
        )
        XCTAssertTrue(object.keys.contains("heartbeatAgeMs"), "status 缺少 heartbeatAgeMs")
        XCTAssertTrue(object["heartbeatAgeMs"] is NSNull, "未运行时 heartbeatAgeMs 应为 null")
        let signals = try XCTUnwrap(object["signals"] as? [String: Any])
        for key in ["mouseAgeMs", "keyboardAgeMs", "videoApp"] {
            XCTAssertTrue(signals.keys.contains(key), "signals 缺少字段 \(key)")
            XCTAssertTrue(signals[key] is NSNull, "signals.\(key) 应为 null")
        }
        XCTAssertEqual(signals["video"] as? String, "none")
        XCTAssertEqual(signals["videoBasis"] as? String, "none")

        let probe = Observation(video: .none, videoBasis: .none)
        let probeObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(probe)) as? [String: Any]
        )
        for key in ["inputAgeMs", "mouseAgeMs", "keyboardAgeMs", "videoApp"] {
            XCTAssertTrue(probeObject.keys.contains(key), "probe 缺少字段 \(key)")
            XCTAssertTrue(probeObject[key] is NSNull, "probe.\(key) 应为 null")
        }
        XCTAssertEqual(probeObject["video"] as? String, "none")
        XCTAssertEqual(probeObject["videoBasis"] as? String, "none")
    }
}
