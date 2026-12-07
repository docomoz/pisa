import Foundation

public enum TranscriptionStatus {
    static let legacyStoppedMessage = "Обработка остановлена. Аудио сохранено"
    static let stoppedMessage = legacyStoppedMessage + "."
    static let interruptedMessage = "Обработка прервалась. Аудио сохранено — можно повторить"

    private static let verificationPhases = [
        "Проверяю фрагмент", "Проверяю фрагменты", "Подготавливаю проверку",
        "Загружаю модель проверки", "Уточняю по контексту"
    ]

    public static func title(fraction: Double?, roundsDown: Bool = false, phase: String = "") -> String {
        if verificationPhases.contains(where: { phase == $0 || phase.hasPrefix($0 + " ") }) {
            return "Расшифровываю аудио"
        }
        guard let fraction, fraction.isFinite else { return "Расшифровываю аудио" }
        let percent = (min(max(fraction, 0), 1) * 100).rounded(roundsDown ? .down : .toNearestOrEven)
        if percent < 5 { return "Начинаю расшифровку" }
        if percent <= 80 { return "Расшифровываю аудио" }
        return "Завершаю расшифровку"
    }
}
