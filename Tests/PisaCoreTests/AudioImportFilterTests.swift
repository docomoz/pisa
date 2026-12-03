import Foundation
import UniformTypeIdentifiers
import XCTest
@testable import PisaCore

final class AudioImportFilterTests: XCTestCase {
    func testSupportedAudioAndVideoExtensionsIncludingUppercase() throws {
        try withDirectory { directory in
            let names = ["voice.m4a", "voice.WAV", "voice.Mp3", "voice.aac", "voice.flac", "voice.caf",
                         "voice.aiff", "voice.ogg", "voice.opus", "video.mp4", "video.MOV"]
            let files = try names.map { try makeFile($0, in: directory) }
            XCTAssertEqual(files.filter(AudioImportFilter.isSupported), files)
        }
    }

    func testAcceptsSystemMediaTypesWithoutAnExtension() {
        XCTAssertTrue(AudioImportFilter.isSupported(fileExtension: "", contentType: .mpeg4Movie))
        XCTAssertTrue(AudioImportFilter.isSupported(fileExtension: "", contentType: .aiff))
        XCTAssertFalse(AudioImportFilter.isSupported(fileExtension: "", contentType: .pdf))
    }

    func testMixedBatchKeepsSupportedFilesInOrderAndSkipsDirectories() throws {
        try withDirectory { directory in
            let text = try makeFile("notes.txt", in: directory)
            let pdf = try makeFile("slides.pdf", in: directory)
            let audio = try makeFile("audio.mp3", in: directory)
            let video = try makeFile("video.mov", in: directory)
            let folder = directory.appendingPathComponent("folder.wav")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let link = directory.appendingPathComponent("link.mp3")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
            let remote = try XCTUnwrap(URL(string: "https://example.com/audio.wav"))

            XCTAssertEqual([text, folder, video, remote, link, pdf, audio].filter(AudioImportFilter.isSupported), [video, audio])
            XCTAssertTrue([text, pdf, folder, remote, link].filter(AudioImportFilter.isSupported).isEmpty)
        }
    }

    private func withDirectory(_ test: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        try test(directory)
    }

    private func makeFile(_ name: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data().write(to: url)
        return url
    }
}
