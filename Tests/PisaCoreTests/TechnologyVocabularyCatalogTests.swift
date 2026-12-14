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

    func testManagementHRAndMarketingTermsNormalizeWithoutBreakingOrdinaryWords() {
        let management = "В си энд би, си эн би, си эм би, CNB и CnB пересмотрели эф ти и, эф тэ е, эл ти ай, эл тэ и и эль тэ и. Для эйч ар ди, эйч эр ди, эйч эр дэ, аш эр дэ и HR-D, а также эйч ар би пи, эйч эр би пи, эйч эр бэ пэ и HR-BP согласовали ворк лайф бэланс, work life balance и work‑life balance."
        XCTAssertEqual(vocabulary.apply(to: management),
                       "В C&B, C&B, C&B, C&B и C&B пересмотрели FTE, FTE, LTI, LTI и LTI. Для HRD, HRD, HRD, HRD и HRD, а также HRBP, HRBP, HRBP и HRBP согласовали work-life balance, work-life balance и work-life balance.")

        let leadershipAndMedia = "Обсудили эр эн дэ, RND, си и оу минус один, цео минус один, CEO‑1, си и о минус два, цео минус два и CEO‑2. В ритейл медиа и по ревенью шеар сверили эс эм эм, си эл ти ви, си эс ай, цэ эс и, си икс, эн эс эм, ю джи си, у тэ пэ, цэ а, дэ зэ о и эс дэ. Отдельно отметили PR."
        XCTAssertEqual(vocabulary.apply(to: leadershipAndMedia),
                       "Обсудили R&D, R&D, CEO-1, CEO-1, CEO-1, CEO-2, CEO-2 и CEO-2. В retail media и по revenue share сверили SMM, CLTV, CSI, CSI, CX, NSM, UGC, УТП, ЦА, ДЗО и СД. Отдельно отметили PR.")
        XCTAssertEqual(vocabulary.observedTerms(in: ["Отдельно отметили PR и PR'ом."], limit: 8), ["PR"])

        let ordinary = "Это чёрный пиар, пиаром здесь не помочь, и пиарщик подтвердил."
        XCTAssertEqual(vocabulary.apply(to: ordinary), ordinary)
        XCTAssertTrue(vocabulary.observedTerms(in: [ordinary], limit: 8).isEmpty)
    }

    func testFinanceProductAndAnalyticsTermsNormalizeCleanly() {
        let finance = "Отчётность по эм эс эф о, тарифы эр ка о, чеки о эф дэ, статус пэ а о и сценарии дейли бэнкинг, дэйли бэнкинг и дейли банкинг."
        XCTAssertEqual(vocabulary.apply(to: finance),
                       "Отчётность по МСФО, тарифы РКО, чеки ОФД, статус ПАО и сценарии daily banking, daily banking и daily banking.")
        XCTAssertEqual(vocabulary.observedTerms(in: ["Daily banking и дейли банкинг."], limit: 8), ["daily banking"])

        let product = "Прошли пи ди эл си, пэ дэ эл си, энд ту энд, end to end, end‑to‑end и end‐to‐end. Обновили ю ай ю икс, ю ай и ю икс и UI / UX, но оставили UI и UX по отдельности. Повысили си ар и цэ эр в эл ка и эль ка."
        XCTAssertEqual(vocabulary.apply(to: product),
                       "Прошли PDLC, PDLC, end-to-end, end-to-end, end-to-end и end-to-end. Обновили UI/UX, UI/UX и UI/UX, но оставили UI и UX по отдельности. Повысили CR и CR в ЛК и ЛК.")

        let ordinary = "Обычный счёт в банке и понятная схема без сокращений."
        XCTAssertEqual(vocabulary.apply(to: ordinary), ordinary)
        XCTAssertTrue(vocabulary.observedTerms(in: [ordinary], limit: 8).isEmpty)
    }

    func testPlatformsHardwareSecurityDataAndBusinessToolsNormalizeCleanly() {
        let platforms = "Открыли вебвью, Webview и webview, поправили вьюпорт и веб апи, вэб апи, веб эй пи ай, WebAPI и отдельный апи. Передали пи ди эф, пэ дэ эф, кью ар, ку ар и эс эм эс. Настроили вай фай, вайфай, Wi‑Fi, WiFi, блютуз, блютус, блютуф, джи пи эс, ю эс би, юэсби, эф пи эс, три дэ, 3 дэ, 3Д, айди, ай ди. Опубликовали в апп стор, андроид авто и карплей."
        XCTAssertEqual(vocabulary.apply(to: platforms),
                       "Открыли WebView, WebView и WebView, поправили viewport и Web API, Web API, Web API, Web API и отдельный API. Передали PDF, PDF, QR, QR и SMS. Настроили Wi-Fi, Wi-Fi, Wi-Fi, Wi-Fi, Bluetooth, Bluetooth, Bluetooth, GPS, USB, USB, FPS, 3D, 3D, 3D, ID, ID. Опубликовали в App Store, Android Auto и CarPlay.")

        let dataAndTools = "Подняли ви пи эн и вэ пэ эн. Настроили си ди пи, цэ дэ пэ, ди эс, дэ эс и си ви для дата сайенс, дэйта сайенс, дата гавернанс, дэйта гавернанс и рексис. В экселе, в аутлуке и в майндбоксе сверили отчёт для маккинзи."
        XCTAssertEqual(vocabulary.apply(to: dataAndTools),
                       "Подняли VPN и VPN. Настроили CDP, CDP, DS, DS и CV для data science, data science, data governance, data governance и RecSys. В Excel, в Outlook и в Mindbox сверили отчёт для McKinsey.")

        XCTAssertEqual(vocabulary.observedTerms(in: ["Отдел ИБ проверил ID'шник и ИБ'шника."], limit: 8), ["ИБ", "ID"])

        let ordinary = "Мой айдишник и андроид в руке. Пункты а и бэ, а также и, и потом дальше. Обычный пиар без контекста."
        XCTAssertEqual(vocabulary.apply(to: ordinary), ordinary)
        XCTAssertTrue(vocabulary.observedTerms(in: [ordinary], limit: 8).isEmpty)
    }

    func testCXBlocksCountingWordsWhilePreservingSpokenInitialism() {
        let counting = "Си икс тысяч, си икс миллионов, си икс минут, си икс процентов, си икс %, си икс клиентов, си икс человек, си икс штук, си икс раз, си икс рублей, си икс лет, си икс дней, си икс часов."
        XCTAssertEqual(vocabulary.apply(to: counting), counting)
        XCTAssertTrue(vocabulary.observedTerms(in: [counting], limit: 8).isEmpty)
        XCTAssertEqual(vocabulary.apply(to: "Сверили си икс и цэ икс в отчёте."), "Сверили CX и CX в отчёте.")
    }

    func testExcelVsXLSizeRangeContext() {
        XCTAssertEqual(
            vocabulary.apply(to: "Размеры XS, S, M, L, эксель, XXL и размер икс эль."),
            "Размеры XS, S, M, L, XL, XXL и размер XL."
        )
        XCTAssertEqual(
            vocabulary.apply(to: "Футболка размера эксель и уровня эксель."),
            "Футболка размера XL и уровня XL."
        )
        XCTAssertEqual(
            vocabulary.apply(to: "В таблице размера эксель сверили формулы и ячейки."),
            "В таблице размера Excel сверили формулы и ячейки."
        )
        XCTAssertEqual(
            vocabulary.apply(to: "В экселе, в аутлуке и в майндбоксе."),
            "В Excel, в Outlook и в Mindbox."
        )
    }

    func testWhatsAppConjunctionSlipAndCDPSpacedLatin() {
        let protected = "Если вотсап, что делать дальше? Если ватсап что пошло не так."
        XCTAssertEqual(vocabulary.apply(to: protected), protected)
        XCTAssertEqual(
            vocabulary.apply(to: "Если вотсап ответил, что готово, и если вотсап что-то прислал."),
            "Если WhatsApp ответил, что готово, и если WhatsApp что-то прислал."
        )
        XCTAssertEqual(vocabulary.apply(to: "Настроили C D P и Си Ди Пи."), "Настроили CDP и CDP.")
    }
}
