import XCTest

final class ConversationBuilderTests: XCTestCase {
    private func seg(_ start: Double, _ end: Double, _ text: String) -> RawSegment {
        RawSegment(start: start, end: end, text: text)
    }

    func testMergesTracksByTimeIntoTurns() {
        let result = ConversationBuilder.build(
            me: [seg(0, 2, "Good morning."), seg(2.5, 4, "Shall we start?"), seg(20, 22, "Thanks, Vandha.")],
            others: [seg(5, 8, "Yes, let's begin."), seg(9, 12, "QA can finish by Friday.")],
            myName: "Midhun",
            othersName: "Vandha"
        )
        XCTAssertEqual(result.turns.map(\.speaker), ["Midhun", "Vandha", "Midhun"])
        XCTAssertEqual(result.turns[0].text, "Good morning. Shall we start?")
        XCTAssertEqual(result.turns[0].start, 0)
        XCTAssertEqual(result.turns[1].text, "Yes, let's begin. QA can finish by Friday.")
        XCTAssertEqual(result.turns[2].start, 20)
        XCTAssertEqual(result.removedEchoLines, 0)
    }

    func testLongPauseStartsANewTurnForTheSameSpeaker() {
        let result = ConversationBuilder.build(
            me: [seg(0, 2, "First point."), seg(10, 12, "Second point after a pause.")],
            others: [],
            myName: "Me",
            othersName: "Others"
        )
        XCTAssertEqual(result.turns.count, 2)
    }

    func testVeryLongMonologueIsSplitForTimestamps() {
        let segments = (0..<40).map { seg(Double($0) * 3, Double($0) * 3 + 2.5, "Sentence \($0).") }
        let result = ConversationBuilder.build(me: [], others: segments, myName: "Me", othersName: "Others", maxTurnLength: 60)
        XCTAssertGreaterThan(result.turns.count, 1)
        XCTAssertTrue(result.turns.allSatisfy { $0.end - $0.start <= 60 })
    }

    func testMicrophoneEchoOfTheMeetingIsRemoved() {
        // On speakers the mic hears the other side a moment later.
        let result = ConversationBuilder.build(
            me: [
                seg(5.1, 8.2, "Yes, let us begin with the release."),   // echo
                seg(13, 15, "I will update the release notes."),         // the user
            ],
            others: [seg(5, 8, "Yes, let's begin with the release.")],
            myName: "Midhun",
            othersName: "Others"
        )
        XCTAssertEqual(result.removedEchoLines, 1)
        XCTAssertEqual(result.turns.map(\.speaker), ["Others", "Midhun"])
        XCTAssertEqual(result.turns.last?.text, "I will update the release notes.")
    }

    func testRealReplyDuringTheOtherSideIsKept() {
        // Talking over each other: different words, so both stay.
        let result = ConversationBuilder.build(
            me: [seg(6, 7.5, "Sorry, which build is that?")],
            others: [seg(5, 9, "The build from Tuesday has the fix for the lab report.")],
            myName: "Me",
            othersName: "Others"
        )
        XCTAssertEqual(result.removedEchoLines, 0)
        XCTAssertEqual(result.segments.count, 2)
    }

    /// A segment with per-word timings: one word every `step` seconds from `start`.
    private func timed(_ start: Double, _ text: String, step: Double = 0.3) -> RawSegment {
        let tokens = text.split(separator: " ").map(String.init)
        let words = tokens.enumerated().map { index, token in
            RawWord(text: token, start: start + Double(index) * step, end: start + Double(index) * step + step * 0.8)
        }
        return RawSegment(start: start, end: words.last?.end ?? start, text: text, words: words)
    }

    func testShortEchoNeedsTheSameMoment() {
        // Fallback for segments without word timings.
        let others = [seg(5.0, 6.0, "Yes, we will share it."), seg(30, 31, "Okay.")]
        XCTAssertTrue(ConversationBuilder.isEchoSegment(seg(5.2, 5.6, "Yes."), of: others))
        // Same word, but said by the user well after the other side.
        XCTAssertFalse(ConversationBuilder.isEchoSegment(seg(6.5, 7.0, "Yes."), of: others))
        XCTAssertFalse(ConversationBuilder.isEchoSegment(seg(50, 51, "Okay."), of: others))
    }

    func testWordLevelEchoLineIsDropped() {
        let result = ConversationBuilder.build(
            me: [timed(5.12, "Yes let's begin with the release"), timed(13, "I will update the release notes")],
            others: [timed(5.0, "Yes let's begin with the release")],
            myName: "Midhun", othersName: "Others"
        )
        XCTAssertEqual(result.removedEchoLines, 1)
        XCTAssertEqual(result.turns.map(\.speaker), ["Others", "Midhun"])
        XCTAssertEqual(result.turns.last?.text, "I will update the release notes")
    }

    func testEchoWordsAreTrimmedAndTheUsersOwnWordsKept() {
        // The mic hears "the build is ready" from the speakers, then the user answers.
        var mic = timed(5.1, "the build is ready")
        mic.words += timed(7.5, "I agree completely").words
        mic.text = "the build is ready I agree completely"
        mic.end = mic.words.last!.end
        let outcome = ConversationBuilder.removeEcho(
            from: mic,
            others: [timed(5.0, "the build is ready")],
            index: ConversationBuilder.EchoIndex([timed(5.0, "the build is ready")])
        )
        guard case .trimmed(let kept) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(kept.text, "I agree completely")
        XCTAssertEqual(kept.start, 7.5, accuracy: 0.001)
    }

    func testCoincidentalCommonWordIsKept() {
        // Both talk at once and both say "the" at the same moment: not echo.
        let others = [timed(10.0, "the release notes are ready")]
        let mine = timed(9.5, "I think the build is fine", step: 0.25)
        let outcome = ConversationBuilder.removeEcho(from: mine, others: others, index: ConversationBuilder.EchoIndex(others))
        XCTAssertEqual(outcome, .unchanged)
    }

    func testBothSidesAgreeingInTheSameWordsIsNotTakenForEcho() {
        // "okay that is fine" from the other side, and the user says the same a moment
        // later: only function and agreement words, so it stays.
        let others = [timed(40.0, "okay that is fine")]
        let mine = timed(40.2, "okay that is fine")
        let outcome = ConversationBuilder.removeEcho(from: mine, others: others, index: ConversationBuilder.EchoIndex(others))
        XCTAssertEqual(outcome, .unchanged)
        // A real echo of a sentence with content words is still removed.
        let sentence = [timed(50.0, "the printer driver arrives on wednesday")]
        let echo = timed(50.1, "the printer driver arrives on wednesday")
        XCTAssertEqual(ConversationBuilder.removeEcho(from: echo, others: sentence, index: ConversationBuilder.EchoIndex(sentence)), .dropped)
    }

    func testStrayWordBetweenEchoWordsIsDropped() {
        // "share" misheard as "chair" in the echo: still echo.
        let others = [timed(30.0, "we will share the report today")]
        let mine = timed(30.1, "we will chair the report today")
        let outcome = ConversationBuilder.removeEcho(from: mine, others: others, index: ConversationBuilder.EchoIndex(others))
        XCTAssertEqual(outcome, .dropped)
    }

    func testReplyAfterTheEchoIsKept() {
        let others = [timed(30.0, "we will share the report")]
        var mine = timed(30.1, "we will share")
        mine.words.append(RawWord(text: "Yes.", start: 32.0, end: 32.3))
        mine.text = "we will share Yes."
        mine.end = 32.3
        let outcome = ConversationBuilder.removeEcho(from: mine, others: others, index: ConversationBuilder.EchoIndex(others))
        guard case .trimmed(let kept) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(kept.text, "Yes.")
    }

    /// Real recogniser output from the synthetic test meeting: the echo of "2 issues
    /// are still open on the bar code labels" was heard as "… bar record labels".
    func testMisheardEchoIsRemovedWhole() {
        func words(_ pairs: [(String, Double)]) -> RawSegment {
            let list = pairs.map { RawWord(text: $0.0, start: $0.1, end: $0.1 + 0.25) }
            return RawSegment(start: list[0].start, end: list.last!.end, text: pairs.map(\.0).joined(separator: " "), words: list)
        }
        let others = [words([("2", 9.48), ("issues", 9.78), ("are", 10.02), ("still", 10.44), ("open", 10.68), ("on", 10.98),
                             ("the", 11.28), ("bar", 11.40), ("code", 11.64), ("labels.", 12.06)])]
        let mic = words([("2", 9.54), ("issues", 9.84), ("are", 10.08), ("still", 10.50), ("open", 10.74), ("on", 11.04),
                         ("the", 11.34), ("bar", 11.52), ("record", 11.70), ("labels.", 12.06)])
        let index = ConversationBuilder.EchoIndex(others)
        XCTAssertEqual(ConversationBuilder.removeEcho(from: mic, others: others, index: index), .dropped)
        // And the recognisers' small differences: "finish" against "finished".
        XCTAssertTrue(ConversationBuilder.sameWord("finish", "finished"))
        XCTAssertTrue(ConversationBuilder.sameWord("labels", "label"))
        XCTAssertFalse(ConversationBuilder.sameWord("is", "issues"))
        XCTAssertFalse(ConversationBuilder.sameWord("record", "code"))
    }

    /// Both talk at once (on headphones there is no echo at all): "the" and "is" match
    /// by chance, so the user's words must stay.
    func testCrossTalkKeepsTheUsersWords() {
        let others = [timed(20.0, "so the release is on Friday")]
        let index = ConversationBuilder.EchoIndex(others)
        XCTAssertEqual(ConversationBuilder.removeEcho(from: timed(20.45, "the server is down", step: 0.25), others: others, index: index), .unchanged)
        XCTAssertEqual(ConversationBuilder.removeEcho(from: timed(20.2, "no the server is not up", step: 0.25), others: others, index: index), .unchanged)
    }

    /// Several chance matches whose delays disagree are not echo either.
    func testChanceMatchesWithUnsteadyDelaysAreKept() {
        func word(_ text: String, _ start: Double) -> RawWord { RawWord(text: text, start: start, end: start + 0.2) }
        let theirs = [word("it", 10.0), word("is", 10.1), word("on", 10.5), word("the", 10.6), word("agenda", 10.9)]
        let mine = [word("I", 9.8), word("think", 10.0), word("it", 10.4), word("is", 10.15), word("on", 10.55), word("the", 11.0), word("list", 11.3)]
        let others = [RawSegment(start: 10.0, end: 11.1, text: "it is on the agenda", words: theirs)]
        let segment = RawSegment(start: 9.8, end: 11.5, text: "I think it is on the list", words: mine)
        XCTAssertEqual(ConversationBuilder.removeEcho(from: segment, others: others, index: ConversationBuilder.EchoIndex(others)), .unchanged)
    }

    /// The user's "Yes." just before the other side carries on (and the mic picks that up).
    func testReplyBeforeTheEchoIsKept() {
        let others = [timed(12.3, "Great we will review it tomorrow")]
        var mine = timed(12.36, "Great we will review it tomorrow")
        mine.words.insert(RawWord(text: "Yes.", start: 11.9, end: 12.1), at: 0)
        mine.text = "Yes. " + mine.text
        mine.start = 11.9
        let outcome = ConversationBuilder.removeEcho(from: mine, others: others, index: ConversationBuilder.EchoIndex(others))
        guard case .trimmed(let kept) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(kept.text, "Yes.")
    }

    func testNegationsAreNotTheSameWord() {
        XCTAssertFalse(ConversationBuilder.sameWord("would", "wouldn't"))
        XCTAssertFalse(ConversationBuilder.sameWord("should", "shouldnt"))
        XCTAssertTrue(ConversationBuilder.sameWord("client", "clients"))
    }

    func testShortEchoLineWithTimings() {
        let others = [timed(40.0, "Okay")]
        let index = ConversationBuilder.EchoIndex(others)
        XCTAssertEqual(ConversationBuilder.removeEcho(from: timed(40.1, "Okay."), others: others, index: index), .dropped)
        // The same word a second later is the user's own "Okay".
        XCTAssertEqual(ConversationBuilder.removeEcho(from: timed(41.0, "Okay."), others: others, index: index), .unchanged)
    }

    func testNamesAreCorrectedOnlyWhenCapitalisedAndClose() {
        let names = ["Vandha", "Lifetrenz"]
        XCTAssertEqual(ConversationBuilder.correctNames(in: "Vanda, can QA finish?", knownNames: names).0, "Vandha, can QA finish?")
        XCTAssertEqual(ConversationBuilder.correctNames(in: "Over to Midun.", knownNames: ["Midhun"]).0, "Over to Midhun.")
        XCTAssertEqual(ConversationBuilder.correctNames(in: "Ask Sreeja, please.", knownNames: ["Shreeja"]).0, "Ask Shreeja, please.")
        // Lowercase ordinary words and different first letters are left alone.
        XCTAssertEqual(ConversationBuilder.correctNames(in: "the vanda orchid", knownNames: names).0, "the vanda orchid")
        XCTAssertEqual(ConversationBuilder.correctNames(in: "Wanda said so", knownNames: names).0, "Wanda said so")
        // Already right: no change counted.
        XCTAssertEqual(ConversationBuilder.correctNames(in: "Vandha agreed.", knownNames: names).1, 0)
        // A capitalised word at the start of a sentence is usually just a sentence start.
        XCTAssertEqual(ConversationBuilder.correctNames(in: "Vanda here.", knownNames: names).0, "Vanda here.")
    }

    func testCommonWordsTiesAndExactNamesAreLeftAlone() {
        // "Share" is one letter from "Shane", but it is an ordinary word.
        XCTAssertEqual(ConversationBuilder.correctNames(in: "Please Share it.", knownNames: ["Shane"]).1, 0)
        // Equally close to two names: no guess.
        XCTAssertEqual(ConversationBuilder.correctNames(in: "Thanks Koran.", knownNames: ["Karan", "Kiran"]).0, "Thanks Koran.")
        // An exact known name is never "corrected" into another one.
        XCTAssertEqual(ConversationBuilder.correctNames(in: "Thanks Kiran.", knownNames: ["Karan", "Kiran"]).1, 0)
        // Different people, not misspellings: never rewritten.
        for (heard, known) in [("Deepak", "Deepa"), ("Arjun", "Arun"), ("Arun", "Arjun"), ("Christian", "Christina"),
                               ("Karen", "Karan"), ("Rakesh", "Rajesh"), ("Shreyas", "Shreya"), ("Krishnan", "Krishna")] {
            let sentence = "I asked \(heard) to deploy it."
            XCTAssertEqual(ConversationBuilder.correctNames(in: sentence, knownNames: [known]).0, sentence, "\(heard) vs \(known)")
        }
        XCTAssertEqual(ConversationBuilder.correctNames(in: "Welcome to Lifetrends.", knownNames: ["Lifetrenz"]).1, 0)
        // Short names (under 5 letters) are never targets.
        XCTAssertEqual(ConversationBuilder.correctNames(in: "Thanks Arum.", knownNames: ["Arun"]).1, 0)
    }

    func testCanonicalNames() {
        XCTAssertEqual(ConversationBuilder.canonicalNames(["Midhun", "midhun", "Vandha Raj", " Arun ", ""]), ["Midhun", "Arun"])
    }

    func testCorrectionsAreCountedInTheResult() {
        let result = ConversationBuilder.build(
            me: [], others: [seg(0, 2, "Over to Vanda now.")],
            myName: "Me", othersName: "Others", knownNames: ["Vandha"]
        )
        XCTAssertEqual(result.turns.first?.text, "Over to Vandha now.")
        XCTAssertEqual(result.correctedNames, 1)
    }

    func testEditDistance() {
        XCTAssertEqual(ConversationBuilder.editDistance("vanda", "vandha"), 1)
        XCTAssertEqual(ConversationBuilder.editDistance("", "abc"), 3)
        XCTAssertEqual(ConversationBuilder.editDistance("kitten", "sitting"), 3)
        XCTAssertEqual(ConversationBuilder.editDistance("abcdef", "uvwxyz", limit: 1), 2)
    }

    func testEmptyAndPunctuationOnlySegmentsAreIgnored() {
        let result = ConversationBuilder.build(
            me: [seg(0, 1, " "), seg(1, 2, "...")],
            others: [seg(3, 4, "Hello.")],
            myName: "Me", othersName: "Others"
        )
        XCTAssertEqual(result.segments.map(\.text), ["Hello."])
        XCTAssertEqual(result.removedEchoLines, 0)
    }
}
