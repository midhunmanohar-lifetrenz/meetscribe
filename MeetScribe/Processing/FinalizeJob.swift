import Foundation

/// Finalises one recording folder and records the outcome in its session.json.
/// Runs off the main thread; used after Stop, for crash recovery at launch and for
/// Retry. The caller must hold the folder's FolderLock for the whole run.
enum FinalizeJob {
    static func run(_ stored: StoredSession, store: RecordingStore, recovering: Bool) -> SessionMetadata {
        // `metadata` holds the fields this job owns; `merged` is session.json as saved,
        // with changes made meanwhile by others (sharing, participant names) kept.
        var metadata = stored.metadata
        metadata.status = .finalizing
        var merged = record(metadata, in: stored.folder, store: store)

        do {
            let result = try Finalizer.finalize(folder: stored.folder)
            for (kind, track) in result.tracks {
                if metadata.track(kind) == nil {
                    // A crashed session may not have listed the track yet.
                    metadata.tracks.append(TrackMetadata(kind: kind))
                }
                metadata.updateTrack(kind) { entry in
                    entry.finalFile = track.finalFile
                    if entry.frames == 0 || entry.sampleRate == 0 {
                        entry.sampleRate = track.sampleRate
                        entry.frames = track.frames
                    }
                }
            }
            metadata.mixedFile = result.mixedFile
            metadata.duration = result.duration
            addWarnings(result.notes, to: &metadata)
            if metadata.endedAt == nil {
                metadata.endedAt = metadata.startedAt.addingTimeInterval(result.duration)
            }

            if result.isComplete {
                metadata.status = recovering ? .recovered : .ready
                metadata.saveProblems = nil
            } else {
                // Some audio was saved but not all of it: say so, keep the raw files
                // so Retry can finish the job.
                metadata.status = .failed
                metadata.saveProblems = result.failures
            }

            // Record the outcome before deleting any raw audio, so a crash between the
            // two steps leaves a folder the next launch can still make sense of.
            merged = record(metadata, in: stored.folder, store: store)
            if result.isComplete {
                Finalizer.deleteRawFiles(result.rawFiles)
                Log.store.notice("Finalised \(stored.folder.lastPathComponent, privacy: .public) (\(result.duration, format: .fixed(precision: 1), privacy: .public) s)")
            } else {
                Log.store.error("Partly saved \(stored.folder.lastPathComponent, privacy: .public): \(result.failures.joined(separator: " "), privacy: .public)")
            }
        } catch FinalizerError.nothingToFinalize(let reasons) where reasons.isEmpty {
            // No audio file was ever written (stopped before the first buffer): there
            // is nothing to keep or retry.
            metadata.status = .empty
            Log.store.notice("Nothing was recorded in \(stored.folder.lastPathComponent, privacy: .public)")
            merged = record(metadata, in: stored.folder, store: store)
        } catch {
            metadata.status = .failed
            metadata.saveProblems = [error.localizedDescription]
            Log.store.error("Finalising \(stored.folder.lastPathComponent, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            merged = record(metadata, in: stored.folder, store: store)
        }
        return merged
    }

    /// Deletes the folder of a recording that captured nothing, after checking that it
    /// really holds no audio file of any kind.
    static func discardEmptyRecording(_ folder: URL) {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let audioExtensions: Set<String> = ["caf", "m4a", "wav", "aif", "aiff"]
        guard !files.contains(where: { audioExtensions.contains(($0 as NSString).pathExtension.lowercased()) }) else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Raw .caf files of a completed recording whose deletion was interrupted (the
    /// app stopped right after saving). Deleted only when the matching .m4a is readable.
    static func removeLeftoverRawFiles(_ stored: StoredSession) {
        guard stored.metadata.status == .ready || stored.metadata.status == .recovered else { return }
        for kind in TrackKind.allCases {
            let raw = stored.folder.appendingPathComponent(kind.rawFileName)
            guard FileManager.default.fileExists(atPath: raw.path),
                  Finalizer.existingOutput(stored.folder.appendingPathComponent(kind.finalFileName)) != nil
            else { continue }
            try? FileManager.default.removeItem(at: raw)
        }
    }

    private static func addWarnings(_ new: [String], to metadata: inout SessionMetadata) {
        for warning in new where !metadata.warnings.contains(warning) {
            metadata.warnings.append(warning)
        }
    }

    /// Writes the fields this job owns (status, tracks, mixed file, duration, end time,
    /// warnings) into the folder's current session.json and keeps everything else, so
    /// a change made while saving (Stop Sharing, participant names) is not undone.
    @discardableResult
    static func record(_ owned: SessionMetadata, in folder: URL, store: RecordingStore) -> SessionMetadata {
        do {
            return try store.update(folder: folder) { current in
                guard current.id == owned.id else {
                    current = owned
                    return
                }
                current.status = owned.status
                current.tracks = owned.tracks
                current.mixedFile = owned.mixedFile
                current.duration = owned.duration
                current.endedAt = owned.endedAt
                current.saveProblems = owned.saveProblems
                for warning in owned.warnings where !current.warnings.contains(warning) {
                    current.warnings.append(warning)
                }
            }
        } catch {
            // No readable session.json (for example damaged by a crash): write it whole.
            do {
                try store.save(owned, in: folder)
            } catch {
                Log.store.error("Could not save session.json: \(error.localizedDescription, privacy: .public)")
            }
            return owned
        }
    }
}
