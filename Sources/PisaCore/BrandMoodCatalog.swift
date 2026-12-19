import Foundation

enum BrandMoodContext: Equatable {
    case ordinary
    case night
    case transcribing

    static func local(isTranscribing: Bool, hour: Int) -> Self {
        if isTranscribing { return .transcribing }
        return (hour >= 23 || hour < 5) ? .night : .ordinary
    }
}

struct BrandMood: Equatable {
    let phrase: String
    let emoji: String
}

enum BrandMoodCatalog {
    #if !PISA_APP_STORE
    private static let ordinaryPhrasesRU = [
        "приподнятая", "в хорошем настроении", "в полный рост", "радует глаз",
        "держится бодро", "на высоте", "в своей стихии", "в прекрасной форме",
        "довольна собой", "ловит момент", "готова к разговору", "вся во внимании",
        "знает своё дело", "сегодня в ударе", "на позитиве", "с огоньком",
        "не унывает", "держит марку", "выглядит отлично", "полна энтузиазма",
        "заряжена на день", "в центре внимания", "с характером", "во всей красе",
        "рада тебя видеть", "настроена серьёзно", "дышит полной грудью", "просто прелесть",
        "полна сил", "всегда на связи", "излучает оптимизм", "готова к важному"
    ]
    private static let ordinaryPhrasesEN = [
        "feeling upbeat", "in a great mood", "standing tall", "looking sharp",
        "bright and ready", "at its peak", "in its element", "in great shape",
        "feeling proud", "seizing the moment", "ready to talk", "all ears",
        "knows its craft", "on a roll today", "staying positive", "full of spark",
        "keeping spirits high", "raising the bar", "looking great", "full of energy",
        "charged for the day", "front and center", "full of character", "shining bright",
        "glad to see you", "locked in", "breathing easy", "pure delight",
        "going strong", "always tuned in", "radiating optimism", "ready for big things"
    ]
    #endif
    private static let appStoreOrdinaryPhrasesRU = [
        "готова к встрече", "готова к записи", "работает локально",
        "в рабочем режиме", "готова к разговору", "всегда на связи"
    ]
    private static let appStoreOrdinaryPhrasesEN = [
        "ready for your call", "ready to record", "running locally",
        "in focus mode", "ready to listen", "always ready"
    ]
    private static let ordinaryEmojis = ["🙂", "😊", "😄", "😁", "😎", "🥳", "🤩", "😌", "😉", "🙃", "✨", "🌟", "☀️", "💚", "💛", "🎉", "🚀"]
    private static let appStoreOrdinaryEmojis = ["✨", "☀️", "💚", "💛", "🎙️", "📝"]
    private static let workPhrasesRU = ["слушает внимательно", "разбирает слова", "раскладывает по полкам", "в рабочем потоке"]
    private static let workPhrasesEN = ["listening closely", "sorting every word", "putting things in order", "in the flow"]
    private static let workEmojis = ["🎧", "✍️", "✨", "⚡️"]
    private static let nightPhrasesRU = ["не спит", "держится на кофе", "ловит ночные мысли"]
    private static let nightPhrasesEN = ["still awake", "running on coffee", "catching midnight thoughts"]
    private static let nightEmojis = ["🌙", "☕️", "✨"]

    static func phrases(
        for context: BrandMoodContext,
        language: ResolvedInterfaceLanguage? = nil,
        appStore: Bool = AppDistribution.isAppStore
    ) -> [String] {
        let target = language ?? PisaL10n.currentLanguage
        let ordinary: [String]
        #if PISA_APP_STORE
        ordinary = target == .english ? appStoreOrdinaryPhrasesEN : appStoreOrdinaryPhrasesRU
        #else
        if appStore {
            ordinary = target == .english ? appStoreOrdinaryPhrasesEN : appStoreOrdinaryPhrasesRU
        } else {
            ordinary = target == .english ? ordinaryPhrasesEN : ordinaryPhrasesRU
        }
        #endif
        let work = target == .english ? workPhrasesEN : workPhrasesRU
        let night = target == .english ? nightPhrasesEN : nightPhrasesRU
        switch context {
        case .ordinary: return ordinary
        case .night: return night + ordinary
        case .transcribing: return work + ordinary
        }
    }

    static func emojis(
        for context: BrandMoodContext,
        appStore: Bool = AppDistribution.isAppStore
    ) -> [String] {
        let base = appStore ? appStoreOrdinaryEmojis : ordinaryEmojis
        switch context {
        case .ordinary: return base
        case .night: return nightEmojis + base
        case .transcribing: return workEmojis + base
        }
    }

    static func next(from values: [String], excluding current: String, choose: ([String]) -> String? = { $0.randomElement() }) -> String {
        let candidates = values.filter { $0 != current }
        return choose(candidates) ?? candidates.first ?? values.first ?? ""
    }

    static func mood(context: BrandMoodContext, excluding current: BrandMood? = nil, choose: ([String]) -> String? = { $0.randomElement() }) -> BrandMood {
        BrandMood(phrase: next(from: phrases(for: context), excluding: current?.phrase ?? "", choose: choose),
                  emoji: next(from: emojis(for: context), excluding: current?.emoji ?? "", choose: choose))
    }
}
