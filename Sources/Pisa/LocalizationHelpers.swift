import Foundation

/// Short localization helpers for UI strings in the Pisa app targets.
/// All keys live in `Sources/PisaCore/Resources/{ru,en}.lproj/Localizable.strings`.
func L(_ key: String) -> String {
    PisaL10n.tr(key)
}

func Lfmt(_ key: String, _ args: CVarArg...) -> String {
    let target = PisaL10n.currentLanguage
    let format = PisaL10n.tr(key, language: target)
    return String(format: format, locale: target.locale, arguments: args)
}

func displaySpeakerName(_ speaker: String) -> String {
    PisaL10n.displaySpeakerName(speaker)
}

func displayMeetingSource(_ source: String) -> String {
    PisaL10n.displaySource(source)
}
