import Foundation

public enum TestTemporaryDirectory {
    /// Fixture root owned by this test process.
    public static let url: URL = {
        // Darwin Foundation uses the system temp directory even when TMPDIR is set.
        let parent = ProcessInfo.processInfo.environment["TMPDIR"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory
        let template = parent.appendingPathComponent("neoanki2-tests.XXXXXXXX", isDirectory: true)
        var path = template.path.utf8CString
        guard let directory = path.withUnsafeMutableBufferPointer({ buffer in
            mkdtemp(buffer.baseAddress).map { String(cString: $0) }
        }) else {
            fatalError("Could not create a NeoAnki2 test directory in \(parent.path)")
        }

        atexit {
            do {
                try FileManager.default.removeItem(at: url)
            } catch CocoaError.fileNoSuchFile {
                // A surrounding test runner can also remove its temp tree.
            } catch {
                let message = "Could not remove NeoAnki2 test directory \(url.path): \(error)\n"
                FileHandle.standardError.write(Data(message.utf8))
            }
        }
        return URL(fileURLWithPath: directory, isDirectory: true)
    }()
}
