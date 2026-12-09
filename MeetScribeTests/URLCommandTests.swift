import XCTest

final class URLCommandTests: XCTestCase {
    private func command(_ string: String) -> URLCommand? {
        URLCommand(url: URL(string: string)!)
    }

    func testStartWithTitle() {
        XCTAssertEqual(command("meetscribe://start?title=Weekly%20sync"), .start(title: "Weekly sync"))
    }

    func testStartWithParticipants() {
        XCTAssertEqual(command("meetscribe://start?title=Lab%20sync&with=Vandha,%20Arun"), .start(title: "Lab sync", participants: "Vandha, Arun"))
        XCTAssertEqual(command("meetscribe://start?with=%20"), .start(title: nil, participants: nil))
    }

    func testStartWithoutOrBlankTitle() {
        XCTAssertEqual(command("meetscribe://start"), .start(title: nil))
        XCTAssertEqual(command("meetscribe://start?title=%20%20"), .start(title: nil))
    }

    func testOtherCommands() {
        XCTAssertEqual(command("meetscribe://stop"), .stop)
        XCTAssertEqual(command("meetscribe://toggle"), .toggle)
        XCTAssertEqual(command("meetscribe://pause"), .pause)
        XCTAssertEqual(command("meetscribe://resume"), .resume)
        XCTAssertEqual(command("meetscribe://continue"), .resume)
        XCTAssertEqual(command("meetscribe://pause-toggle"), .togglePause)
        XCTAssertEqual(command("MeetScribe:///PAUSE"), .pause)
        XCTAssertEqual(command("meetscribe://open"), .openFolder)
        XCTAssertEqual(command("meetscribe://quit"), .quit)
    }

    func testCaseAndPathForms() {
        XCTAssertEqual(command("MeetScribe://STOP"), .stop)
        XCTAssertEqual(command("meetscribe:stop"), .stop)
        XCTAssertEqual(command("meetscribe:///toggle"), .toggle)
    }

    func testHelp() {
        XCTAssertEqual(command("meetscribe://help"), .help(section: nil))
        XCTAssertEqual(command("meetscribe://help?section=minutes-with-claude"), .help(section: "minutes-with-claude"))
    }

    func testDismissAndHelpSections() {
        XCTAssertEqual(command("meetscribe://dismiss"), .dismiss)
        XCTAssertEqual(HelpAnchors.resolve(nil), "")
        XCTAssertEqual(HelpAnchors.resolve("claude"), "minutes-with-claude")
        XCTAssertEqual(HelpAnchors.resolve("Transcripts"), "the-transcript")
        XCTAssertEqual(HelpAnchors.resolve("privacy"), "privacy")
        XCTAssertEqual(HelpAnchors.resolve("pause"), "pause-and-resume")
        XCTAssertEqual(HelpAnchors.resolve("language"), "when-the-transcript-does-not-match-what-was-said")
        XCTAssertEqual(HelpAnchors.resolve("what-claude-can-see"), "what-claude-can-see", "any heading id")
        XCTAssertEqual(HelpAnchors.resolve("x'); alert(1); ('"), "", "never passes script to the page")
    }

    func testRejectsUnknown() {
        XCTAssertNil(command("meetscribe://delete"))
        XCTAssertNil(command("https://start"))
        XCTAssertNil(command("meetscribe://"))
    }
}
