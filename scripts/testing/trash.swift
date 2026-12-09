// trash <path>…: moves files or folders to the Trash (Finder can put them back).
import Foundation

var failed = false
for path in CommandLine.arguments.dropFirst() {
    do {
        try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
    } catch {
        FileHandle.standardError.write(Data("trash: \(path): \(error.localizedDescription)\n".utf8))
        failed = true
    }
}
exit(failed ? 1 : 0)
