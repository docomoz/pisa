import AppKit
import SwiftUI

@MainActor
enum TermReviewTests {
    private static func fixture(_ state: AppState, segmentCount: Int = 18) throws -> Meeting {
        state.preferences.vocabulary = "Сбер"
        if segmentCount > 18 {
            let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
            let terms = (0..<96).map { "ТЕСТ" + String(letters[$0 / 26]) + String(letters[$0 % 26]) }
            state.preferences.vocabulary += "\n" + terms.joined(separator: "\n")
        }
        state.preferences.automaticRecording = false
        try state.library.savePreferences(state.preferences)
        var meeting = Meeting(title: "Обсуждение терминов", source: "Проверка интерфейса")
        meeting.status = .ready
        meeting.duration = Double(segmentCount * 20)
        let mapForms = ["а", "е", "ом"].map { AbbreviationFamilies.Form(base: "2ГИС", ending: $0).text }
        let lpdForms = ["ов", "ом", ""].map { AbbreviationFamilies.Form(base: "ЛПД", ending: $0).text }
        meeting.segments = (0..<segmentCount).map { index in
            let name = index.isMultiple(of: 2) ? "Куделька" : "куделька"
            let nameContext = index < 4 ? " Обсудили проект \(name)." : ""
            let text = "Обсудили обновление \(mapForms[index % mapForms.count]) и проверили MapKit, Qwen3-ASR и LLM'ки. "
                + "В расшифровке встретилось (\(lpdForms[index % lpdForms.count])). "
                + "Длинный контекст помогает проверить переносы текста и прокрутку списка вхождений до последней реплики.\(nameContext)"
            return TranscriptSegment(start: Double(index * 20), end: Double(index * 20 + 18),
                                     speaker: index.isMultiple(of: 2) ? "Анна" : "Борис",
                                     text: text)
        }
        meeting.segments[0].text += " Обсудили с Димой планы для Москвы и России. ЛПР уточнил запрос Сбера. Выбрали ЛПР'ов и написали ЛПР'ам. ЛПР'ы договорились о встрече со Сбером."
        meeting.segments[1].text += " Так, Давайте обсудим Семь задач и Новогодний график. Ну, Во-первых, что-то и как-то. Потом снова что-то и как-то."
        state.update(meeting)
        return try state.library.read(meeting.id)
    }

    private static func technologyFixture(_ state: AppState) throws -> Meeting {
        state.preferences.vocabulary = ""
        state.preferences.automaticRecording = false
        try state.library.savePreferences(state.preferences)
        var meeting = Meeting(title: "Встроенные термины", source: "Проверка словаря")
        meeting.status = .ready
        meeting.segments = [TranscriptSegment(start: 0, end: 7, speaker: "Участник",
            text: "🎙 С битуби работали вчера. Обсудили с Б2Б'ом и проверили B2B. «битуби» было в цитате."),
            TranscriptSegment(start: 8, end: 17, speaker: "Участник",
                text: "Для пи ар ди сверили API. О документации договорились с представителями компании Apple. Обсудили Roadmap и Challenge на Q3 и Q4. Встречи с 21-го по 25-го.")]
        state.update(meeting)
        return try state.library.read(meeting.id)
    }

    static func run() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Term-Review-Test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(rootURL: root)
        let original = try fixture(state)
        func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
            guard try condition() else { throw PisaError.message(message) }
        }
        let file = state.library.meetingsDirectory.appendingPathComponent(original.id.uuidString + ".json")
        let originalData = try Data(contentsOf: file)
        let occurrences = TranscriptTerms.matches("2ГИС", in: original.segments, vocabulary: state.preferences.vocabulary)
        try check(occurrences.count == 18, "Family search did not include all endings")
        let candidates = TranscriptTerms.candidates(in: original.segments, vocabulary: state.preferences.vocabulary)
        let expectedForms: [String: Set<String>] = [
            "2ГИС": ["2ГИС'а", "2ГИС'е", "2ГИС'ом"],
            "ЛПД": ["ЛПД", "ЛПД'ов", "ЛПД'ом"],
            "ЛПР": ["ЛПР", "ЛПР'ов", "ЛПР'ам", "ЛПР'ы"],
            "LLM": ["LLM'ки"]
        ]
        for (base, forms) in expectedForms {
            let candidate = try unwrap(candidates.first { $0.text == base }, "Missing preview candidate \(base)")
            try check(Set(candidate.occurrences.map(\.text)) == forms, "Incorrect preview spellings for \(base)")
        }
        try check(candidates.contains { $0.text == "2ГИС" && $0.occurrences.count == 18 }, "Family candidate was not grouped")
        try check(candidates.contains { $0.text == "ЛПР" && $0.occurrences.count == 4 }, "Cyrillic family candidate was not grouped")
        let candidateTexts = Set(candidates.map(\.text))
        try check(candidateTexts.isDisjoint(with: ["Сбер", "Сбера", "Сбером"]), "Known dictionary forms appeared as candidates")
        try check(Set(["MapKit", "Qwen3-ASR", "LLM"]).isSubset(of: candidateTexts), "Candidate list dropped a term")
        try check(candidateTexts.isDisjoint(with: ["Димой", "Москвы", "России"]), "Candidate list included a person or a place")
        try check(candidateTexts.isDisjoint(with: ["Давайте", "Семь", "Новогодний", "Во-первых", "что-то", "как-то"]),
                  "Candidate list included ordinary Russian words")
        try check(TranscriptTerms.matches("Москвы", in: original.segments).count == 1, "Manual search did not find a place name")

        try state.replaceTerms(occurrences, with: "2ГИС", meetingID: original.id)
        try check(try Data(contentsOf: file) == originalData, "No-op replacement rewrote the saved meeting")
        try check(!state.canUndoTermReplacement(meetingID: original.id), "No-op replacement created undo history")

        try state.replaceTerms(occurrences, with: "2GIS", meetingID: original.id)
        let edited = try state.library.read(original.id)
        let expected = original.segments.map { $0.text.replacingOccurrences(of: "2ГИС", with: "2GIS") }
        try check(edited.segments.map(\.text) == expected, "Family replacement lost endings or changed unrelated text")
        try check(state.meetings.first { $0.id == original.id }?.segments == edited.segments, "Persisted replacement differs from memory")
        try check(state.canUndoTermReplacement(meetingID: original.id), "Replacement cannot be undone")

        let editedData = try Data(contentsOf: file)
        var staleRejected = false
        do { try state.replaceTerms(occurrences, with: "GIS", meetingID: original.id) }
        catch { staleRejected = true }
        let staleData = try Data(contentsOf: file)
        try check(staleRejected && staleData == editedData, "Stale replacement changed the saved meeting")
        try check(state.canUndoTermReplacement(meetingID: original.id), "Stale replacement destroyed undo history")

        let current = TranscriptTerms.matches("2GIS", in: edited.segments, vocabulary: "")
        try state.replaceTerms(current, with: "2GIS", meetingID: original.id)
        try check(state.canUndoTermReplacement(meetingID: original.id), "No-op replacement destroyed previous undo history")
        try state.undoTermReplacement(meetingID: original.id)
        try check(try state.library.read(original.id).segments == original.segments, "Undo did not persist the original transcript")
        try check(state.meetings.first { $0.id == original.id }?.segments == original.segments, "Undo did not restore the in-memory transcript")
        try check(!state.canUndoTermReplacement(meetingID: original.id), "Undo history was not consumed")

        var legacy = Meeting(title: "Исправление старой расшифровки", source: "Проверка исправления")
        legacy.status = .ready
        legacy.segments = [TranscriptSegment(start: 0, end: 8, speaker: "Анна",
            text: "Позвали ЛПРов на встречу со Сбером. ЛПРы обсудили запрос Сбера.")]
        state.update(legacy)
        let cyrillic = TranscriptTerms.matches("ЛПР", in: legacy.segments, vocabulary: state.preferences.vocabulary)
        try state.replaceTerms(cyrillic, with: "ЛПР", meetingID: legacy.id)
        try check(try state.library.read(legacy.id).segments.first?.text ==
            "Позвали ЛПР'ов на встречу со Сбером. ЛПР'ы обсудили запрос Сбера.", "Incorrect saved Cyrillic correction")
        try state.undoTermReplacement(meetingID: legacy.id)
        try check(try state.library.read(legacy.id).segments == legacy.segments, "Undo lost the original Cyrillic spellings")

        let misspellings = TranscriptTerms.matches("ЛПД", in: original.segments, vocabulary: state.preferences.vocabulary)
        try check(misspellings.count == 18, "Cyrillic family search did not include all endings")
        try state.replaceTerms(misspellings, with: "ЛПР'ов", meetingID: original.id)
        let apostrophizedEdit = try state.library.read(original.id)
        let correctedForms = ["ЛПР'ов", "ЛПР'ом", "ЛПР"]
        let expectedEdit = original.segments.enumerated().map { index, segment in
            let misspelling = misspellings[index].text
            let spelling = correctedForms[index % correctedForms.count]
            return segment.text.replacingOccurrences(of: "(\(misspelling))", with: "(\(spelling))")
        }
        try check(apostrophizedEdit.segments.map(\.text) == expectedEdit,
                  "Saved Cyrillic replacement lost the apostrophe or changed an ending")
        try state.undoTermReplacement(meetingID: original.id)

        try state.addRecognitionTerm("2ГИС'ом")
        try check(state.preferences.vocabulary == "Сбер\n2ГИС", "Dictionary saved an inflected form")
        try check(try state.library.preferences().vocabulary == "Сбер\n2ГИС", "Dictionary base was not persisted")
        var duplicateRejected = false
        do { try state.addRecognitionTerm("2ГИС'е") } catch { duplicateRejected = true }
        try check(duplicateRejected && state.preferences.vocabulary == "Сбер\n2ГИС", "Dictionary added another form of the same base")
        let restarted = AppState(rootURL: root)
        try check(restarted.preferences.vocabulary == "Сбер\n2ГИС", "Dictionary base changed after restart")
        try check(restarted.meetings.first { $0.id == original.id }?.segments == original.segments, "Restored transcript changed after restart")

        let builtInMeeting = try technologyFixture(state)
        let builtIn = TranscriptTerms.candidates(in: builtInMeeting.segments, vocabulary: state.preferences.vocabulary)
        try check(Set(builtIn.map(\.text)).isDisjoint(with: ["Q3", "Q4", "roadmap", "challenge", "Roadmap", "Challenge", "21-го", "25-го"]),
                  "Candidate list included hidden planning terms or ordinal numerals")
        let business = try unwrap(builtIn.first { $0.text == "B2B" }, "Built-in term missing from empty-vocabulary meeting")
        try check(business.occurrences.map(\.text) == ["битуби", "Б2Б'ом", "B2B"], "Built-in candidate spans were not grouped")
        try state.replaceTerms(business.occurrences, with: "B2B", meetingID: builtInMeeting.id)
        try check(try state.library.read(builtInMeeting.id).segments[0].text ==
            "🎙 С B2B работали вчера. Обсудили с B2B'ом и проверили B2B. «битуби» было в цитате.",
            "Built-in term replacement changed surrounding text or lost a spoken ending")
        try state.undoTermReplacement(meetingID: builtInMeeting.id)
        try check(try state.library.read(builtInMeeting.id).segments == builtInMeeting.segments, "Built-in replacement could not be undone")
        try check(try state.library.preferences().vocabulary.isEmpty, "Built-in terms changed personal dictionary")
        try state.addRecognitionTerm("B2B")
        try check(try state.library.preferences().vocabulary == "B2B", "Explicit manual addition of a built-in term was not saved")

        var multiWord = Meeting(title: "Составные термины", source: "Проверка фраз")
        multiWord.status = .ready
        multiWord.segments = [
            TranscriptSegment(start: 0, end: 5, speaker: "Участник",
                              text: "Был AI Journey, потом обсудили Travel Hub."),
            TranscriptSegment(start: 5, end: 10, speaker: "Участник",
                              text: "Вечером снова упомянули travel hub.")
        ]
        state.update(multiWord)
        let savedMultiWord = try state.library.read(multiWord.id)
        let phraseCandidates = TranscriptTerms.candidates(in: savedMultiWord.segments, vocabulary: state.preferences.vocabulary)
        try check(Set(phraseCandidates.map(\.text)) == ["AI Journey", "Travel Hub"],
                  "Multi-word proper-name candidates were not extracted as whole phrases")
        let travelHub = try unwrap(phraseCandidates.first { $0.text == "Travel Hub" }, "Missing multi-word candidate Travel Hub")
        try check(travelHub.occurrences.map(\.text) == ["Travel Hub", "travel hub"],
                  "Multi-word candidate did not group case variants")
        try state.replaceTerms(travelHub.occurrences, with: "Travel Hub", meetingID: savedMultiWord.id)
        try check(try state.library.read(savedMultiWord.id).segments[1].text == "Вечером снова упомянули Travel Hub.",
                  "Multi-word phrase replacement did not normalize lowercase variant")
        try state.undoTermReplacement(meetingID: savedMultiWord.id)
        try check(try state.library.read(savedMultiWord.id).segments == savedMultiWord.segments,
                  "Multi-word phrase replacement could not be undone")
        try state.addRecognitionTerm("AI Journey")
        try check(try state.library.preferences().vocabulary == "B2B\nAI Journey",
                  "Multi-word term was not persisted to dictionary")
        try check(TranscriptTerms.candidates(in: savedMultiWord.segments, vocabulary: state.preferences.vocabulary).map(\.text) == ["Travel Hub"],
                  "Persisted multi-word dictionary term still appeared as a candidate")

        var sales = Meeting(title: "Однородная форма аббревиатуры", source: "Проверка замены")
        sales.status = .ready
        sales.segments = [TranscriptSegment(start: 0, end: 4, speaker: "Участник", text: "Спросили у ЛЗ'ов и ещё раз у ЛЗ'ов.")]
        state.update(sales)
        let savedSales = try state.library.read(sales.id)
        let lz = try unwrap(TranscriptTerms.candidates(in: savedSales.segments, vocabulary: state.preferences.vocabulary)
            .first { $0.text == "ЛЗ" }, "Missing homogeneous abbreviation candidate ЛЗ")
        try check(lz.observedLabel == "ЛЗ'ов", "Unexpected observedLabel for ЛЗ'ов")
        try state.replaceTerms(lz.occurrences, with: "сейлзов", meetingID: savedSales.id)
        try check(try state.library.read(savedSales.id).segments[0].text == "Спросили у сейлзов и ещё раз у сейлзов.",
                  "Homogeneous abbreviation form was not replaced with ordinary word")
        try state.undoTermReplacement(meetingID: savedSales.id)
        try check(try state.library.read(savedSales.id).segments == savedSales.segments,
                  "Undo did not restore homogeneous abbreviation replacement")

        var mixedEcom = Meeting(title: "Частичная замена в смешанной группе", source: "Проверка замены")
        mixedEcom.status = .ready
        mixedEcom.segments = [TranscriptSegment(start: 0, end: 6, speaker: "Участник", text: "Яком в рамках интеграции обсудили, потом яком и с ЯКОМ'ом.")]
        state.update(mixedEcom)
        let savedMixedEcom = try state.library.read(mixedEcom.id)
        let ecomCandidates = TranscriptTerms.candidates(in: savedMixedEcom.segments, vocabulary: state.preferences.vocabulary)
        let ecom = try unwrap(ecomCandidates.first { $0.occurrences.map(\.text) == ["Яком", "яком", "ЯКОМ'ом"] },
                              "Missing mixed-case and acronym candidate")
        let ecomResolved = ecom.occurrences.filter { TranscriptTerms.replacement(for: $0, with: "Еком", in: ecom.occurrences) != nil }
        try check(ecomResolved.map(\.text) == ["Яком", "яком"], "Unexpected resolvable occurrences in mixed group")
        try state.replaceTerms(ecomResolved, with: "Еком", meetingID: savedMixedEcom.id)
        let afterPartialEcom = try state.library.read(savedMixedEcom.id)
        try check(afterPartialEcom.segments[0].text == "Еком в рамках интеграции обсудили, потом Еком и с ЯКОМ'ом.",
                  "Partial replacement did not update compatible words or altered acronym with ending")
        let retainedEcom = TranscriptTerms.retainingCandidates(
            ecomCandidates,
            afterReplacing: ecomResolved,
            with: "Еком",
            in: Dictionary(uniqueKeysWithValues: afterPartialEcom.segments.map { ($0.id, $0) })
        )
        let remainingAcronym = try unwrap(retainedEcom.first { $0.id == ecom.id },
                                          "Remaining inflected acronym disappeared after partial replacement")
        try check(remainingAcronym.observedLabel == "ЯКОМ'ом" && remainingAcronym.occurrences.map(\.text) == ["ЯКОМ'ом"],
                  "Remaining inflected acronym kept stale occurrences")
        try state.replaceTerms(remainingAcronym.occurrences, with: "екомом", meetingID: savedMixedEcom.id)
        try check(try state.library.read(savedMixedEcom.id).segments[0].text == "Еком в рамках интеграции обсудили, потом Еком и с екомом.",
                  "Remaining inflected acronym could not be replaced with ordinary word")
        try state.undoTermReplacement(meetingID: savedMixedEcom.id)
        try check(try state.library.read(savedMixedEcom.id).segments == afterPartialEcom.segments,
                  "Undo did not restore partial replacement state")

        // Replacing a misrecognized term with an existing dictionary term learns the hint and rolls back on Undo.
        try state.addRecognitionTerm("E-COM")
        try state.addRecognitionTerm("HRBP")
        var learnedMeeting = Meeting(title: "Запоминание исправлений", source: "Проверка замены")
        learnedMeeting.status = .ready
        learnedMeeting.segments = [
            TranscriptSegment(start: 0, end: 5, speaker: "Участник", text: "Обсудили Якомовское направление и план с HRPP'ом.")
        ]
        state.update(learnedMeeting)
        let savedLearned = try state.library.read(learnedMeeting.id)
        let hrppMatches = TranscriptTerms.matches("HRPP", in: savedLearned.segments, vocabulary: state.preferences.vocabulary)
        try check(hrppMatches.map(\.text) == ["HRPP'ом"], "Expected HRPP'ом match")
        try state.replaceTerms(hrppMatches, with: "HRBP", meetingID: savedLearned.id)
        try check(try state.library.read(savedLearned.id).segments[0].text == "Обсудили Якомовское направление и план с HRBP'ом.",
                  "HRPP'ом did not replace to HRBP'ом preserving ending")
        try check(state.preferences.learnedTermHints["HRBP"]?.contains("HRPP") == true,
                  "Replacing HRPP'ом with HRBP did not persist learned hint")
        let reloaded = AppState(rootURL: root)
        try check(reloaded.preferences.learnedTermHints["HRBP"]?.contains("HRPP") == true,
                  "Learned hint did not survive AppState reload")
        try state.undoTermReplacement(meetingID: savedLearned.id)
        try check(state.preferences.learnedTermHints["HRBP"] == nil,
                  "Undo did not roll back learned hint")

        print("TERM_REVIEW_TEST_OK grouped_family persisted_replacement preserved_endings stale_rejection no_op undo dictionary_base restart built_in_terms multi_word_terms homogeneous_word_replacement partial_mixed_replacement learned_hints")
    }

    private static func unwrap<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw PisaError.message(message) }
        return value
    }

    static func preview(dictionary: Bool = false) throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Term-Review-Preview-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(rootURL: root)
        let segmentCount = CommandLine.arguments.contains("--long-transcript-preview") ? 1_800 : 18
        let meeting = try !dictionary && CommandLine.arguments.contains("--technology-terms-preview")
            ? technologyFixture(state) : fixture(state, segmentCount: segmentCount)
        let large = CommandLine.arguments.contains("--large-text") || CommandLine.arguments.contains("--large-text-preview")
        let entry = !dictionary && CommandLine.arguments.contains("--term-review-entry-preview")
        let content: AnyView
        if dictionary {
            content = AnyView(SettingsView(initialSection: .dictionary))
        } else if entry {
            state.select(meeting.id)
            content = AnyView(MainView())
        } else {
            content = AnyView(TermReview(meeting: meeting))
        }
        let size = entry ? NSSize(width: 1290, height: 760) : dictionary
            ? NSSize(width: 900, height: 700) : NSSize(width: 940, height: 660)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = dictionary ? "Pisa · Словарь распознавания" : "Pisa · Разметка терминов"
        window.contentView = NSHostingView(rootView: content.environmentObject(state).preferredColorScheme(.light)
            .environment(\.locale, Locale(identifier: "ru_RU"))
            .environment(\.appTextScale, large ? 1.2 : 1)
            .focusEffectDisabled())
        window.center(); window.makeKeyAndOrderFront(nil); app.activate(ignoringOtherApps: true)
        app.run()
    }
}
