enum AppAppearance: String, CaseIterable {
    case system, light, dark

    static let preferenceKey = "appAppearance"

    init(storedValue: String?) {
        self = storedValue.flatMap(Self.init(rawValue:)) ?? .system
    }
}
