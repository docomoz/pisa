import AppKit
import AVFoundation
import SwiftUI

@MainActor
enum VoiceProfileTests {
    private static func waitForSearch(_ state: AppState) async throws {
        for _ in 0..<500 {
            if !state.searchInProgress { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw PisaError.message("Search did not finish")
    }
    static func run() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Voice-Test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(rootURL: root)
        try seed(state, count: 2)
        let original = state.voiceProfiles[0]
        let other = state.voiceProfiles[1]
        let newName = "Новое имя"
        let audioName = "meeting-audio.caf"
        let audioURL = try state.library.audioURL(audioName)
        let audio = try Data(contentsOf: root.appendingPathComponent("VoiceSamples").appendingPathComponent(original.examples![0].file))
        try audio.write(to: audioURL)
        var active = Meeting(title: "Сохранённая встреча", source: "Проверка")
        active.status = .ready
        active.notes = "\(original.name) упомянута в заметках"
        active.audioFiles = [audioName]
        active.audioOffsets = [audioName: 1]
        active.segments = [
            TranscriptSegment(start: 1, end: 2, speaker: original.name, text: "Меня зовут \(original.name)"),
            TranscriptSegment(start: 2, end: 3, speaker: other.name, text: "Добрый день"),
            TranscriptSegment(start: 3, end: 4, speaker: original.name, text: "Начинаем"),
            TranscriptSegment(start: 4, end: 5, speaker: "\(original.name) Петрова", text: "Хорошо"),
        ]
        for index in active.segments.indices { active.segments[index].audioFile = audioName }
        active.segments[0].embedding = original.samples[0]
        state.update(active)
        var trashed = Meeting(title: "Встреча в корзине", source: "Проверка")
        trashed.status = .ready
        trashed.deletedAt = Date()
        trashed.segments = [TranscriptSegment(start: 0, end: 3, speaker: original.name, text: "Встреча завершилась")]
        state.update(trashed)
        var unrelated = Meeting(title: "Другая встреча", source: "Проверка")
        unrelated.status = .ready
        unrelated.segments = [TranscriptSegment(start: 0, end: 2, speaker: original.name.uppercased(), text: "Другое имя говорящего")]
        state.update(unrelated)
        var expectedActive = active
        expectedActive.segments[0].speaker = newName
        expectedActive.segments[2].speaker = newName
        var expectedTrashed = trashed
        expectedTrashed.segments[0].speaker = newName

        func check(_ value: Bool, _ message: String) throws {
            if !value { throw PisaError.message(message) }
        }
        func checkTranscripts(in state: AppState) throws {
            for expected in [expectedActive, expectedTrashed, unrelated] {
                try check(state.meetings.first { $0.id == expected.id } == expected, "Incorrect in-memory transcript after rename: \(expected.title)")
                try check(try state.library.read(expected.id) == expected, "Incorrect saved transcript after rename: \(expected.title)")
            }
            try check(try Data(contentsOf: audioURL) == audio, "Rename changed meeting audio")
        }

        try state.renameVoice(original.id, to: "  Новое имя \n")
        try checkTranscripts(in: state)
        try check(state.voiceProfiles[0].name == newName, "Rename must trim and update the saved voice")
        let renamed = try state.library.voices()[0]
        try check(renamed.id == original.id && renamed.name == newName, "Rename must persist the same profile")
        try check(renamed.samples == original.samples && renamed.examples?.map(\.file) == original.examples?.map(\.file), "Rename changed training data")
        try check(VoiceMatcher.identify([1, 0], profiles: state.voiceProfiles) == newName, "Recognition still uses the old name")
        state.search = newName
        try await waitForSearch(state)
        try check(state.filtered.map(\.id) == [active.id], "Search did not index the new active transcript label")
        state.showingTrash = true
        try check(state.filtered.map(\.id) == [trashed.id], "Search did not index the new trashed transcript label")
        state.search = original.name
        try await waitForSearch(state)
        try check(state.filtered.isEmpty, "Search still indexes the old trashed transcript label")
        state.showingTrash = false
        // An older request must never overwrite the newest one, even if it completes later.
        state.search = "отсутствующее совпадение"
        state.search = newName
        try await waitForSearch(state)
        try check(state.filtered.map(\.id) == [active.id], "An older search replaced the latest result")
        state.search = ""
        try check(!state.searchInProgress && state.filtered.contains(where: { $0.id == active.id }), "Clearing search did not restore the library")

        // Demo mode has a different library and must not retain entries from the real one.
        state.search = "несуществующий запрос"
        state.openFolder()
        state.showDemo()
        try await waitForSearch(state)
        try check(state.selection == state.meetings.first?.id, "Pending folder selection replaced the demo selection")
        state.search = "Даша"
        try await waitForSearch(state)
        try check(state.filtered.count == 1 && state.filtered[0].title == "Планы на неделю", "Demo search used an outdated library")
        state.showDemo()
        try await waitForSearch(state)
        try check(state.filtered.isEmpty, "Returning from demo retained demo search entries")
        state.search = ""
        for invalid in [" \n", other.name.uppercased()] {
            var rejected = false
            do { try state.renameVoice(original.id, to: invalid) } catch { rejected = true }
            try check(rejected && state.voiceProfiles[0].name == newName, "Invalid rename was accepted")
            try checkTranscripts(in: state)
        }
        let voicesURL = root.appendingPathComponent("voices.json")
        let backupURL = root.appendingPathComponent("voices-backup.json")
        let persistedVoices = try Data(contentsOf: voicesURL)
        try FileManager.default.moveItem(at: voicesURL, to: backupURL)
        try FileManager.default.createDirectory(at: voicesURL, withIntermediateDirectories: false)
        var renameFailed = false
        do { try state.renameVoice(original.id, to: "Не сохранено") } catch { renameFailed = true }
        try check(renameFailed && state.voiceProfiles[0].name == newName, "Failed save changed the profile in memory")
        try checkTranscripts(in: state)
        var deleteFailed = false
        do { try state.forgetVoice(original.id) } catch { deleteFailed = true }
        try check(deleteFailed && state.voiceProfiles.count == 2, "Failed delete changed the saved profiles")
        for example in original.examples ?? [] {
            try check(FileManager.default.fileExists(atPath: root.appendingPathComponent("VoiceSamples").appendingPathComponent(example.file).path), "Failed save removed a voice example")
        }
        try FileManager.default.removeItem(at: voicesURL)
        try FileManager.default.moveItem(at: backupURL, to: voicesURL)
        try check(try Data(contentsOf: voicesURL) == persistedVoices, "Failed save changed the persisted profiles")
        let originalSegment = active.segments[0]
        let correctedText = "Исправленная реплика"
        try check(state.editSegmentText(correctedText, from: originalSegment, meetingID: active.id),
                  "Current segment edit did not report success")
        expectedActive.segments[0].text = correctedText
        try checkTranscripts(in: state)
        // A stale editor must preserve a newer edit saved after it was opened.
        try check(!state.editSegmentText("Устаревший черновик", from: originalSegment, meetingID: active.id),
                  "A stale editor reported a successful edit")
        try checkTranscripts(in: state)
        let meetingURL = state.library.meetingsDirectory.appendingPathComponent(active.id.uuidString + ".json")
        let meetingBackup = meetingURL.appendingPathExtension("backup")
        try FileManager.default.moveItem(at: meetingURL, to: meetingBackup)
        try FileManager.default.createDirectory(at: meetingURL, withIntermediateDirectories: false)
        try check(!state.editSegmentText("Несохранённый черновик", from: expectedActive.segments[0], meetingID: active.id),
                  "A write failure reported a successful edit")
        try check(state.meetings.first { $0.id == active.id } == expectedActive && state.message == nil,
                  "A write failure changed the meeting or presented a global error over the editor")
        try FileManager.default.removeItem(at: meetingURL)
        try FileManager.default.moveItem(at: meetingBackup, to: meetingURL)
        try checkTranscripts(in: state)
        let playing = original.examples![0]
        state.playExample(playing)
        try check(state.playingSegmentID == playing.id, "Voice example did not start")
        state.playExample(playing)
        try check(state.playingSegmentID == nil, "Voice example did not stop on second press")
        state.playExample(playing)
        try state.forgetVoice(original.id)
        try check(state.playingSegmentID == nil, "Forgetting a playing voice did not stop playback")
        try check(state.voiceProfiles.map(\.id) == [other.id], "Forgot the wrong saved voice")
        for example in original.examples ?? [] {
            try check(!FileManager.default.fileExists(atPath: root.appendingPathComponent("VoiceSamples").appendingPathComponent(example.file).path), "Forgotten voice example remains on disk")
        }
        for example in other.examples ?? [] {
            try check(FileManager.default.fileExists(atPath: root.appendingPathComponent("VoiceSamples").appendingPathComponent(example.file).path), "Another voice lost its example")
        }
        try checkTranscripts(in: state)
        let restarted = AppState(rootURL: root)
        try check(restarted.voiceProfiles.map(\.id) == [other.id], "Forgotten voice returned after restart")
        try checkTranscripts(in: restarted)

        var selfMeeting = Meeting(title: "Микрофон", source: "Проверка")
        selfMeeting.audioFiles = ["test-mic.caf", "test-remote.caf"]
        selfMeeting.segments = [
            TranscriptSegment(start: 0, end: 3, speaker: "Я", text: "Образец"),
            TranscriptSegment(start: 3, end: 6, speaker: "Я", text: "Обычная метка микрофона"),
            TranscriptSegment(start: 6, end: 9, speaker: "Я", text: "Узнанный голос с другой дорожки"),
        ]
        selfMeeting.segments[2].audioFile = "test-remote.caf"
        selfMeeting.segments[2].embedding = [1, 0]
        restarted.update(selfMeeting)
        var selfProfile = VoiceProfile(name: "Я", samples: [[1, 0]])
        selfProfile.examples = [VoiceExample(file: "example.caf", meetingID: selfMeeting.id,
                                             segmentID: selfMeeting.segments[0].id, embedding: [1, 0])]
        restarted.voiceProfiles.append(selfProfile)
        try restarted.library.saveVoices(restarted.voiceProfiles)
        try restarted.renameVoice(selfProfile.id, to: "Ведущий")
        let selfSegments = try restarted.library.read(selfMeeting.id).segments
        try check(selfSegments.map(\.speaker) == ["Ведущий", "Я", "Ведущий"], "Rename did not distinguish a voice from a generic microphone label")
        try check(selfSegments[0].audioFile == "test-mic.caf", "Rename changed the selected audio track")
        try await checkMergeAndExampleRemoval()
        try await checkSampleMoveAndBatchMerge()
        try await checkEnrollmentFailures()
        try await checkAutomaticNamesAndSampleTransfer()
        print("VOICE_PROFILES_TEST_OK rename trim duplicate empty persistence failure_atomicity playback stop delete_examples preserve_other_voice rename_transcripts search restart stale_editor generic_label merge remove_sample enrollment_cancel enrollment_stale enrollment_save_failure conflict_meeting_only automatic_names sample_transfer")
    }

    private static func checkSampleMoveAndBatchMerge() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Voice-MoveBatch-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(rootURL: root)
        try seed(state, count: 3)

        func check(_ value: Bool, _ message: String) throws {
            if !value { throw PisaError.message(message) }
        }

        var meeting = Meeting(title: "Перенос и массовое объединение", source: "Проверка")
        meeting.status = .ready
        let segMove = TranscriptSegment(start: 0, end: 4, speaker: state.voiceProfiles[0].name, text: "Ошибочно привязанная реплика")
        let segThird = TranscriptSegment(start: 4, end: 8, speaker: state.voiceProfiles[2].name, text: "Третий профиль")
        meeting.segments = [segMove, segThird]
        state.update(meeting)

        var first = state.voiceProfiles[0]
        let second = state.voiceProfiles[1]
        let third = state.voiceProfiles[2]
        var movedExample = first.examples![0]
        movedExample.meetingID = meeting.id
        movedExample.segmentID = segMove.id
        movedExample.excludedFromRecognition = true
        movedExample.exclusionReason = .identityConflict
        first.examples![0] = movedExample
        state.voiceProfiles[0] = first
        try state.library.saveVoices(state.voiceProfiles)

        let movedClipURL = root.appendingPathComponent("VoiceSamples").appendingPathComponent(movedExample.file)
        try state.moveVoiceExample(movedExample.id, from: first.id, to: second.id)
        let updatedSecond = try checkNotNil(state.voiceProfiles.first { $0.id == second.id }, "Target profile missing after sample move")
        let received = try checkNotNil(updatedSecond.examples?.first { $0.id == movedExample.id }, "Moved sample missing from target")
        try check(received.excludedFromRecognition == nil && received.exclusionReason == nil, "Identity conflict flag did not reset on transfer")
        try check(FileManager.default.fileExists(atPath: movedClipURL.path), "Transferred audio clip was deleted from disk")
        try check((try state.library.read(meeting.id)).segments[0].speaker == second.name, "Transcript segment did not update after sample transfer")

        let createdID = try state.moveVoiceExample(movedExample.id, from: second.id, toNewProfileNamed: "Новый участник")
        try check(state.voiceProfiles.contains { $0.id == createdID && $0.name == "Новый участник" }, "Transferring to a new person did not create the profile")
        try check((try state.library.read(meeting.id)).segments[0].speaker == "Новый участник", "Transcript did not update after transferring to a new person")

        try state.mergeVoices([third.id, createdID], into: second.id)
        try check(state.voiceProfiles.map(\.id).contains(second.id) &&
                  !state.voiceProfiles.map(\.id).contains(third.id) &&
                  !state.voiceProfiles.map(\.id).contains(createdID), "Batch merge did not remove merged source profiles")
        let mergedMeeting = try state.library.read(meeting.id)
        try check(mergedMeeting.segments.map(\.speaker) == [second.name, second.name], "Batch merge did not rewrite all merged speakers")
    }

    private static func checkNotNil<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw PisaError.message(message) }
        return value
    }

    private static func checkAutomaticNamesAndSampleTransfer() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Voice-Transfer-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(rootURL: root)
        try seed(state, count: 2)
        var meeting = Meeting(title: "Встреча", source: "Проверка")
        meeting.status = .ready
        meeting.audioFiles = ["meeting.caf"]
        let segment = TranscriptSegment(start: 0, end: 3, speaker: "Спикер 3", text: "Первая реплика")
        meeting.segments = [segment]
        state.update(meeting)

        let recipient = state.voiceProfiles[0]
        var oldProfile = state.voiceProfiles[1]
        oldProfile.name = segment.speaker
        oldProfile.examples?[0].meetingID = meeting.id
        oldProfile.examples?[0].segmentID = segment.id
        let sampleFolder = root.appendingPathComponent("VoiceSamples")
        let oldClip = sampleFolder.appendingPathComponent(oldProfile.examples![0].file)
        try FileManager.default.copyItem(at: oldClip, to: state.library.audioURL(meeting.audioFiles[0]))
        state.voiceProfiles = [recipient, oldProfile]
        try state.library.saveVoices(state.voiceProfiles)

        func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
            if try !condition() { throw PisaError.message(message) }
        }
        func enroll(as name: String) async throws {
            try await state.assignVoice(meetingID: meeting.id, segmentID: segment.id, name: name,
                                        allMatching: false, remember: true, extractEmbedding: { _ in [1, 1] })
        }

        let transferIsBlocked = (try? await enroll(as: "  сПиКеР\u{00A0}17  ")) == nil
        let unidentifiedIsBlocked = (try? await enroll(as: TranscriptSegment.unidentifiedSpeaker)) == nil
        let renameIsBlocked = (try? state.renameVoice(recipient.id, to: "Спикер 8")) == nil
        let mergeIsBlocked = (try? state.mergeVoice(recipient.id, into: oldProfile.id)) == nil
        try check(transferIsBlocked && unidentifiedIsBlocked && renameIsBlocked && mergeIsBlocked,
                  "A saved voice accepted an automatic name")
        try check(state.voiceProfiles == [recipient, oldProfile] &&
                  (try state.library.voices()) == [recipient, oldProfile] &&
                  (try state.library.read(meeting.id)).segments[0].speaker == segment.speaker,
                  "Rejecting an automatic name changed the saved meeting or voices")

        try await state.assignVoice(meetingID: meeting.id, segmentID: segment.id, name: "Спикер 8",
                                    allMatching: false, remember: false)
        try check(try state.library.read(meeting.id).segments[0].speaker == "Спикер 8",
                  "A meeting-only automatic label was rejected")

        let correctedName = "Виктор"
        try await state.assignVoice(meetingID: meeting.id, segmentID: segment.id, name: correctedName,
                                    allMatching: false, remember: false)
        try check(try state.library.read(meeting.id).segments[0].speaker == correctedName,
                  "Applying a name without saving the sample did not update the transcript")
        try check(state.voiceProfiles == [recipient, oldProfile] &&
                  (try state.library.voices()) == [recipient, oldProfile] &&
                  FileManager.default.fileExists(atPath: oldClip.path),
                  "Applying a name without saving the sample changed the previously saved voice")

        try await enroll(as: correctedName)
        try check(state.voiceProfiles.map(\.name) == [recipient.name, correctedName] &&
                  (try state.library.voices()).map(\.name) == [recipient.name, correctedName],
                  "Moving the only sample left an empty saved voice")
        try check(!FileManager.default.fileExists(atPath: oldClip.path), "Transferred clip was left on disk")
        let newProfile = state.voiceProfiles[1]
        try check(newProfile.examples?.count == 1, "The destination voice did not receive the sample")

        try await enroll(as: correctedName)
        try check(state.voiceProfiles.map(\.id) == [recipient.id, newProfile.id] &&
                  state.voiceProfiles[1].examples?.count == 1,
                  "Re-enrolling the same sample replaced the recipient profile or duplicated its clip")

        var legacy = VoiceProfile(name: "Борис", samples: [[-1, 0], [1, 1]])
        legacy.examples = state.voiceProfiles[1].examples
        state.voiceProfiles = [recipient, legacy]
        try state.library.saveVoices(state.voiceProfiles)
        try await enroll(as: recipient.name)
        try check(state.voiceProfiles.last?.id == legacy.id &&
                  state.voiceProfiles.last?.samples == [[-1, 0]] &&
                  state.voiceProfiles.last?.examples?.isEmpty == true,
                  "Moving the last audio sample discarded an independent legacy voice vector")
    }

    private static func checkEnrollmentFailures() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Voice-Enrollment-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(rootURL: root)
        try seed(state, count: 2)
        let sampleFolder = root.appendingPathComponent("VoiceSamples", isDirectory: true)
        let voicesURL = root.appendingPathComponent("voices.json")
        let savedFiles = try Set(FileManager.default.contentsOfDirectory(atPath: sampleFolder.path))
        var meeting = Meeting(title: "Встреча", source: "Проверка")
        meeting.status = .ready
        meeting.audioFiles = ["meeting.caf"]
        let segment = TranscriptSegment(start: 0, end: 3, speaker: "Спикер 1", text: "Первая реплика")
        state.voiceProfiles[0].examples?[0].meetingID = meeting.id
        state.voiceProfiles[0].examples?[0].segmentID = segment.id
        // Independent examples make the competing profile eligible to reject enrollment.
        state.voiceProfiles[0].examples?[1].embedding = [0.98, 0.2]
        state.voiceProfiles[0].samples[1] = [0.98, 0.2]
        try state.library.saveVoices(state.voiceProfiles)
        let savedVoices = try Data(contentsOf: voicesURL)
        let savedExample = state.voiceProfiles[0].examples![0]
        try FileManager.default.copyItem(at: sampleFolder.appendingPathComponent(savedExample.file),
                                        to: state.library.audioURL(meeting.audioFiles[0]))
        let secondReply = TranscriptSegment(start: 3, end: 4, speaker: segment.speaker, text: "Вторая реплика")
        meeting.segments = [segment, secondReply]
        state.update(meeting)
        let meetingID = meeting.id
        let segmentID = segment.id
        let name = state.voiceProfiles[0].name

        func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
            if try !condition() { throw PisaError.message(message) }
        }
        func checkUnchanged(expected: Meeting) throws {
            try check(state.meetings.first { $0.id == meetingID } == expected, "Enrollment changed the open meeting")
            try check(try state.library.read(meetingID) == expected, "Enrollment changed the persisted meeting")
            try check(state.voiceProfiles.first?.examples?.map(\.id).contains(savedExample.id) == true &&
                      Set(state.voiceProfiles.flatMap { ($0.examples ?? []).map(\.file) }) == savedFiles,
                      "Enrollment changed the open voice profiles")
            try check(try Data(contentsOf: voicesURL) == savedVoices, "Enrollment changed the persisted voice profiles")
            try check(try Set(FileManager.default.contentsOfDirectory(atPath: sampleFolder.path)) == savedFiles,
                      "Enrollment left a staged clip behind")
        }
        func withStagedSample(_ action: (Task<Void, Error>) async throws -> Void) async throws {
            let started = DispatchSemaphore(value: 0)
            let finish = DispatchSemaphore(value: 0)
            let task = Task {
                try await state.assignVoice(meetingID: meetingID, segmentID: segmentID, name: name,
                                            allMatching: false, remember: true) { _ in
                    started.signal()
                    guard finish.wait(timeout: .now() + 10) == .success else {
                        throw PisaError.message("Enrollment fixture did not release the extractor")
                    }
                    return [1, 0]
                }
            }
            do {
                let reachedExtractor = await Task.detached {
                    started.wait(timeout: .now() + 5) == .success
                }.value
                try check(reachedExtractor, "Enrollment did not reach the extractor")
                let staged = try Set(FileManager.default.contentsOfDirectory(atPath: sampleFolder.path))
                try check(staged.subtracting(savedFiles).count == 1 && savedFiles.isSubset(of: staged),
                          "Enrollment did not stage a separate clip")
                try await action(task)
            } catch {
                task.cancel()
                finish.signal()
                _ = await task.result
                throw error
            }
            finish.signal()
            if case .success = await task.result {
                throw PisaError.message("Cancelled or outdated enrollment reported success")
            }
        }

        try await withStagedSample { task in task.cancel() }
        try checkUnchanged(expected: meeting)

        var edited = meeting
        edited.segments[0].text = "Исправленная реплика"
        for index in edited.segments.indices { edited.segments[index].audioFile = meeting.audioFiles[0] }
        try await withStagedSample { _ in
            try check(!state.editSegmentText(edited.segments[0].text, from: segment, meetingID: meetingID),
                      "An editor wrote over an active voice assignment")
            // Simulate an independent transcript update while the extractor is paused.
            try check(state.update(edited), "Could not stage a concurrent transcript change")
        }
        try checkUnchanged(expected: edited)

        edited.segments[0].speaker = "Новое имя"
        try await withStagedSample { _ in
            try check(state.update(edited), "Could not stage a concurrent speaker change")
        }
        try checkUnchanged(expected: edited)

        let meetingURL = state.library.meetingsDirectory.appendingPathComponent(meetingID.uuidString + ".json")
        for destination in [meetingURL, voicesURL] {
            let backup = destination.appendingPathExtension("backup")
            try FileManager.default.moveItem(at: destination, to: backup)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            let result: Void? = try? await state.assignVoice(meetingID: meetingID, segmentID: segmentID, name: name,
                                                      allMatching: false, remember: true, extractEmbedding: { _ in [1, 0] })
            try check(result == nil, "Enrollment did not return its save failure")
            try check(state.message == nil, "Enrollment leaked an error to the main window")
            if destination == meetingURL {
                try check(try Data(contentsOf: voicesURL) == savedVoices, "Meeting write failure still saved a new profile")
            } else {
                try check(try state.library.read(meetingID) == edited, "Profile write failure did not roll back the meeting")
            }
            try FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: backup, to: destination)
            try checkUnchanged(expected: edited)
        }

        let correctedName = "Другой участник"
        var conflict: Error?
        do {
            try await state.assignVoice(meetingID: meetingID, segmentID: segmentID, name: correctedName,
                                        allMatching: false, remember: true, extractEmbedding: { _ in [1, 0] })
        } catch {
            conflict = error
        }
        try check(conflict?.localizedDescription.contains(name) == true, "A conflicting voice must return the saved name to the editor")
        try check(state.message == nil, "Voice conflict leaked an error to the main window")
        try checkUnchanged(expected: edited)

        try await state.assignVoice(meetingID: meetingID, segmentID: segmentID, name: correctedName,
                                    allMatching: false, remember: false)
        edited.segments[0].speaker = correctedName
        try checkUnchanged(expected: edited)
    }

    private static func checkMergeAndExampleRemoval() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Voice-Merge-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(rootURL: root)
        try seed(state, count: 2)
        // Legacy profiles can have a clip without a matching training vector and vice versa.
        state.voiceProfiles[0].samples.removeLast()
        state.voiceProfiles[0].samples.append([-1, 0])
        state.voiceProfiles[1].samples.append([1, 0])
        try state.library.saveVoices(state.voiceProfiles)
        let source = state.voiceProfiles[0]
        let target = state.voiceProfiles[1]
        let sourceExamples = source.examples ?? []
        let targetExamples = target.examples ?? []
        let sampleFolder = root.appendingPathComponent("VoiceSamples")
        let first = sourceExamples[0]
        let last = targetExamples[0]

        var meeting = Meeting(title: "Встреча", source: "Проверка")
        meeting.status = .ready
        meeting.audioFiles = ["meeting.caf"]
        let audioURL = try state.library.audioURL(meeting.audioFiles[0])
        try FileManager.default.copyItem(at: sampleFolder.appendingPathComponent(first.file), to: audioURL)
        meeting.segments = [
            TranscriptSegment(start: 0, end: 3, speaker: source.name, text: "Анна говорит"),
            TranscriptSegment(start: 0, end: 3, speaker: target.name, text: "Борис отвечает"),
        ]
        meeting.segments[0].embedding = [1, 1]
        state.update(meeting)
        var trashed = Meeting(title: "Корзина", source: "Проверка")
        trashed.deletedAt = Date()
        trashed.segments = [TranscriptSegment(start: 0, end: 2, speaker: source.name, text: "Готово")]
        state.update(trashed)

        func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
            if try !condition() { throw PisaError.message(message) }
        }
        func expectFailure(_ action: () throws -> Void, _ message: String) throws {
            do { try action() } catch { return }
            throw PisaError.message(message)
        }

        try expectFailure({ try state.mergeVoice(source.id, into: source.id) }, "Merged a voice into itself")
        try expectFailure({ try state.removeVoiceExample(last.id, from: target.id) }, "Removed the only audio example")
        let voicesURL = root.appendingPathComponent("voices.json")
        let backupURL = root.appendingPathComponent("voices-backup.json")
        try FileManager.default.moveItem(at: voicesURL, to: backupURL)
        try FileManager.default.createDirectory(at: voicesURL, withIntermediateDirectories: false)
        state.playExample(first)
        try expectFailure({ try state.mergeVoice(source.id, into: target.id) }, "Merge succeeded with a blocked profile store")
        try expectFailure({ try state.removeVoiceExample(first.id, from: source.id) }, "Removal succeeded with a blocked profile store")
        try expect(try state.library.read(meeting.id).segments[0].speaker == source.name, "Failed merge changed a saved meeting")
        try expect(try state.library.read(trashed.id).segments[0].speaker == source.name, "Failed merge changed a trashed meeting")
        try expect(state.voiceProfiles.count == 2 && state.playingSegmentID == first.id, "Failed save changed voices or playback")
        try expect(FileManager.default.fileExists(atPath: sampleFolder.appendingPathComponent(first.file).path), "Failed save removed audio")
        try FileManager.default.removeItem(at: voicesURL)
        try FileManager.default.moveItem(at: backupURL, to: voicesURL)

        try state.mergeVoice(source.id, into: target.id)
        let mergedIDs = Set((sourceExamples + targetExamples).map(\.id))
        try expect(state.voiceProfiles.map(\.id) == [target.id], "Merge did not keep the chosen voice")
        try expect(Set(state.voiceProfiles[0].examples?.map(\.id) ?? []) == mergedIDs, "Merge lost audio examples")
        try expect(state.voiceProfiles[0].samples.count == source.samples.count + target.samples.count + 1, "Merge lost a legacy vector or failed to restore training from a saved clip")
        try expect(VoiceMatcher.identify([1, 0], profiles: state.voiceProfiles) == target.name, "Source samples still use the old name")
        try expect(try state.library.read(meeting.id).segments.map(\.speaker) == [target.name, target.name], "Merge did not update a saved meeting")
        try expect(try state.library.read(trashed.id).segments[0].speaker == target.name, "Merge did not update a trashed meeting")
        try expect(state.meetings.first { $0.id == meeting.id }?.segments[0].speaker == target.name, "Merge did not update the open library")

        try await state.assignVoice(meetingID: meeting.id, segmentID: meeting.segments[0].id, name: target.name,
                          allMatching: false, remember: true, extractEmbedding: { _ in [1, 1] })
        let afterRemembering = Set(state.voiceProfiles[0].examples?.map(\.id) ?? [])
        try expect(afterRemembering.count == mergedIDs.count + 1 && mergedIDs.isSubset(of: afterRemembering), "Remembering a sample discarded merged clips")

        try state.removeVoiceExample(first.id, from: target.id)
        try expect(state.playingSegmentID == nil, "Removing the playing example did not stop playback")
        try expect(!FileManager.default.fileExists(atPath: sampleFolder.appendingPathComponent(first.file).path), "Removed audio example remains on disk")
        try expect(state.voiceProfiles[0].samples.filter { $0 == first.embedding }.count == sourceExamples.count, "Removal erased recognition for matching retained samples")
        try state.removeVoiceExample(last.id, from: target.id)
        try expect(VoiceMatcher.identify(last.embedding, profiles: state.voiceProfiles) == nil, "Deleted example still trains recognition")
        try expect(state.voiceProfiles[0].samples.contains([-1, 0]), "Removal erased a legacy embedding")
        let restarted = AppState(rootURL: root)
        try expect(restarted.voiceProfiles[0].samples == state.voiceProfiles[0].samples, "Edited recognition data did not survive restart")
        try expect(Set(restarted.voiceProfiles[0].examples?.map(\.id) ?? []) == afterRemembering.subtracting([first.id, last.id]), "Edited audio list did not survive restart")
    }

    static func seed(_ state: AppState, count: Int) throws {
        let folder = state.library.root.appendingPathComponent("VoiceSamples", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000)!
        buffer.frameLength = 48000
        for index in 0..<48000 { buffer.floatChannelData![0][index] = Float(sin(Double(index) * 0.08) * 0.025) }
        var profiles: [VoiceProfile] = []
        for index in 0..<count {
            let embedding: [Float] = index == 0 ? [1, 0] : [0, 1]
            var profile = VoiceProfile(name: index == 0 ? "Анна" : index == 1 ? "Борис" : index == 2 ? "Екатерина Александровна с очень длинным именем для проверки переноса в списке сохранённых голосов" : "Участник \(index + 1)", samples: [embedding])
            var examples: [VoiceExample] = []
            for _ in 0..<(index == 0 ? 10 : [1, 2, 0, 4][(index - 1) % 4]) {
                let filename = UUID().uuidString + ".caf"
                let file = try AVAudioFile(forWriting: folder.appendingPathComponent(filename), settings: format.settings)
                try file.write(from: buffer); file.close()
                examples.append(VoiceExample(file: filename, meetingID: UUID(), segmentID: UUID(), embedding: embedding))
            }
            profile.examples = examples
            if !examples.isEmpty { profile.samples = examples.map(\.embedding) }
            profiles.append(profile)
        }
        try state.library.saveVoices(profiles); state.voiceProfiles = profiles
    }

    static func preview() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Voices-Preview-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(rootURL: root)
        if !CommandLine.arguments.contains("--empty") {
            try seed(state, count: 12)
            let now = Date()
            let calendar = Calendar.current
            if let examples = state.voiceProfiles.first?.examples, !examples.isEmpty {
                let dates = [
                    now,
                    calendar.date(byAdding: .day, value: -1, to: now) ?? now,
                    calendar.date(byAdding: .day, value: -6, to: now) ?? now,
                ]
                let titles = [
                    "Обсуждение планов команды на следующую неделю",
                    "Синхронизация по релизу",
                    "Разбор обратной связи",
                ]
                for (index, example) in examples.enumerated() {
                    var meeting = Meeting(title: titles[index % titles.count], source: "Проверка")
                    meeting.id = example.meetingID
                    meeting.date = dates[index % dates.count]
                    var segment = TranscriptSegment(start: 12, end: 19, speaker: state.voiceProfiles[0].name,
                                                    text: "Давайте зафиксируем ключевые сроки по задачам и вернёмся к деталям на следующем созвоне.")
                    segment.id = example.segmentID
                    meeting.segments = [segment]
                    state.update(meeting)
                }
            }
        }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: SettingsWindowController.defaultSize),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Pisa · Голоса"
        window.appearance = NSAppearance(named: .aqua)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.minSize = SettingsWindowController.minSize
        window.contentView = NSHostingView(rootView: SettingsView(initialSection: .voices).environmentObject(state).preferredColorScheme(.light).environment(\.locale, Locale(identifier: "ru_RU"))
            .environment(\.appTextScale, CommandLine.arguments.contains("--large-text-preview") ? 1.2 : 1))
        window.center(); window.makeKeyAndOrderFront(nil); app.activate(ignoringOtherApps: true)
        app.run()
    }
}
