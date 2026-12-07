import Darwin
import XCTest
@testable import PisaCore

final class RussianRecognitionCatch22PerformanceTests: XCTestCase {
    func testCatch22WithLargeDictionaryAndNoCompatibleTerm() {
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        let suffixes = (0..<100).map { "\(letters[$0 / 26])\(letters[$0 % 26])" }
        let numeric = suffixes.map { "2XJQVRW" + $0 }
        let nonNumeric = suffixes.map { "ZKQTRF" + $0 }
        let vocabulary = (numeric + nonNumeric).joined(separator: ", ")
        XCTAssertEqual(numeric.filter { RecognitionVocabulary.numericForms(for: $0) != nil }.count, 100)
        XCTAssertEqual(nonNumeric.filter { RecognitionVocabulary.numericForms(for: $0) == nil }.count, 100)
        XCTAssertEqual(vocabulary.count, 2_098)

        let turns = suffixes.prefix(20).map { suffix in
            [
                "Сегодня команда обсуждала новый план работы на следующий месяц. Сначала участники посмотрели свежие данные,",
                "затем сравнили сроки и отдельно уточнили бюджет. Позже коллеги проверили 7BL\(suffix) перед общим созвоном,",
                "подготовили список вопросов и отправили материалы руководителю. Завтра утром они соберутся,",
                "чтобы выбрать удобный порядок действий, назначить ответственных и согласовать дату следующей встречи.",
            ].joined(separator: " ")
        }
        XCTAssertEqual(Set(turns).count, 20)
        for turn in turns {
            let words = RussianRecognition.words(turn)
            XCTAssertEqual(words.count, 51)
            // These unique neighbors and the unlisted alphanumeric span
            // force Catch-22's numeric and nonnumeric checks on identical readings.
            XCTAssertEqual(words.filter { $0 == "проверили" || $0 == "перед" }.count, 2)
            XCTAssertTrue(words.contains(where: { $0.hasPrefix("7bl") }))
        }

        func checkTurns() -> [Bool] {
            turns.map { turn in
                RussianRecognition.canRevise(original: turn, corroboration: turn, hypothesis: turn,
                    vocabulary: vocabulary, dictionaryCorroboration: turn)
            }
        }
        let expected = Array(repeating: false, count: turns.count)
        XCTAssertEqual(checkTurns(), expected)

        let benchmark = ProcessInfo.processInfo.environment["PISA_CATCH22_BENCHMARK"] == "1"
        var cpuRuns: [Double] = []
        var wallRuns: [Double] = []
        for _ in 0..<(benchmark ? 3 : 1) {
            let cpuStart = processCPUTime()
            let wallStart = ProcessInfo.processInfo.systemUptime
            let results = checkTurns()
            wallRuns.append(ProcessInfo.processInfo.systemUptime - wallStart)
            cpuRuns.append(processCPUTime() - cpuStart)
            XCTAssertEqual(results, expected)
        }
        if benchmark {
            print("Catch-22 CPU seconds: \(cpuRuns); wall seconds: \(wallRuns)")
        } else {
            // CPU time avoids unrelated wall-clock stalls on a busy machine.
            // Leave headroom for debug builds and slower CI hosts.
            XCTAssertLessThan(cpuRuns[0], 3.0)
        }
    }

    private func processCPUTime() -> Double {
        var usage = rusage()
        XCTAssertEqual(getrusage(RUSAGE_SELF, &usage), 0)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }
}
