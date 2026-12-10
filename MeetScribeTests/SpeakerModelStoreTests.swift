import XCTest

final class SpeakerModelStoreTests: XCTestCase {
    private func bundle() throws -> URL {
        let bundled = try TestAudio.tempFolder().appendingPathComponent("SpeakerModels", isDirectory: true)
        let models = bundled.appendingPathComponent("speaker-diarization/Embedding.mlmodelc", isDirectory: true)
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        let file = models.appendingPathComponent("weight.bin")
        try Data("model bytes".utf8).write(to: file)
        let hash = try XCTUnwrap(SpeakerModelStore.sha256(of: file))
        try "\(hash)  11  speaker-diarization/Embedding.mlmodelc/weight.bin\n".write(to: bundled.appendingPathComponent("models.sha256"), atomically: true, encoding: .utf8)
        return bundled
    }

    /// The first run copies into a support folder that does not exist yet: this failed
    /// with "The file speaker-diarization doesn't exist" when the folder was not created.
    func testFirstRunCreatesTheSupportFolderAndCopies() throws {
        let bundled = try bundle()
        let support = try TestAudio.tempFolder().appendingPathComponent("MeetScribe/SpeakerModels", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: support.path))
        try SpeakerModelStore.prepare(bundled: bundled, support: support)
        XCTAssertEqual(try Data(contentsOf: support.appendingPathComponent("speaker-diarization/Embedding.mlmodelc/weight.bin")), Data("model bytes".utf8))
    }

    func testVerifiedCopyIsKeptAndDamagedCopyIsReplaced() throws {
        let bundled = try bundle()
        let support = try TestAudio.tempFolder().appendingPathComponent("Models", isDirectory: true)
        try SpeakerModelStore.prepare(bundled: bundled, support: support)
        let copy = support.appendingPathComponent("speaker-diarization/Embedding.mlmodelc/weight.bin")
        try Data("tampered".utf8).write(to: copy)
        try SpeakerModelStore.prepare(bundled: bundled, support: support)
        XCTAssertEqual(try Data(contentsOf: copy), Data("model bytes".utf8))
    }

    func testMissingModelsAreReported() throws {
        let empty = try TestAudio.tempFolder()
        XCTAssertThrowsError(try SpeakerModelStore.prepare(bundled: empty, support: empty.appendingPathComponent("x"))) {
            XCTAssertEqual($0 as? SpeakerModelStore.Failure, .missing)
        }
    }

    func testBundledModelsInThisRepoMatchTheirHashes() throws {
        let bundled = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("MeetScribe/SpeakerModels", isDirectory: true)
        let manifest = try SpeakerModelStore.manifest(at: bundled.appendingPathComponent("models.sha256"))
        XCTAssertEqual(manifest.count, 25)
        XCTAssertTrue(SpeakerModelStore.verify(manifest, in: bundled))
    }
}
