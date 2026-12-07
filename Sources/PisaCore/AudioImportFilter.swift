import Foundation
import UniformTypeIdentifiers

enum AudioImportFilter {
    private static let extensions: Set<String> = [
        "m4a", "wav", "mp3", "aac", "flac", "caf", "aiff", "ogg", "opus", "mp4", "mov"
    ]

    static var panelContentTypes: [UTType] {
        [.audio, .movie] + extensions.sorted().compactMap { UTType(filenameExtension: $0) }
    }

    static func isSupported(_ url: URL) -> Bool {
        guard url.isFileURL, !url.hasDirectoryPath else { return false }
        let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .contentTypeKey])
        guard values?.isRegularFile != false else { return false }
        return isSupported(fileExtension: url.pathExtension, contentType: values?.contentType)
    }

    static func isSupportedFileExtension(_ fileExtension: String) -> Bool {
        isSupported(fileExtension: fileExtension, contentType: nil)
    }

    static func isSupported(fileExtension: String, contentType: UTType?) -> Bool {
        let fileExtension = fileExtension.lowercased()
        if extensions.contains(fileExtension) { return true }
        if let contentType, contentType.conforms(to: .audio) || contentType.conforms(to: .movie) { return true }
        guard !fileExtension.isEmpty, let inferred = UTType(filenameExtension: fileExtension) else { return false }
        return inferred.conforms(to: .audio) || inferred.conforms(to: .movie)
    }
}
