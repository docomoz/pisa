import XCTest
@testable import PisaCore

final class AppUpdateStatusTests: XCTestCase {
    func testNotReadyAlwaysPresentsIdleWithoutBusyIndicator() {
        for phase: AppUpdatePhase in [
            .idle,
            .checking,
            .downloading(version: "2.0"),
            .extracting(version: "2.0"),
            .readyToInstall(version: "2.0"),
        ] {
            let presentation = AppUpdatePresentation(
                phase: phase,
                isReady: false,
                canCheck: false,
                canInstallUpdate: false
            )
            XCTAssertEqual(presentation.effectivePhase, .idle)
            XCTAssertFalse(presentation.isBusy)
            XCTAssertEqual(presentation.settingsButtonTitle, "Проверить обновления…")
            XCTAssertEqual(presentation.menuItemTitle, "Проверить обновления…")
        }
    }

    func testCheckingDownloadingAndExtractingTitlesAndBusyState() {
        let checking = AppUpdatePresentation(phase: .checking, isReady: true, canCheck: false, canInstallUpdate: false)
        XCTAssertTrue(checking.isBusy)
        XCTAssertEqual(checking.settingsButtonTitle, "Проверка обновлений…")
        XCTAssertEqual(checking.menuItemTitle, "Проверка обновлений…")

        let downloadingVersioned = AppUpdatePresentation(
            phase: .downloading(version: " 1.0.31 "),
            isReady: true,
            canCheck: false,
            canInstallUpdate: false
        )
        XCTAssertTrue(downloadingVersioned.isBusy)
        XCTAssertEqual(downloadingVersioned.settingsButtonTitle, "Скачивание 1.0.31…")
        XCTAssertEqual(downloadingVersioned.menuItemTitle, "Скачивание обновления 1.0.31…")

        let downloadingBlank = AppUpdatePresentation(
            phase: .downloading(version: "   "),
            isReady: true,
            canCheck: false,
            canInstallUpdate: false
        )
        XCTAssertTrue(downloadingBlank.isBusy)
        XCTAssertEqual(downloadingBlank.settingsButtonTitle, "Скачивание обновления…")
        XCTAssertEqual(downloadingBlank.menuItemTitle, "Скачивание обновления…")

        let extracting = AppUpdatePresentation(
            phase: .extracting(version: "1.0.31"),
            isReady: true,
            canCheck: false,
            canInstallUpdate: false
        )
        XCTAssertTrue(extracting.isBusy)
        XCTAssertEqual(extracting.settingsButtonTitle, "Подготовка обновления…")
        XCTAssertEqual(extracting.menuItemTitle, "Подготовка обновления…")

        // When Sparkle keeps checkForUpdates enabled (interactive window open), Settings stays non-busy.
        let interactiveDownloading = AppUpdatePresentation(
            phase: .downloading(version: "1.0.31"),
            isReady: true,
            canCheck: true,
            canInstallUpdate: false
        )
        XCTAssertFalse(interactiveDownloading.isBusy)
    }

    func testReadyToInstallTitlesRespectCanInstallUpdateAndVersion() {
        let readyVersioned = AppUpdatePresentation(
            phase: .readyToInstall(version: "2.0"),
            isReady: true,
            canCheck: true,
            canInstallUpdate: true
        )
        XCTAssertFalse(readyVersioned.isBusy)
        XCTAssertEqual(readyVersioned.settingsButtonTitle, "Установить обновление 2.0…")
        XCTAssertEqual(readyVersioned.menuItemTitle, "Установить обновление 2.0…")

        let readyWithoutVersion = AppUpdatePresentation(
            phase: .readyToInstall(version: ""),
            isReady: true,
            canCheck: true,
            canInstallUpdate: true
        )
        XCTAssertEqual(readyWithoutVersion.settingsButtonTitle, "Установить обновление…")
        XCTAssertEqual(readyWithoutVersion.menuItemTitle, "Установить обновление…")

        let installingNow = AppUpdatePresentation(
            phase: .readyToInstall(version: "2.0"),
            isReady: true,
            canCheck: false,
            canInstallUpdate: false
        )
        XCTAssertFalse(installingNow.isBusy)
        XCTAssertEqual(installingNow.settingsButtonTitle, "Подготовка обновления…")
        XCTAssertEqual(installingNow.menuItemTitle, "Подготовка обновления…")
    }

    func testBetaChannelAllowanceDefaultsOffAndEnablesBetaChannel() {
        XCTAssertEqual(AppUpdateChannel.beta, "beta")
        XCTAssertEqual(AppUpdateChannel.betaPreferenceKey, "betaUpdatesEnabled")
        XCTAssertEqual(AppUpdateChannel.allowedChannels(receivesBetaUpdates: false), [])
        XCTAssertEqual(AppUpdateChannel.allowedChannels(receivesBetaUpdates: true), ["beta"])
    }
}
