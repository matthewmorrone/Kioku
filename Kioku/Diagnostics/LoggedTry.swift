import Foundation

// `try?` that leaves a trace: runs `body`, and on a throw logs the error with the call site and returns
// nil. For reads a screen can do without (a section stays empty) but whose failure must not look like
// "there was nothing to show".
nonisolated func logged<T>(_ body: () throws -> T, file: String = #fileID, line: Int = #line) -> T? {
    do {
        return try body()
    } catch {
        AppLog.error(.dictionary, "\(file):\(line) failed: \(error)")
        return nil
    }
}

// The same for a body that already returns an optional, so a missing result and a failure both come
// back as one nil (as `try?` flattens), with only the failure logged.
nonisolated func logged<T>(_ body: () throws -> T?, file: String = #fileID, line: Int = #line) -> T? {
    do {
        return try body()
    } catch {
        AppLog.error(.dictionary, "\(file):\(line) failed: \(error)")
        return nil
    }
}
