import Foundation

enum EmptyStateScreenKind: Equatable, Sendable {
    case recordingDraft
    case transcriptionPending
    case paused
    case emptyFolder
}

enum EmptyStateScene: String, CaseIterable, Equatable, Hashable, Sendable {
    case balconyPisa = "01_balcony_pisa"
    case trainSea = "02_train_sea"
    case dogMountains = "03_dog_mountains"
    case lakeBoatCat = "04_lake_boat_cat"
    case cafeRain = "05_cafe_rain"
    case catLaptop = "06_cat_laptop"
    case twoCatsRoof = "07_two_cats_roof"
    case catWindow = "08_cat_window"
    case dogSleepLamp = "09_dog_sleep_lamp"
    case cabinPines = "10_cabin_pines"

    var resourceName: String { rawValue }
}

enum EmptyStateTimeSlot: Equatable, Sendable {
    case morning  // 07..11
    case day      // 12..17
    case evening  // 18..21
    case night    // 22..06

    static func local(hour: Int) -> Self {
        let normalized = ((hour % 24) + 24) % 24
        switch normalized {
        case 7..<12: return .morning
        case 12..<18: return .day
        case 18..<22: return .evening
        default: return .night
        }
    }
}

enum EmptyStateSceneCatalog {
    static func randomOther(
        excluding current: EmptyStateScene,
        choose: ([EmptyStateScene]) -> EmptyStateScene? = { $0.randomElement() }
    ) -> EmptyStateScene {
        let alternatives = EmptyStateScene.allCases.filter { $0 != current }
        if let next = choose(alternatives), alternatives.contains(next) { return next }
        return alternatives[0]
    }

    static func candidates(for screen: EmptyStateScreenKind, hour: Int) -> [EmptyStateScene] {
        switch screen {
        case .paused:
            return [.cafeRain]
        case .emptyFolder:
            return [.cabinPines, .lakeBoatCat]
        case .recordingDraft, .transcriptionPending:
            switch EmptyStateTimeSlot.local(hour: hour) {
            case .morning:
                return [.balconyPisa, .trainSea, .lakeBoatCat]
            case .day:
                return [.trainSea, .dogMountains, .lakeBoatCat, .balconyPisa]
            case .evening:
                return [.catLaptop, .twoCatsRoof, .catWindow, .cafeRain]
            case .night:
                return [.catWindow, .dogSleepLamp, .cabinPines, .twoCatsRoof]
            }
        }
    }

    static func scene(
        for screen: EmptyStateScreenKind,
        hour: Int,
        excluding current: EmptyStateScene? = nil,
        choose: ([EmptyStateScene]) -> EmptyStateScene? = { $0.randomElement() }
    ) -> EmptyStateScene {
        let pool = candidates(for: screen, hour: hour)
        let filtered = pool.filter { $0 != current }
        let activePool = filtered.isEmpty ? pool : filtered
        return choose(activePool) ?? activePool[0]
    }
}
