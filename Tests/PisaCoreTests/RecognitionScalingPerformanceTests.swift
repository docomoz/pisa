import Darwin
import Foundation
import XCTest
@testable import PisaCore

final class RecognitionScalingPerformanceTests: XCTestCase {
    private static let terms: [String] = makeTerms()

    private static func makeTerms() -> [String] {
        let brands: [String] = [
            "2ГИС", "B2B", "7BL", "Контур", "Сбер", "Авито", "Яндекс", "Тинькофф",
            "Купер", "Самокат", "Мегамаркет", "Прайм", "Геопэй", "Росатом", "МойСклад",
            "Kubernetes", "PostgreSQL", "Grafana", "SwiftUI", "ClickHouse", "OpenTelemetry",
            "GitHub Actions", "Elastic Search", "Redis", "Parakeet", "GigaAM"
        ]
        let surnames: [String] = [
            "Берёзкин", "Егоров", "Иванов", "Кузнецов", "Соколова", "Волков", "Смирнова", "Никитин",
            "Попова", "Морозов", "Лебедева", "Козлов", "Новикова", "Орлов", "Петрова", "Фёдоров",
            "Беляева", "Захаров", "Макарова", "Громов", "Борисова", "Антонов", "Тихонова", "Крылов"
        ]
        let productNames: [String] = [
            "Navio", "Docker", "Kafka", "Sentry", "Figma", "DataLens", "Vault",
            "Terraform", "Ansible", "Prometheus", "TypeScript", "FastAPI", "Redshift",
            "Nginx", "PostGIS", "OpenSearch", "RethinkDB", "Metabase", "Airflow", "Mattermost"
        ]
        let suffixes: [String] = ["ix", "ora", "ex", "ium", "iq", "ia"]
        var variants: [String] = []
        variants.reserveCapacity(productNames.count * suffixes.count)
        for product: String in productNames {
            let base: String = product.lowercased().capitalized
            for suffix: String in suffixes {
                variants.append(base + suffix)
            }
        }
        let letters: [Character] = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        var acronyms: [String] = []
        acronyms.reserveCapacity(30)
        for index: Int in 0..<30 {
            let first = letters[index / 26]
            let second = letters[index % 26]
            acronyms.append("2XQZ\(first)\(second)")
        }
        var result: [String] = []
        result.reserveCapacity(brands.count + surnames.count + variants.count + acronyms.count)
        result.append(contentsOf: brands)
        result.append(contentsOf: surnames)
        result.append(contentsOf: variants)
        result.append(contentsOf: acronyms)
        return result
    }

    private static func turns(containing phrase: String) -> [String] {
        let topics = ["отчёт", "план", "бюджет", "график", "доклад", "макет", "анализ", "расчёт", "прогноз", "пилот",
                      "релиз", "договор", "протокол", "пакет", "реестр", "список", "архив", "проект", "обзор", "сценарий"]
        let turns = topics.map { topic in
            "Сегодня команда обсуждала новый план работы на следующий месяц. Сначала участники посмотрели свежие данные, " +
            "затем сравнили сроки и отдельно уточнили бюджет. Позже коллеги проверили \(phrase) перед общим созвоном, " +
            "подготовили \(topic) для руководителя. Завтра утром они соберутся, чтобы выбрать удобный порядок действий, " +
            "назначить ответственных и согласовать дату следующей встречи."
        }
        XCTAssertEqual(turns.count, 20)
        XCTAssertTrue(turns.allSatisfy { (45...55).contains(RussianRecognition.words($0).count) })
        return turns
    }

    func testDictionaryScalingCanRevise() {
        let turns = Self.turns(containing: "7BLXZ")
        assertDictionaryScaling("canRevise", limit: 3.0) { vocabulary in
            {
                let canRevise = turns.filter { turn in
                    RussianRecognition.canRevise(original: turn, corroboration: turn, hypothesis: turn,
                                                 vocabulary: vocabulary, dictionaryCorroboration: turn)
                }
                XCTAssertTrue(canRevise.isEmpty)
            }
        }
    }

    func testDictionaryScalingSpokenVocabularyAndOrthography() {
        let services = Self.terms.filter { $0.hasSuffix("ium") }
        let turns = services.enumerated().map { index, service in
            let opening = index.isMultiple(of: 5) ? "На созвоне договорились, что" : "In the call we agreed that"
            return opening + " PostgreSQL and Grafana are ready for the next release. We will check the logs after " +
                "the daily call, send a quick update to the on call team, and use \(service) for the pilot before Wednesday if all smoke tests pass overnight."
        }
        XCTAssertEqual(turns.count, 20)
        XCTAssertTrue(turns.allSatisfy { (45...55).contains(RussianRecognition.words($0).count) })
        assertDictionaryScaling("spoken vocabulary and orthography", limit: 12.0) { vocabulary in
            let spoken = SpokenVocabulary(vocabulary)
            return {
                for turn in turns {
                    // With a glossary larger than the shortlist, verification
                    // calls apply and promptAssessment for every source turn.
                    let hint = spoken.verificationVocabulary(in: [turn], maxTerms: 1)
                    XCTAssertFalse(hint.isEmpty)
                    _ = TranscriptOrthography.glossaryRanges(in: turn, vocabulary: vocabulary,
                                                            range: NSRange(turn.startIndex..., in: turn))
                    _ = TranscriptOrthography.normalize(turn, vocabulary: vocabulary)
                }
                // Exercise the standalone entry points and the default
                // phonetic shortlist on representative inputs as well.
                let canonical = spoken.apply(to: turns[0])
                _ = spoken.promptAssessment(canonical: canonical)
                _ = spoken.verificationVocabulary(in: ["Проверили Твагисе"])
            }
        }
    }

    func testDictionaryScalingConsensusAndRepairs() {
        let pairs = zip(Self.turns(containing: "команда 2ГИС"), Self.turns(containing: "команда 2ГИС'а"))
        // Allow for slower Debug hosts even when the scaling ratio is stable.
        assertDictionaryScaling("consensus and repairs", limit: 10.0) { vocabulary in
            {
                for (index, pair) in pairs.enumerated() {
                    let (original, candidate) = pair
                    _ = RecognitionConsensus.resolveLocalDisagreements(original: original, corroboration: candidate,
                                                                      vocabulary: vocabulary)
                    _ = RecognitionConsensus.hasRepairableDisagreement(original: original, corroboration: candidate,
                                                                      vocabulary: vocabulary)
                    _ = RecognitionConsensus.revisedText(original: original, candidate: candidate,
                                                        corroboration: candidate, vocabulary: vocabulary)
                    if index == 0 {
                        // revisedText also runs this repair on every valid candidate.
                        _ = RussianRecognition.generalDictionaryRepair(original: original, candidate: candidate,
                                                                       hypothesis: candidate, vocabulary: vocabulary)
                    }
                    _ = RussianRecognition.revisedText(original: original, candidate: candidate, corroboration: candidate,
                                                      hypothesis: candidate, vocabulary: vocabulary, usesCyrillicHints: false,
                                                      dictionaryCorroboration: candidate)
                }
            }
        }
    }

    func testSegmentScalingRecognitionContext() {
        let vocabulary = "Контур, 2ГИС, Сбер, PostgreSQL, Kubernetes, Grafana"
        let spoken = SpokenVocabulary(vocabulary)
        let original = "В Конторе мы обсуждали этот проект сегодня."
        let candidate = "В Контуре мы обсуждали этот проект сегодня."
        let ordinaryTurns = ["Сегодня мы передали результаты проверки в общий отдел.",
                             "После созвона мы обновим список вопросов для команды.",
                             "К пятнице нужно собрать замечания по новой версии.",
                             "Мы работали с Контуром и сверяли данные вчера."]
        let segments = (0..<1_600).map { index in
            let start = Double(index) * 4.5
            let turn = index.isMultiple(of: 80) ? original : ordinaryTurns[index % ordinaryTurns.count]
            return TranscriptSegment(start: start, end: start + 4, speaker: "Участник \(index % 4 + 1)", text: turn)
        }
        assertScaling("recognition context", sizes: (400, 1_600), limit: 3.0) { count in
            let batch = Array(segments.prefix(count))
            return {
                let context = RecognitionContext(segments: batch)
                var revisions = 0
                for (index, segment) in batch.enumerated() {
                    _ = context.neighbors(around: segment)
                    // Retry planning and revision are needed only on a subset of turns.
                    guard index.isMultiple(of: 40) else { continue }
                    let evidence = segment.text == original ? candidate : segment.text
                    guard let retry = context.plan(for: segment, independent: evidence, vocabulary: vocabulary,
                                                   spokenVocabulary: spoken, normalizedAcoustic: evidence) else { continue }
                    let edited = RecognitionContext.revisedText(original: segment.text, candidate: evidence,
                                                               corroboration: evidence, retry: retry, vocabulary: vocabulary)
                    if segment.text == original && edited == candidate { revisions += 1 }
                }
                XCTAssertEqual(revisions, count / 80)
            }
        }
    }

    func testMultiComponentRussianDictionaryHotPathScaling() {
        let multiComponentTerms: [String] = [
            "Retail Rocket", "Mindbox", "SberAds", "Бронегис", "Геопэй",
            "Яндекс Маркет", "Контур Толк", "App Store", "2ГИС", "СберПрайм",
            "Google Play", "OpenAI API", "GitHub Actions", "Elastic Search", "Yandex Cloud",
            "SberCloud", "2ГИС Про", "Яндекс Карты", "Яндекс Еда", "Яндекс Метрика",
            "Яндекс Директ", "Тинькофф Бизнес", "Альфа Банк", "ВТБ Онлайн", "Озон Карта",
            "Авито Недвижимость", "Авито Работа", "МТС Линк", "СберБизнес", "СберМаркет",
            "VK Реклама", "VK Клипы", "Дзен Студия", "МойСклад Онлайн", "1С Бухгалтерия",
            "1С Предприятие", "Битрикс 24", "Амо ЦРМ", "Google Analytics", "Apple Watch",
            "Apple Pay", "Android Auto", "AirPods Pro", "MacBook Air", "MacBook Pro",
            "Qwen3-ASR", "Parakeet TDT", "GigaAM v3", "DataLens BI", "Power BI",
            "Superset BI", "Docker Compose", "Kubernetes Helm", "GitLab CI", "CI/CD",
            "B2B SaaS", "B2C App", "AI Assistant", "ML Pipeline", "LLM Agent"
        ]
        var allTerms = multiComponentTerms
        allTerms.append(contentsOf: Self.terms)
        var seenLower: Set<String> = []
        let dedupedTerms = allTerms.filter { seenLower.insert($0.lowercased()).inserted }
        let terms200 = Array(dedupedTerms.prefix(200))
        XCTAssertGreaterThanOrEqual(terms200.count, 180)
        XCTAssertGreaterThanOrEqual(terms200.filter { TermComponents.cached(term: $0).isMultiComponent }.count, 50)
        let vocabulary = terms200.joined(separator: ", ")

        let parakeetTemplates = [
            "Вчера команда подключила ритейло рокет и проверила выгрзку на основном стенде.",
            "После обеда коллеги открыли майбокс и сверили рассылку по новой базе.",
            "Сегодня утром отдел маркетинга запустил сберэдс для осенней кампании.",
            "На прошлой неделе партнёры обсудили бронигис и геопий на общей встрече.",
            "Мы передали отчёт из яндекс маркет в контур толк до вечера.",
            "Релиз мобильного клиента уже отправили на проверку в эпп стор.",
            "Команда 2ГИС обновила карточки заведений и подключила сберпрайм в регионе.",
            "Позже аналитики сверили события кликхауса и обновили дашборды в графане.",
            "Вчера мы приехали в навасибирск и сразу созвонились с отделом разработки.",
            "После выкладки сервиса мы добавили фалбык и проверили логи на сервере."
        ]
        let gigaTemplates = [
            "вчера команда подключила ритейл рокет и проверила выгрузку на основном стенде",
            "после обеда коллеги открыли майндбокс и сверили рассылку по новой базе",
            "сегодня утром отдел маркетинга запустил сбер эдс для осенней кампании",
            "на прошлой неделе партнеры обсудили бронегис и геопэй на общей встрече",
            "мы передали отчет из яндекс маркета в контур толк до вечера",
            "релиз мобильного клиента уже отправили на проверку в апп стор",
            "команда два гис обновила карточки заведений и подключила прайм в регионе",
            "позже аналитики сверили события clickhouse и обновили дашборды в grafana",
            "вчера мы приехали в новосибирск и сразу созвонились с отделом разработки",
            "после выкладки сервиса мы добавили фолбэк и проверили логи на сервере"
        ]

        var pairs: [(segment: TranscriptSegment, parakeet: String, giga: String)] = []
        pairs.reserveCapacity(40)
        for idx in 0..<40 {
            let p = parakeetTemplates[idx % parakeetTemplates.count]
            let g = gigaTemplates[idx % gigaTemplates.count]
            let start = Double(idx) * 6.0
            let seg = TranscriptSegment(start: start, end: start + 5.5, speaker: "Спикер \(idx % 3 + 1)", text: p)
            pairs.append((seg, p, g))
        }

        let spoken = SpokenVocabulary(vocabulary)
        let context = RecognitionContext(segments: pairs.map(\.segment))
        let elapsed = measureCPU {
            for pair in pairs {
                let canonical = spoken.apply(to: pair.giga)
                let assessment = spoken.promptAssessment(canonical: canonical)
                _ = spoken.hasUnresolvedNearMiss(in: pair.parakeet, acoustic: pair.giga)
                _ = spoken.verificationVocabulary(in: [pair.parakeet, pair.giga])
                _ = RussianRecognition.canRevise(
                    original: pair.parakeet,
                    corroboration: pair.giga,
                    hypothesis: assessment.text,
                    vocabulary: vocabulary,
                    dictionaryCorroboration: canonical
                )
                _ = RussianLexicon.suspiciousGarbledWords(in: pair.parakeet, vocabulary: vocabulary)
                _ = context.plan(
                    for: pair.segment,
                    independent: pair.giga,
                    vocabulary: vocabulary,
                    spokenVocabulary: spoken,
                    normalizedAcoustic: canonical
                )
            }
        }
        print(String(format: "Recognition scaling CPU (40 multi-component segments): %.2f ms (%.6f s)", elapsed * 1000.0, elapsed))
        XCTAssertLessThan(elapsed, 6.0, String(format: "Hot-path took %.3f s (>= 6.0 s)", elapsed))
    }

    func testDictionaryScalingSuggestionIndexAndLearnedHints() {
        let probes = ["Екома", "HRPP", "RD", "рps", "Опенроутером", "Билтадзе", "Якомовское", "Лунограф", "Сбером", "Геопэем", "2DIS", "Deep-C", "D-PC", "СТОР", "DAO"]
        assertDictionaryScaling("dictionary suggestion index and learned hints", limit: 4.0) { vocabulary in
            let extendedVocab = vocabulary + ", E-COM, HRBP, RND, RPS, OpenRouter, Белтадзе, 2ГИС, DeepSeek, DAU, СТО"
            let hints = ["E-COM": ["Якомовское", "Яковом"], "HRBP": ["HRPP", "HRP"], "RND": ["RD"]]
            let spoken = SpokenVocabulary(extendedVocab, learnedHints: hints)
            let index = TranscriptTerms.DictionarySuggestionIndex(vocabulary: extendedVocab, learnedHints: hints)
            let turns = Self.turns(containing: "Якомовское и HRPP с B200 и Б200")
            let segments = turns.enumerated().map { idx, text in
                TranscriptSegment(start: Double(idx * 5), end: Double(idx * 5 + 4), speaker: "А", text: text)
            }
            return {
                for probe in probes {
                    _ = index.bestMatch(for: probe)
                    _ = index.suggestions(for: probe)
                }
                for turn in turns {
                    _ = spoken.learnedHintHits(in: turn)
                    _ = spoken.verificationVocabulary(in: [turn], maxTerms: 12)
                }
                _ = TranscriptOrthography.unifyAlphanumericCodes(in: segments, vocabulary: extendedVocab)
            }
        }
    }

    private func assertDictionaryScaling(_ name: String, limit: Double, makeWork: (String) -> () -> Void) {
        XCTAssertEqual(Set(Self.terms).count, 200)
        assertScaling(name, sizes: (50, 200), limit: limit) { count in
            makeWork(Self.terms.prefix(count).joined(separator: ", "))
        }
    }

    private func assertScaling(_ name: String, sizes: (small: Int, large: Int), limit: Double,
                               makeWork: (Int) -> () -> Void) {
        let small = measureCPU(makeWork(sizes.small))
        let large = measureCPU(makeWork(sizes.large))
        // The floor protects against an unusually cheap small run. A 4x
        // linear workload grows about 4x, while a quadratic one grows 16x.
        let ratio = large / max(small, 0.001)
        let ratioLimit = 9.0
        let result = String(format: "%@: %d = %.6f s, %d = %.6f s, ratio = %.3fx (limits: %.2f s, %.1fx)",
                            name, sizes.small, small, sizes.large, large, ratio, limit, ratioLimit)
        print("Recognition scaling CPU: " + result)
        XCTAssertLessThan(large, limit, result)
        XCTAssertLessThanOrEqual(ratio, ratioLimit, result)
    }

    private func measureCPU(_ work: () -> Void) -> Double {
        work()
        let start = processCPUTime()
        work()
        return processCPUTime() - start
    }

    private func processCPUTime() -> Double {
        var usage = rusage()
        XCTAssertEqual(getrusage(RUSAGE_SELF, &usage), 0)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }
}
