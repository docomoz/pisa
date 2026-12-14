import Foundation

/// Keeps a completed operation alive while protected metadata is temporarily inaccessible.
public enum ProtectedFileRead {
    public static func waitForAccess<Value>(
        isolation: isolated (any Actor)? = #isolation,
        read: () throws -> Value,
        onDenied: () -> Void,
        wait: () async throws -> Void = { try await Task.sleep(nanoseconds: 3_000_000_000) }
    ) async throws -> Value {
        while true {
            try Task.checkCancellation()
            do {
                return try read()
            } catch {
                guard isPermissionDenied(error) else { throw error }
                try Task.checkCancellation()
                onDenied()
                try await wait()
            }
        }
    }

    private static func isPermissionDenied(_ error: Error) -> Bool {
        var current = error as NSError
        // Bound traversal in case an NSError chain is malformed or cyclic.
        for _ in 0..<16 {
            if current.domain == NSCocoaErrorDomain &&
                [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(current.code) {
                return true
            }
            if current.domain == NSPOSIXErrorDomain && [Int(EACCES), Int(EPERM)].contains(current.code) {
                return true
            }
            guard let underlying = current.userInfo[NSUnderlyingErrorKey] as? NSError else { return false }
            current = underlying
        }
        return false
    }
}

/// Writes files with complete protection when entitled, falling back to plain
/// atomic writes with 0o600 permissions only when a headless non-entitled
/// process receives a DataProtection EPERM/ENOTSUP on a writable directory.
public enum ProtectedFileWrite {
    public static func write(_ data: Data, to url: URL) throws {
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        } catch {
            let parent = url.deletingLastPathComponent()
            var isDir: ObjCBool = false
            guard isDataProtectionDenial(error),
                  FileManager.default.fileExists(atPath: parent.path, isDirectory: &isDir),
                  isDir.boolValue,
                  FileManager.default.isWritableFile(atPath: parent.path) else {
                throw error
            }
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    static func isDataProtectionDenial(_ error: Error) -> Bool {
        var current = error as NSError
        // Bound traversal in case an NSError chain is malformed or cyclic.
        for _ in 0..<16 {
            if current.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(ENOTSUP)].contains(current.code) {
                return true
            }
            guard let underlying = current.userInfo[NSUnderlyingErrorKey] as? NSError else { return false }
            current = underlying
        }
        return false
    }
}
