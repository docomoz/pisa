import XCTest
@testable import PisaCore

final class SpokenVocabularyTests: XCTestCase {
    func testMergingSpeakerNamesFiltersLabelsAndPreservesExplicitSpellings() {
        XCTAssertEqual(SpokenVocabulary.mergingSpeakerNames(vocabulary: "Термин", speakerNames: [
            "Анжела", "Алёна", "Илья Петров", "Я", "Собеседник 2", "Speaker 1", "М.", "123"
        ]), "Термин, Анжела, Алёна, Илья Петров")
        XCTAssertEqual(SpokenVocabulary.mergingSpeakerNames(vocabulary: "Артем, АЛЁНА", speakerNames: ["Артём", "Алёна"]), "Артем, АЛЁНА")
        XCTAssertEqual(SpokenVocabulary.mergingSpeakerNames(vocabulary: "", speakerNames: [
            "Да", "Ну", "Ок", "Окей", "Угу", "Ага", "Неизвестный", "unknown", "Ян"
        ]), "")
    }

    func testCyrillicNameRequiresUnpromptedSpeechAndAnAnchoredVerifierSpelling() throws {
        let dictionary = SpokenVocabulary("Бронегис, Геопэй")
        let source = "На следующей встрече обсудим бронегис и геопий. Проверим Бронегис в четверг."
        let primary = "На следующей встрече обсудим Бронеги с Эгиопой. Проверим Бронегис в четверг."
        let reading = try XCTUnwrap(dictionary.cyrillicNameReading(original: source, acoustic: source, primary: primary))
        XCTAssertEqual(reading.context, "Бронегис, Геопэй")
        XCTAssertEqual(reading.confirmedText("Обсудим Бронегис и Геопэй. Проверим Бронегис в четверг.", language: "Russian"),
            "На следующей встрече обсудим Бронегис и Геопэй. Проверим Бронегис в четверг.")
        XCTAssertNil(reading.confirmedText("Проверим Геопэй и обсудим Бронегис.", language: "Russian"))
        XCTAssertNil(reading.confirmedText(source, language: "Russian"))
        XCTAssertNil(reading.confirmedText(source.replacingOccurrences(of: "геопий", with: "Геопэй"), language: "Ukrainian"))
        XCTAssertNil(dictionary.cyrillicNameReading(original: source, acoustic: source, primary: primary.replacingOccurrences(of: "Эгиопой", with: "копию")))
        XCTAssertNil(dictionary.cyrillicNameReading(original: source, acoustic: source, primary: source))
        XCTAssertNil(dictionary.cyrillicNameReading(original: source, acoustic: source.replacingOccurrences(of: "геопий", with: "геологию"), primary: primary))
        XCTAssertNil(SpokenVocabulary("Геопэй, Геопой").cyrillicNameReading(original: source, acoustic: source, primary: primary))
        XCTAssertNil(SpokenVocabulary("Геопэй, Геопий").cyrillicNameReading(original: source, acoustic: source, primary: primary))
    }

    func testCyrillicNameRetainsInflectionsAndOrdinaryHomophones() throws {
        let source = "Мы утром обсудили новую версию Токстрома после запуска."
        let dictionary = SpokenVocabulary("Текстром")
        let reading = try XCTUnwrap(dictionary.cyrillicNameReading(original: source, acoustic: source,
            primary: source.replacingOccurrences(of: "Токстрома", with: "Такстрома")))
        let expected = source.replacingOccurrences(of: "Токстрома", with: "Текстрома")
        XCTAssertEqual(reading.confirmedText(expected, language: "Russian"), expected)
        XCTAssertNil(reading.confirmedText(expected.replacingOccurrences(of: "Текстрома", with: "Текстром"), language: "Russian"))
        let ordinary = "Мы видели как пеликан ловил рыбу."
        XCTAssertNil(SpokenVocabulary("Пелекан").cyrillicNameReading(original: ordinary, acoustic: ordinary, primary: ordinary))
        let literal = source.replacingOccurrences(of: "Токстрома", with: "«Токстрома»")
        XCTAssertNil(dictionary.cyrillicNameReading(original: literal, acoustic: source, primary: source))
    }

    func testQuarterNamesRequireMoreThanAFoldedSoundMatch() {
        let vocabulary = SpokenVocabulary("Q1, Q2")
        let question = "Can you tell me when I can leave?"
        XCTAssertEqual(vocabulary.apply(to: question), question)
        XCTAssertEqual(vocabulary.promptHypothesis(question), question)
        XCTAssertEqual(vocabulary.apply(to: "Планы на Q1, кью один и кью два."), "Планы на Q1, Q1 и Q2.")
    }

    func testTwoLetterInitialismsKeepDistinctVowelsInBothLanguages() {
        let vocabulary = SpokenVocabulary("ID")
        XCTAssertEqual(vocabulary.apply(to: "Юди"), "Юди")
        XCTAssertEqual(vocabulary.promptHypothesis("Юди"), "Юди")
        XCTAssertEqual(vocabulary.apply(to: "Проверь ID, айди и ай ди."), "Проверь ID, ID и ID.")
    }

    func testDictionaryInitialismsPreserveRussianWordsInTextAndRereadHints() {
        let vocabulary = SpokenVocabulary("ETA, NET")
        let text = "Это важно. Эта задача и эти сроки подходят. Эту задачу берём? Нет. Всё это — на этой неделе."
        XCTAssertEqual(vocabulary.apply(to: text), text)
        XCTAssertEqual(vocabulary.promptHypothesis(text), text)
        XCTAssertEqual(vocabulary.relevantTerms(in: [text]), "")
    }

    func testGlossaryDoesNotStripTheEndingOfAnOrdinaryRussianNoun() {
        let vocabulary = SpokenVocabulary("Product, Contact")
        let text = "О продукте и контакте. Продуктом пользуются."
        XCTAssertEqual(vocabulary.apply(to: text), text)
        XCTAssertEqual(vocabulary.promptHypothesis(text), text)
        XCTAssertEqual(vocabulary.apply(to: "Открыли Product и Contact."), "Открыли Product и Contact.")
    }

    func testETARetainsExplicitSpellingAndCompleteSpokenLetterNames() {
        let vocabulary = SpokenVocabulary("ETA")
        let text = "Уточни ETA рейса. Обнови и-ти-эй, и ти эй и итиэй."
        let expected = "Уточни ETA рейса. Обнови ETA, ETA и ETA."
        XCTAssertEqual(vocabulary.apply(to: text), expected)
        XCTAssertEqual(vocabulary.relevantTerms(in: ["Уточни и-ти-эй."]), "ETA")
    }

    func testMixedETAAndRTAKeepNearbyRussianDemonstratives() {
        let vocabulary = SpokenVocabulary("ETA, RTA")
        let spoken = "На этой схеме это ETA. Сравни и-ти-эй и RTA для этих рейсов, запиши эту разницу."
        let expected = "На этой схеме это ETA. Сравни ETA и RTA для этих рейсов, запиши эту разницу."

        XCTAssertEqual(vocabulary.apply(to: spoken), expected)
        XCTAssertEqual(vocabulary.promptHypothesis(spoken), expected)
        XCTAssertEqual(vocabulary.apply(to: expected), expected)
        XCTAssertEqual(vocabulary.relevantTerms(in: [spoken]), "ETA, RTA")
    }

    func testDictionaryInitialismsDoNotConsumeAdjacentRussianWords() {
        let vocabulary = SpokenVocabulary("ETA")
        let text = "Это её дело. Эту я и выбрал. Это ей уже знакомо."
        XCTAssertEqual(vocabulary.apply(to: text), text)
        XCTAssertEqual(vocabulary.relevantTerms(in: [text]), "")
    }

    func testShortCompanyNamesDoNotOverrideBackchannelsOrUnrelatedShortWords() {
        let names = SpokenVocabulary("Okko, Siri")
        for reply in ["Okay.", "Ака.", "Ага.", "Mm-hmm, mm-hmm. Okay.", "Okay, let's continue.", "Окей, обсудим."] {
            XCTAssertEqual(names.apply(to: reply), reply)
        }
        XCTAssertEqual(names.apply(to: "Смотрели в Окко. Открыли Okko."), "Смотрели в Okko. Открыли Okko.")
        XCTAssertEqual(SpokenVocabulary("Okay, Okko").apply(to: "Okay."), "Okay.")
    }

    func testBuiltInTechnologyTermsNormalizeWithEmptyUserVocabulary() {
        let vocabulary = SpokenVocabulary("")
        let text = "Для битуби-рынка обсудили пи ар ди, эй-пи-ай и эс дэ ка. Для би ту си — эм ви пи, оу кей ар и эн пи эс."
        XCTAssertEqual(vocabulary.apply(to: text), "Для B2B-рынка обсудили PRD, API и SDK. Для B2C — MVP, OKR и NPS.")
        XCTAssertEqual(vocabulary.apply(to: "В си эр эмке, с би ту би’шниками, к эл-эл-эмкам и на джи пи ти."),
                       "В CRM'ке, с B2B'шниками, к LLM'кам и на GPT.")
        XCTAssertEqual(vocabulary.apply(to: "С Б2Б, Б2Ц и би 2 би."), "С B2B, B2C и B2B.")
        XCTAssertEqual(vocabulary.apply(to: "Через постгрес, докер, кубернетес и граф ку эл."),
                       "Через Postgres, Docker, Kubernetes и GraphQL.")
        XCTAssertEqual(vocabulary.apply(to: "С апишкой и аи эм, про эл ти ви и эй би тест."),
                       "С API'шкой и IAM, про LTV и A/B-тест.")
    }

    func testBuiltInTechnologyTermsPreserveOrdinarySpeechAndLiterals() {
        let vocabulary = SpokenVocabulary("")
        let text = "Биты, панель, пчела и обычная докерская работа. Докер грузит контейнеры в порту. Джейсон не прислал файл. Котлин находится в заливе. Андроид посмотрел в телефон. Докер прочитал «Kubernetes». У клиента уже есть две ГИС. Pull the cord and go. It is a rest day. «битуби», `апи`, https://пример.рф/битуби, demo_битуби и супер-битуби."
        XCTAssertEqual(vocabulary.apply(to: text), text)
        XCTAssertEqual(vocabulary.apply(to: "Use GitHub, Docker, .NET, C++, REST and a pull request."),
                       "Use GitHub, Docker, .NET, C++, REST and a pull request.")
        XCTAssertEqual(vocabulary.relevantTerms(in: ["Сравнили ASP.NET, C++11 и CI/CD_internal."]), "")
    }

    func testJSONPronunciationUsesTheLocalMeaningOnEachOccurrence() {
        let vocabulary = SpokenVocabulary("")
        let source = "Джейсон предложил сохранить ответ в формате джейсон. Потом Джейсон прислал файл."
        XCTAssertEqual(vocabulary.apply(to: source),
                       "Джейсон предложил сохранить ответ в формате JSON. Потом Джейсон прислал файл.")
        XCTAssertEqual(vocabulary.relevantTerms(in: ["Распарсить джейсон."]), "JSON")
        for protected in ["Мы выбрали формат. Джейсон прислал файл.", "Обсудили формат «Джейсон».",
                          "Отчёт форматировал Джейсон."] {
            XCTAssertEqual(vocabulary.apply(to: protected), protected)
        }
    }

    func testBranchTargetBufferAndBusinessToBusinessKeepDistinctPronunciations() {
        let vocabulary = SpokenVocabulary("")
        let text = "Проверили би ти би, а для продаж — би ту би."
        XCTAssertEqual(vocabulary.apply(to: text), "Проверили би ти би, а для продаж — B2B.")
        XCTAssertEqual(vocabulary.relevantTerms(in: ["Проверили би ти би в процессоре."]), "")
        XCTAssertEqual(vocabulary.relevantTerms(in: ["Для продаж — би ту би."]), "B2B")
    }

    func testConfusableCyrillicNumericAcronymProvidesOnlyALocalRereadHint() throws {
        let vocabulary = SpokenVocabulary("")
        let text = "Мы делаем бит-бить продукт. Это сервис для бизнеса."
        let hint = try XCTUnwrap(vocabulary.technologyRereadHint(in: text))
        XCTAssertEqual(hint.term, "B2B")
        XCTAssertEqual(text[hint.range], "бит-бить")
        XCTAssertEqual(vocabulary.apply(to: text), text)
        XCTAssertNil(vocabulary.technologyRereadHint(in: "Это бетубипродукт для бизнеса."))
        XCTAssertNil(SpokenVocabulary("би ту би").technologyRereadHint(in: text))
        XCTAssertNil(SpokenVocabulary("Бит-бить").technologyRereadHint(in: text))
    }

    func testRereadHintRequiresBusinessContextWithoutWrittenOrPhoneticCompetitors() {
        let vocabulary = SpokenVocabulary("")
        for text in ["В бизнесе проверили BDB продукт.", "Компания делает BTB продукт.",
                     "Проверили би-ти-би продукт для бизнеса.", "Собрали бит-бить продукт для буфера переходов.",
                     "Мы будем бить биты. Это наш сервис для бизнеса.", "Это «бит-бить» продукт для бизнеса.",
                     "Сверили бит-бить продукт. Клиент произнёс «бизнес»."] {
            XCTAssertNil(vocabulary.technologyRereadHint(in: text), text)
        }
    }

    func testBuiltInCompanyPronunciationsRecognizeNamesWithEmptySettings() {
        let vocabulary = SpokenVocabulary("")
        XCTAssertEqual(vocabulary.apply(to: "Обсудили майкрософт, гугл, эппл и сейлс форс. Для тинькофф, наумен и позитив текнолоджиз подготовим план."),
                       "Обсудили Microsoft, Google, Apple и Salesforce. Для Тинькофф, Naumen и Positive Technologies подготовим план.")
        XCTAssertEqual(vocabulary.apply(to: "С компанией озон, сервисом зум и в компании точка обсудили поставку."),
                       "С компанией Ozon, сервисом Zoom и в компании Точка обсудили поставку.")
        XCTAssertEqual(SpokenVocabulary("Майкрософт").apply(to: "Обсудили майкрософт и гугл."), "Обсудили Майкрософт и Google.")
    }

    func testBuiltInCompanyPronunciationsKeepOrdinaryWordsAndQuotedNames() {
        let vocabulary = SpokenVocabulary("")
        let text = "Озон защищает от ультрафиолета. Мы поправили контур, увеличили зум и поставили точку. Название компании «Dropbox». My office is down the hall."
        XCTAssertEqual(vocabulary.apply(to: text), text)
        XCTAssertEqual(vocabulary.relevantTerms(in: ["Встречаемся с компанией зум, потом обсудим майкрософт."]), "Zoom, Microsoft")
        XCTAssertEqual(vocabulary.relevantTerms(in: ["Прочитал про «майкрософт» и контур фигуры."]), "")
    }

    func testBuiltInTechnologyTermsRespectCustomSpellingAndUseOnlyObservedHints() {
        let userVocabulary = SpokenVocabulary("Битуби, внутренний апи, b2c, 2СИНК")
        XCTAssertEqual(userVocabulary.apply(to: "Отложили битуби, внутренний апи и би ту си, сверили эн пи эс."),
                       "Отложили Битуби, внутренний апи и b2c, сверили NPS.")
        XCTAssertEqual(userVocabulary.apply(to: "Уточнили бэктуби, битуби'ом и апи."),
                       "Уточнили бэктуби, Битуби'ом и API.")
        XCTAssertEqual(userVocabulary.apply(to: "Для би ту би и би-ту-би'ом."), "Для би ту би и би-ту-би'ом.")
        XCTAssertEqual(userVocabulary.contextualVocabulary(in: ["Уточнили битуби, PRD и эн пи эс."]),
                       "Битуби, внутренний апи, b2c, 2СИНК, PRD, NPS")
        let empty = SpokenVocabulary("")
        XCTAssertEqual(empty.decodingVocabulary, "")
        XCTAssertEqual(empty.contextualVocabulary(in: ["Обычная реплика. It was a rest day. «API»."]), "")
        XCTAssertEqual(empty.relevantTerms(in: ["Сверили би ту би и NPS.", "Здесь ещё NPS и IAM."]), "B2B, NPS, IAM")
        XCTAssertEqual(empty.contextualVocabulary(in: ["B2B MVP PRD API SDK OKR NPS IAM SSO JWT Kubernetes"]).components(separatedBy: ", ").count, 8)
    }

    func testPhoneticAbbreviationFormsKeepObservedEndings() {
        let vocabulary = SpokenVocabulary("LLM, AI, API, GR")
        XCTAssertEqual(vocabulary.apply(to: "с элэлэмом, об AIем и к джиару"), "с LLM'ом, об AI'ем и к GR'у")
        XCTAssertEqual(vocabulary.apply(to: "LLM и AI"), "LLM и AI")
    }
    func testDecodingVocabularyAddsOnlyBoundedNumericAcronymForms() {
        let base = "Марина, 7АБВ, 7АБВ'а, CRM"
        let text = SpokenVocabulary(base).decodingVocabulary
        XCTAssertEqual(text, base + ", 7АБВ'ом, 7АБВ'е, 7АБВ'у")
        XCTAssertEqual(SpokenVocabulary("CRM, Марина, 21АБВ").decodingVocabulary, "CRM, Марина, 21АБВ")
        let many = "1АБВ, 2АБВ, 3АБВ, 4АБВ, 5АБВ"
        let output = SpokenVocabulary(many).decodingVocabulary
        let extra = String(output.dropFirst(many.count + 2)).components(separatedBy: ", ")
        XCTAssertEqual(extra.count, 16)
        XCTAssertFalse(extra.contains(where: { $0.hasPrefix("5АБВ") }))
        XCTAssertEqual(Set(extra).count, extra.count)
        XCTAssertEqual(SpokenVocabulary("7АБВ, 7АБВ’а, 7АБВ").decodingVocabulary,
            "7АБВ, 7АБВ’а, 7АБВ, 7АБВ'ом, 7АБВ'е, 7АБВ'у")
    }
    private let pronunciations = """
    clients K L AY1 AH0 N T S
    retail R IY1 T EY2 L
    media M IY1 D IY0 AH0
    sales S EY1 L Z
    force F AO1 R S
    cloud K L AW1 D
    gate G EY1 T
    """

    func testBaseAcronymsHandleSpokenLettersAndRussianEndings() {
        let vocabulary = SpokenVocabulary("PNL, B2C, CRM")
        XCTAssertEqual(vocabulary.apply(to: "Посчитаем пианельку и пенельку, затем пнлку."), "Посчитаем PNL'ку и PNL'ку, затем PNL'ку.")
        XCTAssertEqual(vocabulary.apply(to: "В пи эн эл и PNL'ке. Это би ту си-продукт и Bitusi продукт."), "В PNL и PNL'ке. Это B2C-продукт и B2C продукт.")
        XCTAssertEqual(vocabulary.apply(to: "Открой си ар эм."), "Открой CRM.")
    }

    func testDictionaryNamesUsePronunciationWithoutSavedInflections() {
        let vocabulary = SpokenVocabulary("YClients, Retail Media, sales-force, CloudGate", pronunciations: pronunciations)
        XCTAssertEqual(vocabulary.apply(to: "В айклаинсе и вай клиентс. Через iклаинса, iClience и IClyens."), "В YClients и YClients. Через YClients, YClients и YClients.")
        XCTAssertEqual(vocabulary.apply(to: "Ритейл медиа и ретейл медиа. Сейлс форс. Клауд гейт."), "Retail Media и Retail Media. sales-force. CloudGate.")
        XCTAssertEqual(vocabulary.apply(to: "Работаем сайклаинсом."), "Работаем с YClients.")
        XCTAssertEqual(vocabulary.apply(to: "С ним циклансом. Проверь циклон и циклится."), "С ним с YClients. Проверь циклон и циклится.")
        XCTAssertEqual(vocabulary.apply(to: "Я айклаинс проверю. Ритейл медиа я обсуждал."), "Я YClients проверю. Retail Media я обсуждал.")
    }

    func testUnrelatedWordsAndAmbiguousDictionaryEntriesArePreserved() {
        let vocabulary = SpokenVocabulary("YClients, PNL, B2C, Retail Media", pronunciations: pronunciations)
        let text = "Наши клиенты и два клиента. Панелька, панель, пенал. BFC, BBC и ABC. Велосипед, циклится, каналы."
        XCTAssertEqual(vocabulary.apply(to: text), text)
        XCTAssertEqual(SpokenVocabulary("").apply(to: "пианельку и айклаинса"), "пианельку и айклаинса")
        XCTAssertEqual(SpokenVocabulary("IClients, YClients", pronunciations: pronunciations).apply(to: "айклаинс"), "айклаинс")
    }

    func testPersonalNameIsNotFoldedIntoGlossaryHomophone() {
        let vocabulary = SpokenVocabulary("Wiki", pronunciations: "wiki W IH1 K IY0")
        for sentence in ["Я напишу Вике.", "К Вике Петровой.", "Книга Вики Петровой.",
                         "У Петровой Вики есть книга.", "ответ к вике петровой", "разговор с викой"] {
            XCTAssertEqual(vocabulary.apply(to: sentence), sentence)
        }
        XCTAssertEqual(vocabulary.apply(to: "Открой вики проекта."), "Открой Wiki проекта.")
        XCTAssertEqual(vocabulary.apply(to: "Обновили Wiki."), "Обновили Wiki.")
        XCTAssertEqual(SpokenVocabulary("Wiki, Вики", pronunciations: "wiki W IH1 K IY0")
            .apply(to: "У вики книга."), "У Вики книга.")
    }

    func testAmpersandInitialsRequireTheSpokenConjunction() {
        let vocabulary = SpokenVocabulary("C&B, R&D, SQL")
        XCTAssertEqual(vocabulary.apply(to: "Я оставил себе копию."), "Я оставил себе копию.")
        XCTAssertEqual(vocabulary.apply(to: "Это си эн би и ар энд ди."), "Это C&B и R&D.")
        XCTAssertEqual(vocabulary.apply(to: "Напиши в C&B. В R&D используют SQL."),
                       "Напиши в C&B. В R&D используют SQL.")
        XCTAssertEqual(vocabulary.apply(to: "Я искал книги."), "Я искал книги.")
        XCTAssertEqual(SpokenVocabulary("CNB, C&B").apply(to: "Си эн би и си энд би."), "CNB и C&B.")
    }

    func testPhoneticNearMissIsOnlyAnAudioHint() {
        let vocabulary = SpokenVocabulary("YClients, B2C", pronunciations: pronunciations)
        XCTAssertEqual(vocabulary.apply(to: "Мы работаем с Wirklience и BFC."), "Мы работаем с Wirklience и BFC.")
        XCTAssertEqual(vocabulary.promptHypothesis("Мы работаем с Wirklience и BFC."), "Мы работаем с YClients и BFC.")
        XCTAssertEqual(vocabulary.promptHypothesis("Мы работаем Сайклань."), "Мы работаем с YClients.")
        XCTAssertEqual(vocabulary.promptHypothesis("Мы обсуждаем погоду и обычные слова."), "Мы обсуждаем погоду и обычные слова.")
        XCTAssertEqual(vocabulary.promptHypothesis("Наши клиенты, clients и Clients."), "Наши клиенты, clients и Clients.")
        XCTAssertEqual(vocabulary.promptHypothesis("Передадим данные в Vie Clince."), "Передадим данные в YClients.")
    }

    func testExplicitCyrillicInitialismCanGuideAudioWithoutReplacingTranscript() {
        let vocabulary = SpokenVocabulary("ЦРТС")
        XCTAssertEqual(vocabulary.apply(to: "Поговорили с PRTS."), "Поговорили с PRTS.")
        XCTAssertEqual(vocabulary.promptHypothesis("Поговорили с PRTS."), "Поговорили с ЦРТС.")
        XCTAssertEqual(SpokenVocabulary("КРТС").promptHypothesis("Ответил KRTZ."), "Ответил КРТС.")
    }

    func testInitialismHintsRequireUniqueExplicitEvidence() {
        for dictionary in ["", "ЦРТС, PRTS", "ЦРТС, ПРТК"] {
            XCTAssertEqual(SpokenVocabulary(dictionary).promptHypothesis("Встреча PRTS."), "Встреча PRTS.")
        }
        XCTAssertEqual(SpokenVocabulary("ЦРТС, КРТС").promptHypothesis("Встреча CRTS."), "Встреча CRTS.")
        let vocabulary = SpokenVocabulary("ЦРТС")
        for text in ["Встреча prts.", "Встреча PARTS.", "Встреча BFC.", "Встреча ПРТС."] {
            XCTAssertEqual(vocabulary.promptHypothesis(text), text)
        }
    }

    func testFusedPrepositionAndExplicitNameCanGuideAudioWithInflection() {
        let vocabulary = SpokenVocabulary("Анжела")
        let text = "Обсудим Санджелой детали."
        XCTAssertEqual(vocabulary.apply(to: text), text)
        XCTAssertEqual(vocabulary.promptHypothesis(text), "Обсудим с Анжелой детали.")
        XCTAssertEqual(SpokenVocabulary("Марина").promptHypothesis("Обсудим Смаринойй детали."), "Обсудим с Мариной детали.")
    }

    func testNameHintsDoNotRewriteCompetingNamesOrOrdinaryWords() {
        for dictionary in ["", "Анжела, Анджела", "Анжела, Андела"] {
            XCTAssertEqual(SpokenVocabulary(dictionary).promptHypothesis("Обсудим Санджелой детали."), "Обсудим Санджелой детали.")
        }
        let vocabulary = SpokenVocabulary("Анжела")
        for text in ["Обсудим с Анджелой детали.", "Анджела ответила.", "Обсудим сандалии.", "Обсудим Сангрию."] {
            XCTAssertEqual(vocabulary.promptHypothesis(text), text)
        }
        XCTAssertEqual(SpokenVocabulary("Маша").promptHypothesis("Обсудим Смашей детали."), "Обсудим Смашей детали.")
    }

    func testCyrillicHintSignalDistinguishesNewHintsFromEnglishAndUnchangedText() {
        XCTAssertTrue(SpokenVocabulary("ЦРТС").hasCyrillicHints(in: "Поговорили с PRTS."))
        XCTAssertTrue(SpokenVocabulary("Анжела").hasCyrillicHints(in: "Обсудим Санджелой детали."))
        XCTAssertFalse(SpokenVocabulary("YClients", pronunciations: pronunciations).hasCyrillicHints(in: "Работаем с Wirklience."))
        XCTAssertFalse(SpokenVocabulary("ЦРТС, ПРТК").hasCyrillicHints(in: "Встреча PRTS."))
        XCTAssertFalse(SpokenVocabulary("").hasCyrillicHints(in: "PRTS и Санджелой."))
        XCTAssertFalse(SpokenVocabulary("ЦРТС, Анжела").hasCyrillicHints(in: "Обсудим с Анжелой и ЦРТС."))
    }

    func testFocusedNameHintUsesOnlyExactIndependentExplicitNamePhrase() {
        let vocabulary = SpokenVocabulary("Анжела, Марина")
        XCTAssertEqual(vocabulary.focusedNameHypothesis(original: "Обсудим Санджело детали.",
            corroboration: "Вообще завтра обсудим с Анжелой другие детали."), "с Анжелой")
        XCTAssertEqual(vocabulary.focusedNameHypothesis(original: "Обсудим с Мариной и Санджело.",
            corroboration: "Обсудим с Анжелой и с Мариной."), "с Анжелой")
    }

    func testFocusedNameHintRejectsAbsentVocabularyCompetingNamesAndPartialWords() {
        let vocabulary = SpokenVocabulary("Анжела")
        XCTAssertNil(vocabulary.focusedNameHypothesis(original: "Обсудим с анжелой детали.", corroboration: "Обсудим с Анжелой."))
        for raw in ["Обсудим с Анджелой.", "Обсудим без Анжелой.", "Обсудим с Анжелойтовой.", "Обсудим с. Анжелой."] {
            XCTAssertNil(vocabulary.focusedNameHypothesis(original: "Обсудим Санджело.", corroboration: raw))
        }
        XCTAssertNil(SpokenVocabulary("").focusedNameHypothesis(original: "Обсудим Санджело.", corroboration: "Обсудим с Анжелой."))
    }

    func testMissingRepeatedInitialismLetterIsOnlyAnExplicitAudioHint() {
        let vocabulary = SpokenVocabulary("АМПП")
        XCTAssertEqual(vocabulary.apply(to: "Встреча AMP."), "Встреча AMP.")
        XCTAssertEqual(vocabulary.promptHypothesis("Встреча AMP."), "Встреча АМПП.")
        XCTAssertTrue(vocabulary.hasCyrillicHints(in: "Встреча AMP."))
        XCTAssertEqual(SpokenVocabulary("ККРТ").promptHypothesis("Встреча KRT."), "Встреча ККРТ.")
    }

    func testRepeatedLetterHintDoesNotInferMissingDistinctLettersOrOverrideKnownAcronyms() {
        for dictionary in ["", "АМПП, AMP", "АМПП, ААМП", "АМПП, АМП"] {
            XCTAssertEqual(SpokenVocabulary(dictionary).promptHypothesis("Встреча AMP."), "Встреча AMP.")
        }
        XCTAssertEqual(SpokenVocabulary("АМПП").promptHypothesis("Встреча amp и АМП."), "Встреча amp и АМП.")
        XCTAssertEqual(SpokenVocabulary("АКМП").promptHypothesis("Встреча AMP."), "Встреча AMP.")
        XCTAssertEqual(SpokenVocabulary("Гавермент").apply(to: "Гаверман ответил."), "Гаверман ответил.")
    }

    func testExplicitInitialismHandlesContractedAdjacentLetterNames() {
        let vocabulary = SpokenVocabulary("GR")
        XCTAssertEqual(vocabulary.apply(to: "Вопрос к Джару. Джар может ответить. ДЖИАР ответил."), "Вопрос к GR'у. GR может ответить. GR ответил.")
        XCTAssertEqual(SpokenVocabulary("AGR").apply(to: "Вопрос к эйджару."), "Вопрос к AGR'у.")
        XCTAssertEqual(vocabulary.apply(to: "Жар, жару, пар и подарок."), "Жар, жару, пар и подарок.")
        XCTAssertEqual(SpokenVocabulary("").apply(to: "Вопрос к Джару."), "Вопрос к Джару.")
    }

    func testContractedInitialismPreservesExplicitCompetingNameAndItsEnding() {
        XCTAssertEqual(SpokenVocabulary("GR, Джар").apply(to: "Джар ответил. Вопрос к Джару."), "Джар ответил. Вопрос к Джару.")
    }

    func testMixedScriptNamesAndEnglishPronunciationsKeepTheirExistingPath() {
        XCTAssertEqual(SpokenVocabulary("Сбер2B").apply(to: "СберТуби"), "Сбер2B")
        let fuel = SpokenVocabulary("FuelUp", pronunciations: "fuel F Y UW1 AH0 L\nup AH1 P")
        XCTAssertEqual(fuel.apply(to: "Fuy Lap"), "FuelUp")
        XCTAssertEqual(fuel.apply(to: "Fullab"), "Fullab")
        XCTAssertEqual(fuel.promptHypothesis("Fullab"), "FuelUp")
        XCTAssertEqual(SpokenVocabulary("LinkedIn Premium, KPI, АЗС, Игнатов").apply(to: "Linked& Premium, KII, AZ, Игнатьовым"),
                       "Linked& Premium, KII, AZ, Игнатьовым")
    }

    func testRepeatedAcronymLettersAndExplicitCaseEndingsRemainDistinct() {
        let vocabulary = SpokenVocabulary("LLM, LMM, AI")
        XCTAssertEqual(vocabulary.apply(to: "ЛЛМки, ЛММки и ЛЛМами."), "LLM'ки, LMM'ки и LLM'ами.")
        XCTAssertEqual(vocabulary.apply(to: "С AIем, с AI'ем и с AI’ем."), "С AI'ем, с AI'ем и с AI'ем.")
        XCTAssertEqual(SpokenVocabulary("LLM").apply(to: "ЛМки и ЛММки."), "ЛМки и ЛММки.")
        XCTAssertEqual(SpokenVocabulary("LLM, ЛЛМ").apply(to: "ЛЛМки"), "ЛЛМ'ки")
        XCTAssertEqual(vocabulary.apply(to: "AIM, aim и аи."), "AIM, aim и аи.")
    }

    func testForeignTermsRetainExistingSplitAndInflectionSupportWithoutSemanticGuessing() {
        let vocabulary = SpokenVocabulary("API, GLM, ChatGPT, Delphi, Visual Basic", pronunciations: "delphi D EH1 L F AY0")
        XCTAssertEqual(vocabulary.apply(to: "по АПе, G L M и чат GPT"), "по API, GLM и ChatGPT")
        XCTAssertEqual(vocabulary.apply(to: "в Дельфе программировал"), "в Delphi программировал")
        XCTAssertEqual(vocabulary.apply(to: "вижу Басик"), "вижу Басик")
    }

    func testPromptOnlyMatchesAmpersandAndDeclinedForeignNearMisses() {
        let vocabulary = SpokenVocabulary("LinkedIn Premium, FuelUp", pronunciations: "linkedin L IH1 NG K T IH2 N\npremium P R IY1 M IY0 AH0 M\nfuel F Y UW1 AH0 L\nup AH1 P")
        XCTAssertEqual(vocabulary.apply(to: "Linked&Premium и Фуйлабом"), "Linked&Premium и Фуйлабом")
        XCTAssertEqual(vocabulary.promptHypothesis("Linked&Premium"), "LinkedIn Premium")
        XCTAssertEqual(vocabulary.promptHypothesis("Фуйлабом"), "FuelUp")
        XCTAssertEqual(vocabulary.promptHypothesis("https://example.com/Linked&Premium"), "https://example.com/Linked&Premium")
        XCTAssertEqual(vocabulary.promptHypothesis("`Linked&Premium`"), "`Linked&Premium`")
        XCTAssertEqual(SpokenVocabulary("FuelUp, Фуйлаб", pronunciations: "fuel F Y UW1 AH0 L\nup AH1 P").promptHypothesis("Фуйлабом"), "Фуйлабом")
        XCTAssertEqual(vocabulary.promptHypothesis("Я вижу обычные слова и AIM."), "Я вижу обычные слова и AIM.")
    }

    func testRelevantTermsReturnsOnlyObservedCanonicalTermsFromEitherDecoder() {
        let vocabulary = SpokenVocabulary("Анжела, Наташа, Дёгтева, FuelUp, AI, Кинопоиск, Неизвестный", pronunciations: "fuel F Y UW1 AH0 L\nup AH1 P")
        XCTAssertEqual(vocabulary.relevantTerms(in: ["Наташка кивнула.", "Наташа кивнула. С Анжелой говорили о Дегтевой и Fullab."]), "Анжела, Наташа, Дёгтева, FuelUp")
        XCTAssertEqual(vocabulary.relevantTerms(in: ["Суперкинопоиск и AIM."]), "")
        XCTAssertEqual(vocabulary.relevantTerms(in: []), "")
        XCTAssertEqual(vocabulary.relevantTerms(in: ["Наташа", "Наташа"]), "Наташа")
    }

    func testRelevantTermsCapsTheCanonicalShortlistAtEight() {
        let terms = (1...12).map { "Project\($0)" }
        let vocabulary = SpokenVocabulary(terms.joined(separator: ", "))
        XCTAssertEqual(vocabulary.relevantTerms(in: [terms.joined(separator: ", ")]), terms.prefix(8).joined(separator: ", "))
    }

    func testNumericAcronymNearMissIsAnInflectedPromptOnlyHint() {
        let vocabulary = SpokenVocabulary("2ГИС, 7АБВ")
        XCTAssertEqual(vocabulary.apply(to: "В Догисе и с СемиАБДом."), "В Догисе и с СемиАБДом.")
        XCTAssertEqual(vocabulary.promptHypothesis("В Догисе и с СемиАБДом."), "В 2ГИС'е и с 7АБВ'ом.")
        XCTAssertTrue(vocabulary.hasCyrillicHints(in: "В Догисе."))
        XCTAssertEqual(vocabulary.relevantTerms(in: ["В Догисе."]), "2ГИС")
    }

    func testNumericHintsRejectAmbiguityCompetingNamesAndWeakPronunciations() {
        for dictionary in ["", "2ГИС, Догисе"] {
            XCTAssertEqual(SpokenVocabulary(dictionary).promptHypothesis("В Догисе."), "В Догисе.")
        }
        XCTAssertEqual(SpokenVocabulary("7АБВ, 7АБГ").promptHypothesis("С СемиАБДом."), "С СемиАБДом.")
        let vocabulary = SpokenVocabulary("2ГИС")
        for text in ["Дагестан", "Доге", "Догисев", "Двусом", "Дугисон", "Двух Гисоном", "до Гисе", "на ГИСе"] {
            XCTAssertEqual(vocabulary.promptHypothesis(text), text)
        }
    }
    func testLiteralRangesStayUntouchedAcrossVocabularyNormalizationAndHints() {
        let vocabulary = SpokenVocabulary("фокус-группа, 2ГИС, YClients", pronunciations: pronunciations)
        let source = """
        фокус группа и два ГИСа, в двух ГИСе; айклаинс.
        «фокус группа и два ГИСа, айклаинс»; `фокус группа, айклаинс`.
        https://site.ru/фокусгруппа и фокусгруппа@example.ru
        ```
        фокус группа и айклаинс
        ```
        """
        let expected = """
        фокус-группа и 2ГИС'а, в 2ГИС'е; YClients.
        «фокус группа и два ГИСа, айклаинс»; `фокус группа, айклаинс`.
        https://site.ru/фокусгруппа и фокусгруппа@example.ru
        ```
        фокус группа и айклаинс
        ```
        """
        XCTAssertEqual(vocabulary.apply(to: source), expected)
        XCTAssertEqual(vocabulary.promptHypothesis(source), expected)
    }

    func testLiteralRangesDoNotProducePromptHints() {
        let vocabulary = SpokenVocabulary("2ГИС, YClients", pronunciations: pronunciations)
        let source = "«Догисе и Wirklience»; `Догисе`; https://example.com/Догисе. В Догисе и Wirklience."
        let expected = "«Догисе и Wirklience»; `Догисе`; https://example.com/Догисе. В 2ГИС'е и YClients."
        XCTAssertEqual(vocabulary.promptHypothesis(source), expected)
        XCTAssertFalse(vocabulary.hasCyrillicHints(in: "«Догисе» и `Догисе`"))
        XCTAssertTrue(vocabulary.hasCyrillicHints(in: source))
    }

    func testRepeatedSourceStemsKeepEndingsAndDictionaryAmbiguity() {
        let source = "В айклаинсе и айклаинса. ЛЛМки, ЛММки и ЛЛМами. AIM, aim и аи."
        let vocabulary = SpokenVocabulary("YClients, LLM, LMM, AI", pronunciations: pronunciations)
        let expected = "В YClients и YClients. LLM'ки, LMM'ки и LLM'ами. AIM, aim и аи."
        XCTAssertEqual(vocabulary.apply(to: source), expected)
        XCTAssertEqual(SpokenVocabulary("IClients, YClients", pronunciations: pronunciations)
            .apply(to: "айклаинс и айклаинс"), "айклаинс и айклаинс")
        XCTAssertEqual(vocabulary.apply(to: source), expected)
        XCTAssertEqual(SpokenVocabulary("").apply(to: "айклаинсе и айклаинса"), "айклаинсе и айклаинса")
    }

    func testSourceSoundCacheDistinguishesCanonicalUnicodeSpellings() {
        let vocabulary = SpokenVocabulary("Castor")
        XCTAssertEqual(vocabulary.apply(to: "Kastor и Kastor"), "Castor и Kastor")
        XCTAssertEqual(vocabulary.apply(to: "Kastor и Kastor"), "Kastor и Castor")
    }

    func testLatinBrandsOutputInvariantBaseAcrossAllRussianCases() {
        let vocabulary = SpokenVocabulary("Okta, Kibana, Jira, Kafka, Figma, Grafana, ClickHouse, Confluence, Kubernetes, Docker, GitHub, Slack, Telegram, Notion")
        XCTAssertEqual(vocabulary.apply(to: "Завели задачу в джире и забрали события из кафки."),
                       "Завели задачу в Jira и забрали события из Kafka.")
        XCTAssertEqual(vocabulary.apply(to: "Забрали события из кавки и проверили топик."),
                       "Забрали события из Kafka и проверили топик.")
        let withWiki = SpokenVocabulary("Wiki, Redis, Docker")
        XCTAssertEqual(withWiki.apply(to: "Обновили документацию в вики перед релизом."),
                       "Обновили документацию в Wiki перед релизом.")
        XCTAssertEqual(withWiki.apply(to: "Я напишу Вике про редис в салате."),
                       "Я напишу Вике про редис в салате.")
        XCTAssertEqual(vocabulary.apply(to: "Посмотрели макеты с фигмой и метрики в графане."),
                       "Посмотрели макеты с Figma и метрики в Grafana.")
        XCTAssertEqual(vocabulary.apply(to: "Отправили логи в кликхаусе, описали в конфлюенсе и выкатили в кубернетесе."),
                       "Отправили логи в ClickHouse, описали в Confluence и выкатили в Kubernetes.")
        XCTAssertEqual(vocabulary.apply(to: "Открыли пул в гитхабе, написали в слэке, телеграме и ноушене."),
                       "Открыли пул в GitHub, написали в Slack, Telegram и Notion.")
        XCTAssertEqual(vocabulary.apply(to: "Настроили авторизацию в окте и дашборды в кибане."),
                       "Настроили авторизацию в Okta и дашборды в Kibana.")
        XCTAssertEqual(vocabulary.apply(to: "Запустили сервис в докере и проверили кластер."),
                       "Запустили сервис в Docker и проверили кластер.")
        XCTAssertEqual(vocabulary.apply(to: "Сбросили кэш в редисе перед релизом."),
                       "Сбросили кэш в Redis перед релизом.")
        let abbrevs = SpokenVocabulary("API, LLM, 2ГИС")
        XCTAssertEqual(abbrevs.apply(to: "Интегрировали с APIшкой, собрали LLMки и сверили с 2ГИСом."),
                       "Интегрировали с API'шкой, собрали LLM'ки и сверили с 2ГИС'ом.")
    }

    func testExplicitCyrillicDictionaryOverridesLatinAndKeepsJoinedDeclension() {
        let vocabulary = SpokenVocabulary("Джира, Кафка, Кликхаус, Сбер, Контур.Толк, дизайн-система, код-ревью")
        XCTAssertEqual(vocabulary.apply(to: "Посмотрели задачу в джире, события из кафки, таблицу в кликхаусе и интеграцию со сбером."),
                       "Посмотрели задачу в Джире, события из Кафки, таблицу в Кликхаусе и интеграцию со Сбером.")
        XCTAssertEqual(vocabulary.apply(to: "Созвонились в контур толке, обсудили дизайн систему и код ревью."),
                       "Созвонились в Контур.Толке, обсудили дизайн-систему и код-ревью.")
    }

    func testHomonymsColloquialShorteningsAndDenominalDerivativesStayUntouched() {
        let vocabulary = SpokenVocabulary("Jira, Kafka, Figma, Wiki, Miro, Meta, Docker, HeadHunter, Kubernetes, Postgres, ЖД",
                                          pronunciations: "wiki W IH1 K IY0")
        let protected = [
            "Плавает в жире и масле.",
            "Я напишу Вике и зайду к Вике Петровой.",
            "Мы живём в мире и согласии с миром.",
            "Находимся в мете и обсуждаем метку.",
            "Мы наняли докера в порту и наняли хедхантера.",
            "Добавили свежий редис в салат.",
            "Выкатили в кубере, постгря держит нагрузку.",
            "Это кафковский топик, фигмовский компонент, нужно докеризовать сервис.",
            "Мы с трепетом ждем и ждём новостей от РЖД."
        ]
        for sentence in protected {
            XCTAssertEqual(vocabulary.apply(to: sentence), sentence, sentence)
        }
    }

    func testRussianITLoanwordPronunciationsNormalizeFromUserGlossary() {
        let vocabulary = SpokenVocabulary("Router, Cache, Header, Query, Merge, Stage, Agile")
        XCTAssertEqual(vocabulary.apply(to: "Обновили роутер, сбросили кеш и поправили хедер."),
                       "Обновили Router, сбросили Cache и поправили Header.")
        XCTAssertEqual(vocabulary.apply(to: "Оптимизировали квери, сделали мердж на стейдж по аджайл."),
                       "Оптимизировали Query, сделали Merge на Stage по Agile.")
    }

    func testGigaHotwordsGeneratesSafeCyrillicPhrasesAndExcludesCommonWords() {
        let vocabulary = SpokenVocabulary("ClickHouse, PNL, 2ГИС, Бронегис, панель, пенал, клиенты")
        let hotwords = vocabulary.gigaHotwords()
        XCTAssertTrue(hotwords.contains("бронегис"))
        XCTAssertTrue(hotwords.contains("два гис"))
        XCTAssertTrue(hotwords.contains("пи эн эл"))
        XCTAssertFalse(hotwords.contains("панель"))
        XCTAssertFalse(hotwords.contains("пенал"))
        XCTAssertFalse(hotwords.contains("клиенты"))
    }

    func testVerificationVocabularyKeepsSmallGlossariesAndNearMissesInLargeGlossaries() {
        let small = SpokenVocabulary("Бронегис, Геопэй")
        XCTAssertEqual(small.verificationVocabulary(in: ["На следующей встрече обсудим Бронеги с Эгиопой."]), "Бронегис, Геопэй")
        let extra = (1...30).map { "Термин\($0)" } + ["Бронегис", "Геопэй"]
        let large = SpokenVocabulary(extra.joined(separator: ", "))
        let shortlisted = large.verificationVocabulary(in: ["На следующей встрече обсудим Бронеги с Эгиопой.", "На следующей встрече обсудим бронегис и гиопей."])
        XCTAssertTrue(shortlisted.contains("Бронегис"), shortlisted)
        XCTAssertTrue(shortlisted.contains("Геопэй"), shortlisted)
        XCTAssertLessThan(shortlisted.split(separator: ",").count, 10)
    }

    func testVerificationVocabularyShortlistsMultiWordNearMissesInLargeGlossaries() {
        let extra = (1...30).map { "Термин\($0)" } + ["AI Journey", "Travel Hub", "DM Tower"]
        let large = SpokenVocabulary(extra.joined(separator: ", "))
        let shortlisted = large.verificationVocabulary(in: [
            "Сходили на эй ай джорни и заглянули в трэвел хаб рядом с ди эм тауэр."
        ])
        XCTAssertTrue(shortlisted.contains("AI Journey"), shortlisted)
        XCTAssertTrue(shortlisted.contains("Travel Hub"), shortlisted)
        XCTAssertTrue(shortlisted.contains("DM Tower"), shortlisted)
        XCTAssertLessThan(shortlisted.split(separator: ",").count, 10)
    }

    func testShortAndVocativePersonalNamesStayProtectedAgainstPersonalGlossaryHomophones() {
        let teamPronunciations = "team T IY1 M\nmax M AE1 K S\ndash D AE1 SH\nden D EH1 N\nrom R AA1 M\ndim D IH1 M\nsam S AE1 M"
        for vocab in [
            SpokenVocabulary("Team, Max, Dash, Den, Rom, Dim, Pash, Len, Slav, Kir, Yur, Kost, Sam", pronunciations: teamPronunciations),
            SpokenVocabulary("Team, Max, Dash, Den, Rom, Dim, Pash, Len, Slav, Kir, Yur, Kost, Sam")
        ] {
            let protected = [
                "Да, Тем, посмотри на график.",
                "Да, Тём, посмотри на график.",
                "Тём, ты здесь?",
                "Да, Тим, посмотри на график.",
                "Тим, ты здесь?",
                "Привет, Тим!",
                "Привет Тим, как дела?",
                "Мы вчера обсудили это с Тимом и Тёмой.",
                "Потом ответил Тим.",
                "Тем более, с тем что мы уже договорились.",
                "Он сам всё проверил.",
                "Да, Макс, согласен.",
                "Макс, расшарь экран.",
                "Нет, Даш, подожди секунду.",
                "Даш, скинь ссылку.",
                "Слушай, Паш, подскажи пожалуйста.",
                "Спасибо, Паш!",
                "Окей, Ден, принято.",
                "Хорошо, Ром.",
                "Ага, Дим, вижу.",
                "Ладно, Лен, договорились.",
                "Да, Слав, поехали.",
                "Подожди, Кост, проверю.",
                "Привет, Кир!",
                "Спасибо, Юр!"
            ]
            for sentence in protected {
                XCTAssertEqual(vocab.apply(to: sentence), sentence, sentence)
            }
            // Genuine technical / lowercase / explicit Latin usages still normalize.
            XCTAssertEqual(vocab.apply(to: "Обновили Team и Max."), "Обновили Team и Max.")
            XCTAssertEqual(vocab.apply(to: "Зашли в Team."), "Зашли в Team.")
            XCTAssertEqual(vocab.apply(to: "Интеграция для Макс готова."), "Интеграция для Max готова.")
            XCTAssertEqual(vocab.apply(to: "Собрали дашборд под Даш."), "Собрали дашборд под Dash.")
        }
        let teamWithCmu = SpokenVocabulary("Team", pronunciations: "team T IY1 M")
        XCTAssertEqual(teamWithCmu.apply(to: "Собрали тим для релиза."), "Собрали Team для релиза.")
        XCTAssertEqual(teamWithCmu.apply(to: "Настроили вебхук к Тим вчера."), "Настроили вебхук к Team вчера.")
        XCTAssertEqual(teamWithCmu.apply(to: "Да, Тем, всё верно."), "Да, Тем, всё верно.")
        XCTAssertEqual(teamWithCmu.apply(to: "Да, Тим, всё верно."), "Да, Тим, всё верно.")

        // Built-in contextual homonym Wiki also respects direct personal address even near IT cues.
        let wiki = SpokenVocabulary("Wiki", pronunciations: "wiki W IH1 K IY0")
        XCTAssertEqual(wiki.apply(to: "Да, Вики, скинь ссылку на проект."), "Да, Вики, скинь ссылку на проект.")
        XCTAssertEqual(wiki.apply(to: "Вики, проверь страницу документации."), "Вики, проверь страницу документации.")
        XCTAssertEqual(wiki.apply(to: "Открой вики проекта."), "Открой Wiki проекта.")
        XCTAssertEqual(wiki.apply(to: "Обновили документацию в вики перед релизом."), "Обновили документацию в Wiki перед релизом.")
    }

    func testMultiWordSpokenCyrillicInitialismsNormalizeToDictionaryInitialismsAndPreserveStandaloneTV() {
        let cltv = SpokenVocabulary("CLTV, LTV")
        XCTAssertEqual(cltv.apply(to: "Есть некая Сил ТВ клиента."), "Есть некая CLTV клиента.")
        XCTAssertEqual(cltv.apply(to: "Есть некая Си Эл ТВ клиента."), "Есть некая CLTV клиента.")
        XCTAssertEqual(cltv.apply(to: "Есть некая си эл тв клиента."), "Есть некая CLTV клиента.")
        XCTAssertEqual(cltv.apply(to: "Смотрим Эл ТВ клиента."), "Смотрим LTV клиента.")
        XCTAssertEqual(cltv.apply(to: "Смотрим эл тв клиента."), "Смотрим LTV клиента.")
        XCTAssertEqual(cltv.apply(to: "Есть некая сиэлтиви клиента."), "Есть некая CLTV клиента.")
        XCTAssertEqual(SpokenVocabulary("LTV").apply(to: "связано сэлтиви клиента"), "связано с LTV клиента")

        // Negative controls: ordinary word + ТВ, standalone ТВ, metric abbreviations, and explicit ТВ.
        XCTAssertEqual(cltv.apply(to: "канал Сила ТВ купил права"), "канал Сила ТВ купил права")
        XCTAssertEqual(SpokenVocabulary("TV, CLTV").apply(to: "смотрим ТВ вечером"), "смотрим ТВ вечером")
        XCTAssertEqual(cltv.apply(to: "отступ 15 мм и 20 см"), "отступ 15 мм и 20 см")
        XCTAssertEqual(SpokenVocabulary("CLTV, ТВ").apply(to: "Есть некая Сил ТВ клиента."), "Есть некая Сил ТВ клиента.")
    }

    func testArticulatoryMatchingNormalizesWildberriesAndYClientsWithoutFalsePositives() {
        let wildberries = SpokenVocabulary("Wildberries")
        XCTAssertEqual(wildberries.apply(to: "Заказали на Валвельс, в Валвельсе, через Валберис и у Валбериса."),
                       "Заказали на Wildberries, в Wildberries, через Wildberries и у Wildberries.")
        XCTAssertEqual(SpokenVocabulary("").apply(to: "Заказали через Валберис."), "Заказали через Wildberries.")
        XCTAssertEqual(SpokenVocabulary("Гавермент").apply(to: "Гаверман ответил."), "Гаверман ответил.")
        XCTAssertEqual(SpokenVocabulary("Visual Basic").apply(to: "вижу Басик"), "вижу Басик")
        XCTAssertEqual(SpokenVocabulary("Product, Contact").apply(to: "О продукте и контакте."), "О продукте и контакте.")

        for vocab in [SpokenVocabulary("YClients"), SpokenVocabulary("Yclients")] {
            let expected = vocab.apply(to: "YClients") == "Yclients" ? "Yclients" : "YClients"
            XCTAssertEqual(vocab.apply(to: "Подключили White Lions вчера."), "Подключили \(expected) вчера.")
            XCTAssertEqual(vocab.apply(to: "Подключили вайт лайнс вчера."), "Подключили \(expected) вчера.")
            XCTAssertEqual(vocab.apply(to: "Подключили iCLIANS вчера."), "Подключили \(expected) вчера.")
            XCTAssertEqual(vocab.apply(to: "They saw white lions"), "They saw white lions")
            XCTAssertEqual(vocab.apply(to: "We saw white lions in Africa."), "We saw white lions in Africa.")
        }
        XCTAssertEqual(SpokenVocabulary("").apply(to: "Подключили вайт лайнс вчера."), "Подключили YClients вчера.")
        XCTAssertEqual(SpokenVocabulary("").apply(to: "They saw white lions"), "They saw white lions")
    }

    func testSberAdsDevoicingAndLeadsProtection() {
        let sberAds = SpokenVocabulary("SberAds")
        XCTAssertEqual(sberAds.apply(to: "Запустили Сберец, сберец, Сберац и Сбер эдс."),
                       "Запустили SberAds, SberAds, SberAds и SberAds.")
        XCTAssertEqual(SpokenVocabulary("Leads").apply(to: "для физических лиц"), "для физических лиц")
    }

    func testLatinInitialismsExpandSpokenCyrillicVariantsAndLeadingConsonantSpans() {
        let cdp = SpokenVocabulary("CDP")
        XCTAssertEqual(cdp.apply(to: "С Дп внедрили С ДП. СДП, ЦДП, эс дэ пэ и цэ дэ пэ."),
                       "CDP внедрили CDP. CDP, CDP, CDP и CDP.")
        XCTAssertEqual(cdp.apply(to: "работаем с ДП и с др и с другом"), "работаем с ДП и с др и с другом")
        XCTAssertEqual(cdp.apply(to: "С ДП согласовали детали"), "С ДП согласовали детали")

        XCTAssertEqual(SpokenVocabulary("CRM, VPN, SDK").apply(to: "СРМ, ЦРМ, В Пн и С Дк."),
                       "CRM, CRM, VPN и SDK.")
    }

    func testNumericAcronymNearMissesAndNonInflectableTwoGisAliases() {
        let twoGis = SpokenVocabulary("2GIS")
        XCTAssertEqual(twoGis.apply(to: "2GC, 2GC'а, 2 ГЕС'а, 2 ГЕСа, 2 ГИС'а и ту джи си."),
                       "2GIS, 2GIS'а, 2GIS'а, 2GIS'а, 2GIS'а и 2GIS.")
        XCTAssertEqual(twoGis.apply(to: "VAGIS, в VAGIS'е и в вагисе."), "2GIS, в 2GIS'е и в 2GIS'е.")
        XCTAssertEqual(twoGis.apply(to: "Открыли два гид и 2 гидро."), "Открыли 2GIS и 2GIS.")
        XCTAssertEqual(SpokenVocabulary("2ГИС").apply(to: "два гид, 2 гидро и 2 ГЕС'а."),
                       "2ГИС, 2ГИС и 2ГИС'а.")
        for untouched in ["2G, 2Gе, 5G и 3ГИС", "2 ги данных", "два гида", "2 гидростанции"] {
            XCTAssertEqual(twoGis.apply(to: untouched), untouched, untouched)
        }
        XCTAssertEqual(twoGis.promptHypothesis("2GC и 2GS'е"), "2GIS и 2GIS'е")
        XCTAssertEqual(SpokenVocabulary("7АБВ, 7АБГ").promptHypothesis("С СемиАБДом."), "С СемиАБДом.")
    }

    func testCyrillicVowelDropAndAkanjeForRareDictionaryTerms() {
        let sber = SpokenVocabulary("Сбер")
        XCTAssertEqual(sber.apply(to: "Сбр, сбр, в Сбре, со Сбром, у Сбра."),
                       "Сбер, Сбер, в Сбере, со Сбером, у Сбера.")
        for untouched in ["СБР", "сбор", "тыс", "сбр."] {
            XCTAssertEqual(sber.apply(to: untouched), untouched, untouched)
        }

        let maptech = SpokenVocabulary("Маптех")
        XCTAssertEqual(maptech.apply(to: "Моптех, в Моптехе, у Моптеха, с Моптехом."),
                       "Маптех, в Маптехе, у Маптеха, с Маптехом.")
        XCTAssertEqual(SpokenVocabulary("Марина, Спутник").apply(to: "Марена и Спутнек"), "Марена и Спутнек")
        XCTAssertEqual(SpokenVocabulary("Пелекан").apply(to: "пеликан"), "пеликан")
        XCTAssertEqual(maptech.apply(to: "«Моптех»"), "«Моптех»")
    }

    func testTwoGisTwoGsAndDualScriptNormalization() {
        XCTAssertEqual(SpokenVocabulary("2GIS").apply(to: "2GS, в 2GS'е, 2 gs и 2Gс."),
                       "2GIS, в 2GIS'е, 2GIS и 2GIS.")
        XCTAssertEqual(SpokenVocabulary("2ГИС").apply(to: "2GS, в 2GS'е и 2GC."),
                       "2ГИС, в 2ГИС'е и 2ГИС.")
        XCTAssertEqual(SpokenVocabulary("2GIS, 2ГИС").apply(to: "2GS, 2GC'а и 2 ГС."),
                       "2GIS, 2GIS'а и 2ГИС.")
        XCTAssertEqual(SpokenVocabulary("2GIS, 2ГИС").apply(to: "Сравнили ту гис."),
                       "Сравнили ту гис.")
        XCTAssertEqual(SpokenVocabulary("2ГИС, 2GIS").apply(to: "2GS, 2GC'а, 2ГС, 2Gс и 2гs."),
                       "2GIS, 2GIS'а, 2ГИС, 2ГИС и 2ГИС.")
        XCTAssertEqual(SpokenVocabulary("2GIS, 2ГИС").apply(to: "2ГИС и 2GIS, с 2ГИС'ом и 2GIS'ом."),
                       "2ГИС и 2GIS, с 2ГИС'ом и 2GIS'ом.")
        XCTAssertEqual(SpokenVocabulary("2GIS, 2GS").apply(to: "2GS, в 2GS'е и 2GC."),
                       "2GS, в 2GS'е и 2GIS.")
        XCTAssertEqual(SpokenVocabulary("").apply(to: "2GS, в 2GS'е, 2G, 2Gе, 5G и 3ГИС."),
                       "2GS, в 2GS'е, 2G, 2Gе, 5G и 3ГИС.")
        XCTAssertEqual(SpokenVocabulary("2GIS, 2ГИС").apply(to: "2G, 2Gе, 5G, 3ГИС"),
                       "2G, 2Gе, 5G, 3ГИС")
    }

    func testVerificationVocabularyRetainsShortAcronymsAlnumAndRanksCloserMatches() throws {
        let extra = (1...30).map { "Термин\($0)" } + ["2GIS", "API", "Альфа-Банк", "Битрикс24", "Контур.Толк"]
        let large = SpokenVocabulary(extra.joined(separator: ", "))
        let shortlisted = large.verificationVocabulary(in: [
            "В 2GS обсудили эй пи ай и апи, перевели в Альфабанк, завели в Битрикс 24 и созвонились в Контур Толк."
        ], maxTerms: 24)
        for expected in ["2GIS", "API", "Альфа-Банк", "Битрикс24", "Контур.Толк"] {
            XCTAssertTrue(shortlisted.contains(expected), "\(expected) missing in: \(shortlisted)")
        }

        let dist2Terms = ["Баломир", "Валомир", "Галомир", "Даломир", "Жаломир",
                          "Заломир", "Каломир", "Лаломир", "Маломир", "Наломир",
                          "Паломир", "Раломир", "Саломир", "Таломир", "Фаломир",
                          "Халомир", "Цаломир", "Чаломир", "Шаломир", "Щаломир",
                          "Беломир", "Веломир"]
        let dist2Text = ["Банопир", "Ванопир", "Ганопир", "Данопир", "Жанопир",
                         "Занопир", "Канопир", "Ланопир", "Манопир", "Нанопир",
                         "Панопир", "Ранопир", "Санопир", "Танопир", "Фанопир",
                         "Ханопир", "Цанопир", "Чанопир", "Шанопир", "Щанопир",
                         "Бенопир", "Венопир"]
        let dist1Terms = ["Бронемир", "Кронемир", "Тронемир", "Дронемир", "Пронемир"]
        let dist1Text = ["Бронепир", "Кронепир", "Тронепир", "Дронепир", "Пронепир"]
        let rankedVocab = SpokenVocabulary((dist2Terms + dist1Terms + ["Запасной1", "Запасной2", "Запасной3", "Запасной4"]).joined(separator: ", "))
        let rankedList = rankedVocab.verificationVocabulary(in: [(dist2Text + dist1Text).joined(separator: " ")], maxTerms: 24)
            .components(separatedBy: ", ")
        XCTAssertEqual(rankedList.count, 24)
        for term in dist1Terms {
            XCTAssertTrue(rankedList.contains(term), "\(term) missing in \(rankedList)")
        }
        let firstDist2Index = try XCTUnwrap(rankedList.firstIndex(where: { dist2Terms.contains($0) }))
        let lastDist1Index = try XCTUnwrap(rankedList.lastIndex(where: { dist1Terms.contains($0) }))
        XCTAssertLessThan(lastDist1Index, firstDist2Index)
    }

    func testPromptHypothesisCatchesCyrillicCustomTermGarblesAndPreservesNegativeControls() {
        let vocab = SpokenVocabulary("Бронегис, Геопэй")
        let garbled = "Бронегиз, Пронегис, Бронгис, Броне гиз, Геобэй, Геопэей и Гео пей."
        XCTAssertEqual(vocab.apply(to: garbled), garbled)
        XCTAssertEqual(vocab.promptHypothesis("Бронегиз, Пронегис, Бронгис и Броне гиз."),
                       "Бронегис, Бронегис, Бронегис и Бронегис.")
        XCTAssertEqual(vocab.promptHypothesis("Геобэй, Геопэей и Гео пей."),
                       "Геопэй, Геопэй и Геопэй.")
        XCTAssertEqual(vocab.promptHypothesis("В Броне гиза и с Бронегизом."),
                       "В Бронегиса и с Бронегисом.")
        XCTAssertTrue(vocab.hasCyrillicHints(in: "Проверим Броне гиз."))

        XCTAssertEqual(SpokenVocabulary("Бронегис, Бронигис").promptHypothesis("Бронгис"), "Бронгис")

        let guarded = SpokenVocabulary("2ГИС, Бронегис, Пелекан, Марина, Спутник, Сбер")
        for untouched in ["Дагестан", "Доге", "Догисев", "Двусом", "Дугисон", "Двух Гисоном",
                          "до Гисе", "на ГИСе", "Марена и Спутнек", "пеликан", "СБР", "сбор", "тыс",
                          "«Бронегиз»", "`Броне гис`", "https://example.com/Бронегиз"] {
            XCTAssertEqual(guarded.promptHypothesis(untouched), untouched, untouched)
        }
        XCTAssertEqual(SpokenVocabulary("7АБВ, 7АБГ").promptHypothesis("С СемиАБДом."), "С СемиАБДом.")
    }

    func testYandexCaseFormsAndHyphensDoNotExpandToYandexGoOrLeakIntoAssessmentAndHints() {
        let vocabularies = [
            "Яндекс, Яндекс Еда, Яндекс Go",
            "Яндекс Go",
            "Яндекс Go, Яндекс Еда, Яндекс",
            ((1...30).map { "Термин\($0)" } + ["Яндекс", "Яндекс Еда", "Яндекс Go"]).joined(separator: ", "),
            ((1...30).map { "Термин\($0)" } + ["Яндекс Go"]).joined(separator: ", ")
        ]
        let negativePhrases = [
            "у Яндекса",
            "по-Яндексу",
            "по\u{2010}Яндексу",
            "по\u{2011}Яндексу",
            "из Яндекса",
            "внутри Яндекса",
            "внутри Яндекс",
            "с Яндексом"
        ]

        for raw in vocabularies {
            let vocab = SpokenVocabulary(raw)
            let isLarge = raw.components(separatedBy: ", ").count > 24
            for phrase in negativePhrases {
                let sentence = "Мы вчера уточнили \(phrase) детали встречи."
                XCTAssertEqual(vocab.apply(to: sentence), sentence, "\(raw) :: \(phrase)")
                let assessment = vocab.promptAssessment(canonical: sentence)
                XCTAssertEqual(assessment.text, sentence, "\(raw) :: \(phrase)")
                XCTAssertTrue(assessment.cyrillicSites.isEmpty, "\(raw) :: \(phrase)")
                if isLarge {
                    let hints = vocab.verificationVocabulary(in: [sentence])
                    let hintTerms = Set(hints.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
                    XCTAssertFalse(hintTerms.contains("Яндекс Go"), "\(raw) :: \(phrase) :: \(hints)")
                    XCTAssertFalse(hintTerms.contains("Яндекс Еда"), "\(raw) :: \(phrase) :: \(hints)")
                }
            }

            XCTAssertEqual(vocab.apply(to: "Заказали у Яндекс гоу доставку."), "Заказали у Яндекс Go доставку.", raw)
            XCTAssertEqual(vocab.apply(to: "Пришло из яндекс го уведомление."), "Пришло из Яндекс Go уведомление.", raw)
            XCTAssertEqual(vocab.apply(to: "Открыли яндексгоу на телефоне."), "Открыли Яндекс Go на телефоне.", raw)
            if isLarge {
                let hints = vocab.verificationVocabulary(in: ["Заказали у Яндекс гоу доставку."])
                let hintTerms = Set(hints.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
                XCTAssertTrue(hintTerms.contains("Яндекс Go"), "\(raw) :: \(hints)")
            }
        }
    }

    func testVerificationVocabularyBlocksPrefixAndRankingBypassesInLargeGlossaries() {
        let extra = (1...30).map { "Термин\($0)" } + [
            "Тест А", "Сбер ID", "cloud.ru", "Яндекс", "Яндекс Еда", "Яндекс Go"
        ]
        let large = SpokenVocabulary(extra.joined(separator: ", "))

        func hintSet(for text: String) -> Set<String> {
            Set(large.verificationVocabulary(in: [text]).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        }

        XCTAssertFalse(hintSet(for: "Проверяем результаты теста сегодня.").contains("Тест А"))
        XCTAssertFalse(hintSet(for: "Обсудили условия со Сбером вчера.").contains("Сбер ID"))
        XCTAssertFalse(hintSet(for: "Перенесли сервис с Клаудом вечером.").contains("cloud.ru"))
        let yandexHints = hintSet(for: "Уточнили у Яндекса сроки ответа.")
        XCTAssertFalse(yandexHints.contains("Яндекс Go"))
        XCTAssertFalse(yandexHints.contains("Яндекс Еда"))

        let small = SpokenVocabulary("Тест А, Сбер ID, cloud.ru")
        let smallHints = Set(small.verificationVocabulary(in: ["Проверяем результаты теста со Сбером."])
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        XCTAssertTrue(smallHints.contains("Тест А"))
        XCTAssertTrue(smallHints.contains("Сбер ID"))
        XCTAssertTrue(smallHints.contains("cloud.ru"))
    }

    func testDirectKeyMatchVowelStemKeysAndComponentBoundariesPreserveRussianAndDistinctTerms() {
        let valueVocab = SpokenVocabulary("value")
        for russian in ["Я валю дерево.", "Она вела встречу.", "У вала стоял дом."] {
            XCTAssertEqual(valueVocab.apply(to: russian), russian, russian)
        }

        let aiVocab = SpokenVocabulary("SwiftUI, Mistral AI, OpenAI")
        for untouched in [
            "Сделали экран на Свифте.",
            "Изучили основу Свифта.",
            "Проверили ответ Мистрали.",
            "Запустили тест в Мистрале.",
            "Проверили лимиты опена.",
            "Нашли настройку в опене."
        ] {
            XCTAssertEqual(aiVocab.apply(to: untouched), untouched, untouched)
        }
        XCTAssertEqual(aiVocab.apply(to: "Сделали экран на Свифт ю ай."), "Сделали экран на SwiftUI.")
        XCTAssertEqual(aiVocab.apply(to: "Подключили Мистраль эй ай."), "Подключили Mistral AI.")

        let sberIdVocab = SpokenVocabulary("Сбер ID")
        for untouched in ["Работали со Сберами.", "Договорились со Сбером.", "Видели проекты Сберов."] {
            XCTAssertEqual(sberIdVocab.apply(to: untouched), untouched, untouched)
        }
        XCTAssertEqual(sberIdVocab.apply(to: "Вошли через Сбер айди."), "Вошли через Сбер ID.")

        let gitlabVocab = SpokenVocabulary("GitLab")
        XCTAssertEqual(gitlabVocab.apply(to: "Лежит в Гитхабе."), "Лежит в GitHub.")
        XCTAssertEqual(gitlabVocab.apply(to: "Интеграция с Гитхабом."), "Интеграция с GitHub.")
        let githubVocab = SpokenVocabulary("GitHub")
        XCTAssertEqual(githubVocab.apply(to: "Работаем с Гитлабом."), "Работаем с GitLab.")

        // Positive controls across vowelStemKeys, CMU, hyphens, and articulatory matching.
        XCTAssertEqual(SpokenVocabulary("Klarna").apply(to: "Оплатили в кларне."), "Оплатили в Klarna.")
        XCTAssertEqual(SpokenVocabulary("Delphi").apply(to: "Писали код в Дельфе."), "Писали код в Delphi.")
        XCTAssertEqual(SpokenVocabulary("Okta").apply(to: "Авторизовались в окте."), "Авторизовались в Okta.")
        XCTAssertEqual(SpokenVocabulary("Jira").apply(to: "Завели задачу в джире."), "Завели задачу в Jira.")
        XCTAssertEqual(SpokenVocabulary("Team", pronunciations: "team T IY1 M").apply(to: "Собрали тим для релиза."),
                       "Собрали Team для релиза.")
        XCTAssertEqual(SpokenVocabulary("").apply(to: "Запустили би ту си-продукт."), "Запустили B2C-продукт.")
        XCTAssertEqual(SpokenVocabulary("ETA").apply(to: "Уточнили и-ти-эй."), "Уточнили ETA.")
        XCTAssertEqual(SpokenVocabulary("Wildberries").apply(to: "Заказали на Валвельс."), "Заказали на Wildberries.")
        XCTAssertEqual(SpokenVocabulary("YClients").apply(to: "Подключили White Lions."), "Подключили YClients.")
        XCTAssertEqual(SpokenVocabulary("SberAds").apply(to: "Запустили Сберец и Сбер эдс."), "Запустили SberAds и SberAds.")
        XCTAssertEqual(SpokenVocabulary("AI Journey").apply(to: "Поехали на эй ай джорни."), "Поехали на AI Journey.")
        XCTAssertEqual(SpokenVocabulary("Битрикс24").apply(to: "Завели в Битрикс 24 и Битрикс двадцать четыре."),
                       "Завели в Битрикс24 и Битрикс24.")
    }

    func testSplitCyrillicFunctionWordCompoundEnglishAndMixedTokensWithNegativeControls() {
        let cyrVocab = SpokenVocabulary("Бронегис, Геопэй")
        XCTAssertEqual(
            cyrVocab.apply(to: "На следующей встрече обсудим Бронеги с Эгиопой. Проверим бронегис в четверг."),
            "На следующей встрече обсудим Бронегис Эгиопой. Проверим Бронегис в четверг."
        )
        for untouched in ["Поговорили с братом вчера.", "Увидимся в четверг утром.", "Передали к Ивану позже.", "Работали с Бронегисом давно."] {
            XCTAssertEqual(cyrVocab.apply(to: untouched), untouched, untouched)
        }

        let mindbox = SpokenVocabulary("Mindbox")
        XCTAssertEqual(mindbox.apply(to: "Подключили майbox и майндбокс для рассылок."), "Подключили Mindbox и Mindbox для рассылок.")
        XCTAssertEqual(mindbox.apply(to: "В мае box закрыли."), "В мае box закрыли.")

        let retailVocab = SpokenVocabulary("Retail Rocket")
        XCTAssertEqual(retailVocab.apply(to: "Мы вчера подключили ритейло руки и помыли руки."),
                       "Мы вчера подключили ритейло руки и помыли руки.")
        XCTAssertTrue(SpokenVocabulary.articulatoryKeyDistance("рEтEлAрAкE", "рEтEлрAкAт") <= 2.0)

        let largeTerms = (1...30).map { "Термин\($0)" } + ["Бронегис", "Геопэй", "Mindbox", "Retail Rocket"]
        let large = SpokenVocabulary(largeTerms.joined(separator: ", "))
        let hints = Set(
            large.verificationVocabulary(in: ["Обсудим Бронеги с Эгиопой и ритейло руки через майbox."])
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
        )
        XCTAssertTrue(hints.contains("Бронегис"), "\(hints)")
        XCTAssertTrue(hints.contains("Геопэй"), "\(hints)")
        XCTAssertTrue(hints.contains("Mindbox"), "\(hints)")
        XCTAssertTrue(hints.contains("Retail Rocket"), "\(hints)")
    }

    func testEntrenchedRussianNounsAndRoleHomophonesStayProtectedFromSingleLatinTerms() {
        let vocab = SpokenVocabulary(
            "Product, Contact, Service, Model, Plan, Team",
            pronunciations: "product P R AA1 D AH0 K T\ncontact K AA1 N T AE2 K T\nservice S ER1 V AH0 S\nmodel M AA1 D AH0 L\nplan P L AE1 N\nteam T IY1 M"
        )
        let protected = "Обсудили продукт и наш продакт сказал про продакта, контакт, сервис, модель и план. Продукт готов."
        XCTAssertEqual(vocab.apply(to: protected), protected)
        XCTAssertEqual(vocab.promptHypothesis(protected), protected)
        XCTAssertEqual(vocab.relevantTerms(in: [protected]), "")

        XCTAssertEqual(vocab.apply(to: "Открыли Product и Contact, собрали тим для релиза."),
                       "Открыли Product и Contact, собрали Team для релиза.")
    }

    func testCXRejectsSingleCyrillicTokensAndCountingFollowers() {
        let cx = SpokenVocabulary("CX")
        let protected = "Сикс, секс, шесть, шести, си икс тысяч, си икс клиентов, си икс минут, си икс процентов."
        XCTAssertEqual(cx.apply(to: protected), protected)
        XCTAssertEqual(cx.promptHypothesis(protected), protected)
        XCTAssertEqual(cx.relevantTerms(in: [protected]), "")
        XCTAssertEqual(cx.apply(to: "Внедрили си икс и цэ икс."), "Внедрили CX и CX.")
    }

    func testStandaloneDigitsAndEnglishSixNeverTurnIntoCXOrOtherTerms() {
        let vocab = SpokenVocabulary("CX, Zero, Xero, Seven, Four, Five, FAR, 2ГИС, 3D")
        let protectedCases = [
            "Полосенко хочет 6 окладов, мы согласны на 2-3.",
            "Я просыпаюсь в 6 утра и еду на работу.",
            "Ну, пусть хоть 6, хоть 5, хоть 1.",
            "Для меня там 8 или 6, 4 из 6, штук 5, наверное, 6 будет.",
            "Условно, там 6 тем и 6 общественный транспорт.",
            "Yeah, 6.",
            "Yeah, six.",
            "Sex and six.",
            "Цифры: 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 42.",
        ]
        for text in protectedCases {
            XCTAssertEqual(vocab.apply(to: text), text, text)
            XCTAssertEqual(vocab.promptHypothesis(text), text, text)
            XCTAssertEqual(vocab.relevantTerms(in: [text]), "", text)
        }
        // Real CX and multi-word numeric acronyms keep working.
        XCTAssertEqual(vocab.apply(to: "Улучшаем пользовательский CX и внедряем си икс."), "Улучшаем пользовательский CX и внедряем CX.")
        XCTAssertEqual(vocab.apply(to: "Обсудили сиэкс и 2 гис в 3 дэ."), "Обсудили CX и 2ГИС в 3D.")

        // Large vocabulary verification shortlist must not inject CX for "6" or "six".
        let fillerTerms = (1...30).map { "Термин\($0)" }
        let largeVocab = SpokenVocabulary((["CX"] + fillerTerms).joined(separator: ", "))
        let digitShortlist = largeVocab.verificationVocabulary(in: ["Полосенко хочет 6 окладов.", "Yeah, six."], maxTerms: 16)
        XCTAssertFalse(digitShortlist.contains("CX"), digitShortlist)
        let spokenShortlist = largeVocab.verificationVocabulary(in: ["Обсудили си икс вчера."], maxTerms: 16)
        XCTAssertTrue(spokenShortlist.contains("CX"), spokenShortlist)
    }

    func testLoanwordsFollowUpClickOutFinModelStayProtectedAgainstGlossaryTerms() {
        let vocab = SpokenVocabulary(
            "FuelUp, ClickHouse, Фид-модели",
            pronunciations: "fuel F Y UW1 AH0 L\nup AH1 P\nclick K L IH1 K\nhouse HH AW1 S"
        )
        let protected = "Пришлю фоллоу-ап, фоллоу ап, фолоуап и кликаут по финмодели."
        XCTAssertEqual(vocab.apply(to: protected), protected)
        XCTAssertEqual(vocab.promptHypothesis(protected), protected)
        XCTAssertEqual(vocab.relevantTerms(in: [protected]), "")

        XCTAssertEqual(vocab.apply(to: "Проверили Fuy Lap и подключили кликхаус."),
                       "Проверили FuelUp и подключили ClickHouse.")
        XCTAssertEqual(vocab.promptHypothesis("Fullab и Фуйлабом"), "FuelUp и FuelUp")
    }

    func testExtendedTwoGisDistortionsAndPrepositionalLocative() {
        let twoGis = SpokenVocabulary("2ГИС")
        XCTAssertEqual(
            twoGis.apply(to: "2G-сё, 2G-се, вдвагиз, вдвагис, над вагистой, в два геса, в два гесая, 2 гист, 2 гидс, 2 гриз, в 2ГИС'и, на 2ГИСи."),
            "2ГИС'е, 2ГИС'е, в 2ГИС, в 2ГИС, на 2ГИС'е, в 2ГИС'е, в 2ГИС'е, 2ГИС, 2ГИС, 2ГИС, в 2ГИС'е, на 2ГИС'е."
        )
        XCTAssertEqual(
            SpokenVocabulary("2GIS").apply(to: "2G-сё и 2G-се, вдвагис и над вагистой."),
            "2GIS'е и 2GIS'е, в 2GIS и на 2GIS'е."
        )
        for untouched in ["2G, 2Gе, 5G, 3ГИС", "2 ги данных", "два гида", "2 гидростанции"] {
            XCTAssertEqual(twoGis.apply(to: untouched), untouched, untouched)
        }
    }

    func testCDPThreeTokenVariantsAndLeadingPrepositionsBeforeMultiComponentBrands() {
        let cdp = SpokenVocabulary("CDP")
        XCTAssertEqual(cdp.apply(to: "Внедрили С Д Пи, Си Ди Пи и C D P."), "Внедрили CDP, CDP и CDP.")
        XCTAssertEqual(cdp.apply(to: "работаем с ДП и с др и с другом"), "работаем с ДП и с др и с другом")
        XCTAssertEqual(cdp.apply(to: "С ДП согласовали детали"), "С ДП согласовали детали")

        let cyrBrands = SpokenVocabulary("М.Видео, РокетДата")
        XCTAssertEqual(
            cyrBrands.apply(to: "Зашли под им видео, в им видео, на им видео и для им видео. Поехали по уроке даты и работали срокет даты."),
            "Зашли под М.Видео, в М.Видео, на М.Видео и для М.Видео. Поехали по РокетДате и работали с РокетДатой."
        )
        for untouched in ["Сроки, даты уточнили.", "Указали сроки и даты.", "Указали сроки даты отгрузки.", "Согласовали сроки даты."] {
            XCTAssertEqual(cyrBrands.apply(to: untouched), untouched, untouched)
        }
        XCTAssertEqual(cyrBrands.promptHypothesis("Работали сроки даты."), "Работали с РокетДатой.")

        let altBrands = SpokenVocabulary("МВидео, RocketData")
        XCTAssertEqual(
            altBrands.apply(to: "Заказали под им видео и по уроке даты, работали срокет даты."),
            "Заказали под МВидео и по RocketData, работали с RocketData."
        )
        XCTAssertEqual(altBrands.apply(to: "Согласовали сроки даты отгрузки."), "Согласовали сроки даты отгрузки.")
        XCTAssertEqual(altBrands.promptHypothesis("Работали сроки даты."), "Работали с RocketData.")
        XCTAssertEqual(SpokenVocabulary("Mindbox").apply(to: "В мае box закрыли."), "В мае box закрыли.")
    }

    func testGluedHyphenAndCombiningPrefixInputsDoNotCrashAndPreserveValidHyphens() {
        let vocabulary = SpokenVocabulary("2ГИС, Яндекс, B2B, тест")
        for sample in ["\u{0600}test", "\u{0600}привет", "!\u{FF9E}", " \u{FF9E}", "-\u{FF9E}", "-\u{FF9E}test"] {
            for input in [sample, NSMutableString(string: sample) as String] {
                XCTAssertEqual(vocabulary.apply(to: input), sample)
                let assessment = vocabulary.promptAssessment(canonical: input)
                XCTAssertEqual(assessment.text, sample)
                XCTAssertTrue(assessment.cyrillicSites.isEmpty)
            }
        }
        XCTAssertEqual(SpokenVocabulary("Яндекс").apply(to: "Уточнили по-Яндексу."), "Уточнили по-Яндексу.")
        XCTAssertEqual(SpokenVocabulary("B2B").apply(to: "Для битуби-рынка и супер-битуби."), "Для B2B-рынка и супер-битуби.")
    }

    func testNFDCyrillicWordsStayWholeInApply() {
        let vocabulary = SpokenVocabulary("Лка, ОД")
        XCTAssertEqual(vocabulary.apply(to: "е\u{0308}лка и и\u{0306}од и и\u{0306}."), "е\u{0308}лка и и\u{0306}од и и\u{0306}.")
        XCTAssertEqual(SpokenVocabulary("2ГИС").apply(to: "е\u{0308}лка, и\u{0306}, два гиса"), "е\u{0308}лка, и\u{0306}, 2ГИС'а")
    }

    func testCyrillicNameSentenceBoundaryAccountsForEmojiAndNFDCharacters() throws {
        let dictionary = SpokenVocabulary("Бронегис, Геопэй")
        let source = "Вчера 😊 е\u{0308}лка обсудим геопий. Проверим Бронегис в четверг."
        let primary = "Вчера 😊 е\u{0308}лка обсудим Эгиопой. Проверим Бронегис в четверг."
        let reading = try XCTUnwrap(dictionary.cyrillicNameReading(original: source, acoustic: source, primary: primary))
        XCTAssertEqual(
            reading.confirmedText("Е\u{0308}лка обсудим Геопэй.", language: "Russian"),
            "Вчера 😊 е\u{0308}лка обсудим Геопэй. Проверим Бронегис в четверг."
        )
    }

    func testFocusedNameHintPreservesYoDistinctionAndCaseInsensitiveMatch() {
        let vocabulary = SpokenVocabulary("Алёна, Елена, Анжела")
        XCTAssertEqual(
            vocabulary.focusedNameHypothesis(
                original: "Обсудим Саленой и с Еленой.",
                corroboration: "Обсудим с алёной и с Еленой."
            ),
            "с Алёной"
        )
        XCTAssertEqual(
            vocabulary.focusedNameHypothesis(
                original: "Обсудим Саленой и Еленой.",
                corroboration: "Обсудим с алёной и с Еленой."
            ),
            "с Алёной, с Еленой"
        )
        XCTAssertNil(
            vocabulary.focusedNameHypothesis(
                original: "Обсудим с Алёной детали.",
                corroboration: "Обсудим с алёной детали."
            )
        )
        XCTAssertNil(
            vocabulary.focusedNameHypothesis(
                original: "Обсудим Саленой детали.",
                corroboration: "Обсудим с Аленой детали."
            )
        )
        let duplicate = SpokenVocabulary("Анжела, Анжела")
        XCTAssertEqual(
            duplicate.focusedNameHypothesis(
                original: "Обсудим Санджело.",
                corroboration: "Обсудим с анжелой."
            ),
            "с Анжелой"
        )
    }

    func testNumericEndingVocabularyStaysCompactForLargeGlossaryAndMatchesGuard() {
        let noNumeric = SpokenVocabulary("CRM, Марина, 21АБВ")
        XCTAssertFalse(noNumeric.hasNumericTerms)
        XCTAssertFalse(noNumeric.needsNumericEndingCheck(in: "Проверим поиск внутри 21АБВ и обсудим результаты."))

        let fillerTerms = (1...260).map { "Термин\($0)" }.joined(separator: ", ")
        let largeGlossary = "1АБВ, 2АБВ, 3АБВ, 4АБВ, CRM, \(fillerTerms), 5АБВ, 7АБВ"
        let vocabulary = SpokenVocabulary(largeGlossary)
        XCTAssertTrue(vocabulary.hasNumericTerms)

        let text = "Проверим поиск внутри CRM и 5АБВ и обсудим результаты."
        XCTAssertTrue(vocabulary.needsNumericEndingCheck(in: text))
        XCTAssertFalse(vocabulary.needsNumericEndingCheck(in: "Проверим поиск внутри 5АБВ'а и обсудим результаты."))
        XCTAssertFalse(vocabulary.needsNumericEndingCheck(in: "Проверим поиск внутри CRM и обсудим результаты."))

        let compact = vocabulary.numericEndingVocabulary(in: text)
        let entries = compact.components(separatedBy: ", ").filter { !$0.isEmpty }
        XCTAssertEqual(Set(entries), Set(["5АБВ", "5АБВ'а", "5АБВ'ом", "5АБВ'е", "5АБВ'у", "CRM"]))
        XCTAssertLessThan(entries.count, 10)

        // Four already-inflected numeric terms in text must not consume the 4 base slots
        // and starve the fifth bare trigger term or overflow maxTerms.
        let inflectedAndTriggerText = "Сначала 1АБВ'а, 2АБВ'ом, 3АБВ'е, 4АБВ'у, а внутри 5АБВ и обсудим результаты."
        XCTAssertTrue(vocabulary.needsNumericEndingCheck(in: inflectedAndTriggerText))
        let prioritized = vocabulary.numericEndingVocabulary(in: inflectedAndTriggerText, maxTerms: 6)
            .components(separatedBy: ", ").filter { !$0.isEmpty }
        for expected in ["5АБВ", "5АБВ'а", "5АБВ'ом", "5АБВ'е", "5АБВ'у"] {
            XCTAssertTrue(prioritized.contains(expected), "Missing \(expected) in \(prioritized)")
        }

        // Aliases like "2ГИС, 2GIS" must not burn base slots or displace the actual token in text.
        let aliasVocab = SpokenVocabulary("1АБВ, 2АБВ, 3АБВ, 2GIS, 2ГИС")
        let aliasText = "Проверим поиск внутри 2ГИС и обсудим результаты."
        XCTAssertTrue(aliasVocab.needsNumericEndingCheck(in: aliasText))
        let aliasCompact = aliasVocab.numericEndingVocabulary(in: aliasText)
            .components(separatedBy: ", ").filter { !$0.isEmpty }
        XCTAssertEqual(Set(aliasCompact), Set(["2ГИС", "2ГИС'а", "2ГИС'ом", "2ГИС'е", "2ГИС'у"]))
    }

    func testRelevantAndMatchingPromptTermsHandleFoldedMatches() {
        let vocabulary = SpokenVocabulary("Фёкла, 7АБВ, Кварц")
        XCTAssertEqual(
            vocabulary.relevantTerms(in: ["Проверим у феклы и API.", "Здесь ещё 7АБВ."]),
            "Фёкла, 7АБВ, API"
        )
        XCTAssertEqual(
            vocabulary.matchingPromptTerms(["Фёкла", "7АБВ", "API", "Кварц"], inAny: ["у Феклы", "про API"]),
            ["Фёкла", "API"]
        )
        XCTAssertEqual(
            vocabulary.matchingPromptTerms(["Фёкла", "7АБВ", "Кварц"], inAll: ["у Феклы 7АБВ", "про фёклу и 7АБВ"]),
            ["Фёкла", "7АБВ"]
        )
    }

    func testHyphenatedPronounceableAcronymCatalogTermsAndPersonalPhraseEndings() {
        let ecom = SpokenVocabulary("E-COM")
        XCTAssertEqual(
            ecom.apply(to: "Внутри екома, с екомом и про еком."),
            "Внутри E-COM'а, с E-COM'ом и про E-COM."
        )

        let tech = TechnologyVocabulary(personalVocabulary: "RPS, APK, Travel Hub")
        XCTAssertEqual(
            tech.apply(to: "Считаем рps, эр пэ эс и собираем а пэ ка."),
            "Считаем RPS, RPS и собираем APK."
        )
        let phraseText = "Интеграция с Travel Hub'ом уже работает."
        let ranges = tech.personalPhraseRanges(in: phraseText)
        XCTAssertEqual(ranges.count, 1)
        XCTAssertEqual((phraseText as NSString).substring(with: ranges[0]), "Travel Hub'ом")
    }

    func testLearnedHintsPrioritizePromptBudgetAndClassifyLexicalSafety() {
        let fillerTerms = (1...30).map { "Термин\($0)" }
        let vocab = (fillerTerms + ["E-COM", "HRBP"]).joined(separator: ", ")
        let hints = [
            "E-COM": ["Якомовское", "Яковом"],
            "HRBP": ["HRPP"]
        ]
        let spoken = SpokenVocabulary(vocab, learnedHints: hints)
        XCTAssertTrue(spoken.hasLearnedHints)

        let hits = spoken.learnedHintHits(in: "Обсудили Якомовское, HRPP и поговорили с Яковом.")
        XCTAssertEqual(hits.map(\.target), ["E-COM", "HRBP", "E-COM"])
        XCTAssertEqual(hits.map(\.isNonLexical), [true, true, false])

        // Even with 30 filler terms ahead of E-COM and maxTerms = 4, learned hint prioritizes E-COM.
        let shortlist = spoken.verificationVocabulary(in: ["Проверили Якомовское направление."], maxTerms: 4)
            .components(separatedBy: ", ")
            .filter { !$0.isEmpty }
        XCTAssertTrue(shortlist.contains("E-COM"), "Expected E-COM in \(shortlist)")
        XCTAssertLessThanOrEqual(shortlist.count, 4)
    }

    func testIOSSpokenInflectionsAndFusedPrepositionPreserveOrdinaryRussianWords() {
        let spoken = SpokenVocabulary("iOS, Стор")
        XCTAssertEqual(
            spoken.apply(to: "Когда мы по иосу раскатимся и если пойосу не успеем, а на айосе и по IOSу готово."),
            "Когда мы по iOS раскатимся и если по iOS не успеем, а на iOS и по iOS готово."
        )
        XCTAssertEqual(
            spoken.apply(to: "Пойосу мы ждём ревью в стор, по поясу затянули ремень."),
            "По iOS мы ждём ревью в стор, по поясу затянули ремень."
        )
        XCTAssertEqual(
            spoken.apply(to: "Вышли в стор и со сторами нет проблем. Стор работает."),
            "Вышли в стор и со сторами нет проблем. Стор работает."
        )
    }

    func testPhoneticVariantsUseRussianDigitsForCyrillicAndEnglishDigitsForLatin() {
        XCTAssertEqual(SpokenVocabulary.phoneticVariants(for: "ДЗО 1"), ["дзоодин"])
        XCTAssertEqual(SpokenVocabulary.phoneticVariants(for: "Т1"), ["тодин"])
        XCTAssertEqual(SpokenVocabulary.phoneticVariants(for: "1С"), ["одинс"])
        XCTAssertEqual(SpokenVocabulary.phoneticVariants(for: "2ГИС"), ["двагис"])
        XCTAssertEqual(SpokenVocabulary.phoneticVariants(for: "Самокат 2"), ["самокатдва"])

        XCTAssertEqual(SpokenVocabulary.phoneticVariants(for: "B2B"), ["битуби"])
        XCTAssertEqual(SpokenVocabulary.phoneticVariants(for: "C2C"), ["ситуси"])
        XCTAssertEqual(SpokenVocabulary.phoneticVariants(for: "2GIS"), ["туджиайэс"])
        XCTAssertEqual(SpokenVocabulary.phoneticVariants(for: "3D"), ["триди"])
        XCTAssertEqual(SpokenVocabulary.phoneticVariants(for: "K8s"), ["кейэйтэс"])
    }
}
