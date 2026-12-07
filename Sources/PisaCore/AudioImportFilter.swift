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

public extension Meeting {
    static func importedTitle(from url: URL) -> String? {
        let lastComponent = url.lastPathComponent
        guard !lastComponent.isEmpty, lastComponent != "/" else { return nil }
        let pathExtension = url.pathExtension
        if lastComponent.hasPrefix("."), pathExtension.isEmpty {
            let candidateExtension = String(lastComponent.dropFirst())
            if AudioImportFilter.isSupportedFileExtension(candidateExtension) {
                return nil
            }
        }
        let stem = !pathExtension.isEmpty && AudioImportFilter.isSupportedFileExtension(pathExtension)
            ? url.deletingPathExtension().lastPathComponent
            : lastComponent
        let clean = stem
            .precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: "_", with: " ")
            .components(separatedBy: CharacterSet.whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !clean.isEmpty, !clean.allSatisfy({ $0 == "." }) else { return nil }
        return clean
    }

    static func importedAudio(from url: URL, date: Date = Date()) -> Meeting {
        var meeting = Meeting(title: "", source: "Аудиофайл")
        meeting.date = date
        if let title = importedTitle(from: url) {
            meeting.title = title
            meeting.titleOrigin = .custom
            meeting.automaticTitle = nil
        } else {
            meeting.title = meeting.defaultTitle
            meeting.automaticTitle = meeting.title
            meeting.titleOrigin = nil
        }
        return meeting
    }
}
