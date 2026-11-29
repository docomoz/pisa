import XCTest
@testable import PisaCore

final class SpokenVocabularyPerformanceTests: XCTestCase {
    func testPronunciationIndexSortsUnsortedWordsAndKeepsVariantsInFileOrder() throws {
        let dictionary = """
        ;;; pronunciation dictionary
        reed R IY1 D
        read(2) R IY1 D
        read R EH1 D # P
        reader R IY1 D ER0
        # read W OO1
        read(1) R EH1 D
        zoo Z UW1
        read(3) R AO1 D
        """
        let index = try XCTUnwrap(SpokenVocabulary.PronunciationIndex(Data(dictionary.utf8)))
        XCTAssertEqual(index.pronunciations(for: "read"), ["рид", "рэд", "рэд", "род"])
        XCTAssertEqual(index.pronunciations(for: "reader"), ["ридер"])
        XCTAssertEqual(index.pronunciations(for: "reed"), ["рид"])
        XCTAssertEqual(index.pronunciations(for: "zoo"), ["зу"])
        XCTAssertNil(index.pronunciations(for: "absent"))
        XCTAssertNil(index.pronunciations(for: "readerly"))
        XCTAssertNil(index.pronunciations(for: "зоопарк"))
        XCTAssertNil(index.pronunciations(for: "read(2)"))
    }

    func testPronunciationNormalizationPreservesOrdinarySpeechInLongMixedTurn() {
        let vocabulary = SpokenVocabulary("YClients, Retail Media, API", pronunciations: """
        clients K L AY1 AH0 N T S
        retail R IY1 T EY2 L
        media M IY1 D IY0 AH0
        """)
        let untouched = "Вчера весь день обсуждали расчёт и проверяли отчёт. Сегодня по дороге записали вопросы для коллег."
        let spoken = "На встрече обсудили ритейл медиа, согласовали эй пи ай и сохранили список в iклаинсе."
        let normalized = "На встрече обсудили Retail Media, согласовали API и сохранили список в YClients."
        XCTAssertEqual(vocabulary.apply(to: "\(untouched) \(spoken) \(untouched)"),
                       "\(untouched) \(normalized) \(untouched)")
    }
}
