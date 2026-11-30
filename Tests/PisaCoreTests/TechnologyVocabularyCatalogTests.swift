import XCTest
@testable import PisaCore

final class TechnologyVocabularyCatalogTests: XCTestCase {
    private let vocabulary = TechnologyVocabulary(personalVocabulary: "")

    func testWhiteLabelIsOneTermAcrossSpokenAndWrittenForms() {
        let source = "Предлагаем вайт лейбл, white label и white‑label."
        XCTAssertEqual(vocabulary.apply(to: source), "Предлагаем white-label, white-label и white-label.")
        XCTAssertEqual(vocabulary.observedTerms(in: [source], limit: 8), ["white-label"])
    }

    func testHeadHunterUsesOneBrandSpellingAndPreservesCaseEnding() {
        let source = "Сервис хедхантер ответил. Обсудили Headhunter и нашли вакансию в хитхантере."
        XCTAssertEqual(vocabulary.apply(to: source), "Сервис HeadHunter ответил. Обсудили HeadHunter и нашли вакансию в HeadHunter.")
        XCTAssertEqual(vocabulary.observedTerms(in: [source], limit: 8), ["HeadHunter"])
    }

    func testCanvaSonyAndBIZoneProtectHomonymsAndRecognizeBrands() {
        let ordinary = "Общая канва встречи понятна. Спросили у Сони про бизона и ну банк."
        XCTAssertEqual(vocabulary.apply(to: ordinary), ordinary)
        XCTAssertTrue(vocabulary.observedTerms(in: [ordinary], limit: 8).isEmpty)

        let brands = "Сделали макет в сервисе канва, протестировали платформу сони и отчёт компании би зоун."
        let expected = "Сделали макет в сервисе Canva, протестировали платформу Sony и отчёт компании BI.ZONE."
        XCTAssertEqual(vocabulary.apply(to: brands), expected)
        XCTAssertEqual(vocabulary.observedTerms(in: [brands], limit: 8), ["Canva", "Sony", "BI.ZONE"])
    }

    func testProfessionalTermsCoverDevelopmentFinanceAndExecutiveMeetings() {
        let source = "Обсудили эл пэ эр, эф о тэ и эн дэ эс. Для отчётности по ай эф ар эс открыли дата рум. Решения согласует си сюит."
        XCTAssertEqual(vocabulary.observedTerms(in: [source], limit: 8),
                       ["ЛПР", "ФОТ", "НДС", "IFRS", "data room", "C-suite"])

        let ordinary = "Обсудили контрактное тестирование, кассовый разрыв, операционную прибыль, юнит экономику, тех долг, сиквел фильма и не кради время."
        XCTAssertEqual(vocabulary.apply(to: ordinary), ordinary)
        XCTAssertTrue(vocabulary.observedTerms(in: [ordinary], limit: 8).isEmpty)
    }

    func testModernStackRussianCallServicesAndContextualHomonyms() {
        let abbreviations = "Обсудили эл пэ эр, лпры, эф о тэ, тэ зэ, э дэ о, эн дэ эс, эс бэ пэ и вэ ка эс."
        XCTAssertEqual(vocabulary.apply(to: abbreviations),
                       "Обсудили ЛПР, ЛПР'ы, ФОТ, ТЗ, ЭДО, НДС, СБП и ВКС.")

        let contextual = "Изучили трудовой кодекс. Модель клод, агент в редакторе курсор, промпт в джемини, агент кодекс, пишем сервис на го и на языке раст, задачи в трекере линеар, заметки в базе знаний обсидиан, созвон в толке, чат в мессенджере пачка."
        XCTAssertEqual(vocabulary.apply(to: contextual),
                       "Изучили трудовой кодекс. Модель Claude, агент в редакторе Cursor, промпт в Gemini, агент Codex, пишем сервис на Go и на языке Rust, задачи в трекере Linear, заметки в базе знаний Obsidian, созвон в Толк, чат в мессенджере Пачка.")

        let ordinary = "Навёл курсор на кнопку. Сбили с толку на встрече. Лежит пачка бумаги. Go to the store. Крутая скала. Толк в этом есть. Телемост с Москвой. Пачка документов. На встрече вай клиенты не пришли."
        XCTAssertEqual(vocabulary.apply(to: ordinary), ordinary)
        XCTAssertTrue(vocabulary.observedTerms(in: [ordinary], limit: 8).isEmpty)

        let services = "Используем контур толк, яндекс телемост, салют джаз, альфа банк, вэ тэ бэ, вкусвилл, даталенс, YCLIENTS и записываемся в вай клиентсе."
        XCTAssertEqual(vocabulary.apply(to: services),
                       "Используем Контур.Толк, Яндекс Телемост, СалютДжаз, Альфа-Банк, ВТБ, ВкусВилл, DataLens, YClients и записываемся в YClients.")
    }

    func testBusinessToConsumerCanonicalSpellingUsesLatinLetters() {
        let source = "Сравнили Б2С, B2С и Б2C."
        let expected = "Сравнили B2C, B2C и B2C."
        XCTAssertEqual(vocabulary.apply(to: source), expected)
        XCTAssertEqual(TechnologyVocabulary(personalVocabulary: "B2C").apply(to: source), expected)
    }

    func testRecognizedProfessionalInitialismsUseTheirUsualLatinSpelling() {
        let source = "Сверили КПИ, кипиай, ки пи ай, KIPI, KiPI и оу кей ар на квартал. Посчитали эн пи эс и ЭБИТДА. Согласовали АПИ и эс ди кей для си ар эм. ПО и НДС обсудили в РФ."
        let expected = "Сверили KPI, KPI, KPI, KPI, KPI и OKR на квартал. Посчитали NPS и EBITDA. Согласовали API и SDK для CRM. ПО и НДС обсудили в РФ."
        XCTAssertEqual(vocabulary.apply(to: source), expected)
    }

    func testPlanningTermsAreRecognizedByTheSystemVocabulary() {
        let source = "Обсудили роудмап и челлендж на кью один, кью два, кью три и q4. Через первый квартал сверим результаты."
        XCTAssertEqual(vocabulary.apply(to: source),
                       "Обсудили roadmap и challenge на Q1, Q2, Q3 и Q4. Через первый квартал сверим результаты.")
        XCTAssertEqual(vocabulary.observedTerms(in: [source], limit: 8), ["roadmap", "challenge", "Q1", "Q2", "Q3", "Q4"])
    }

    func testOrdinaryWordsAndLiteralPathsArePreserved() {
        let source = "We hired a headhunter. Наняли хедхантера и встретились с хедхантером. Прочли Отелло. Обсудили НИР и ОКР. Изучили симптомы ОКР. В отчёте есть СРМ. Не меняем B2S, `white label` и https://otello.ru."
        XCTAssertEqual(vocabulary.apply(to: source), source)
        XCTAssertTrue(vocabulary.observedTerms(in: [source], limit: 8).isEmpty)
    }
}
