import Foundation

public enum TranscriptionStatus {
    static let legacyStoppedMessage = "Обработка остановлена. Аудио сохранено"
    static var stoppedMessage: String { PisaL10n.tr("Обработка остановлена. Аудио сохранено.") }
    static var interruptedMessage: String { PisaL10n.tr("Обработка прервалась. Аудио сохранено — можно повторить") }

    static func isStoppedMessage(_ message: String?) -> Bool {
        guard let message else { return false }
        return message == legacyStoppedMessage
            || message == legacyStoppedMessage + "."
            || message == PisaL10n.tr("Обработка остановлена. Аудио сохранено", language: .english)
            || message == PisaL10n.tr("Обработка остановлена. Аудио сохранено.", language: .english)
    }

    private static let verificationPhases = [
        "Проверяю фрагмент", "Проверяю фрагменты", "Подготавливаю проверку",
        "Загружаю модель проверки", "Уточняю по контексту",
        "Verifying segment", "Verifying segments", "Preparing verification",
        "Loading verification model", "Refining with context"
    ]

    public static func title(fraction: Double?, roundsDown: Bool = false, phase: String = "") -> String {
        if verificationPhases.contains(where: { phase == $0 || phase.hasPrefix($0 + " ") }) {
            return PisaL10n.tr("Расшифровываю аудио")
        }
        guard let fraction, fraction.isFinite else { return PisaL10n.tr("Расшифровываю аудио") }
        let percent = (min(max(fraction, 0), 1) * 100).rounded(roundsDown ? .down : .toNearestOrEven)
        if percent < 5 { return PisaL10n.tr("Начинаю расшифровку") }
        if percent <= 80 { return PisaL10n.tr("Расшифровываю аудио") }
        return PisaL10n.tr("Завершаю расшифровку")
    }
}
