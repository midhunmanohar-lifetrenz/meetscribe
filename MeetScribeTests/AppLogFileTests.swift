import XCTest

final class AppLogFileTests: XCTestCase {
    func testAppendCreatesTheFolderAndKeepsEarlierLines() throws {
        let url = try TestAudio.tempFolder().appendingPathComponent("Logs/MeetScribe/MeetScribe.log")
        AppLogFile.append("one\n", to: url)
        AppLogFile.append("two\n", to: url)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "one\ntwo\n")
    }

    func testBigFileIsMovedAsideAndReplacesTheOlderOne() throws {
        let url = try TestAudio.tempFolder().appendingPathComponent("MeetScribe.log")
        let older = url.deletingLastPathComponent().appendingPathComponent("MeetScribe.1.log")
        AppLogFile.append("first generation\n", to: url, maxBytes: 10)
        AppLogFile.append("second generation\n", to: url, maxBytes: 10)   // moves the first aside
        AppLogFile.append("third generation\n", to: url, maxBytes: 10)    // replaces the older file
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "third generation\n")
        XCTAssertEqual(try String(contentsOf: older, encoding: .utf8), "second generation\n")
    }

    func testTimestampFormat() {
        let text = AppLogFile.timestamp(Date(timeIntervalSince1970: 0))
        XCTAssertEqual(text.count, 19)
    }
}
