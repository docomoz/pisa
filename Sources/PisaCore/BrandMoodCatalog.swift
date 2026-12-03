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
    private static let ordinaryPhrases = [
        "приподнятая", "в хорошем настроении", "в полный рост", "радует глаз",
        "держится бодро", "на высоте", "в своей стихии", "в прекрасной форме",
        "довольна собой", "ловит момент", "готова к разговору", "вся во внимании",
        "знает своё дело", "сегодня в ударе", "на позитиве", "с огоньком",
        "не унывает", "держит марку", "выглядит отлично", "полна энтузиазма",
        "заряжена на день", "в центре внимания", "с характером", "во всей красе",
        "рада тебя видеть", "настроена серьёзно", "дышит полной грудью", "просто прелесть",
        "полна сил", "всегда на связи", "излучает оптимизм", "готова к важному"
    ]
    private static let ordinaryEmojis = ["🙂", "😊", "😄", "😁", "😎", "🥳", "🤩", "😌", "😉", "🙃", "✨", "🌟", "☀️", "💚", "💛", "🎉", "🚀"]
    private static let workPhrases = ["слушает внимательно", "разбирает слова", "раскладывает по полкам", "в рабочем потоке"]
    private static let workEmojis = ["🎧", "✍️", "✨", "⚡️"]
    private static let nightPhrases = ["не спит", "держится на кофе", "ловит ночные мысли"]
    private static let nightEmojis = ["🌙", "☕️", "✨"]

    static func phrases(for context: BrandMoodContext) -> [String] {
        switch context {
        case .ordinary: ordinaryPhrases
        case .night: nightPhrases + ordinaryPhrases
        case .transcribing: workPhrases + ordinaryPhrases
        }
    }

    static func emojis(for context: BrandMoodContext) -> [String] {
        switch context {
        case .ordinary: ordinaryEmojis
        case .night: nightEmojis + ordinaryEmojis
        case .transcribing: workEmojis + ordinaryEmojis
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
