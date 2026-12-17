//
//  ScreenshotTests.swift
//  Launches every screen in screenshot mode (-qaScreen <id>, demo data, no alarms, no audio)
//  and saves a PNG of each to the Mac's home folder (qa-shots), where CI collects them.
//

import XCTest

final class ScreenshotTests: XCTestCase {
    static let screens = ["onboarding", "home-empty", "home-armed", "home-morning", "setup", "settings",
                          "wake", "wake-offline", "goodmorning"]
    /// Screens that are longer than the display: photographed again after a swipe up.
    static let scrolled = ["onboarding", "home-armed", "setup", "settings"]

    private var outputFolder: URL {
        let home = ProcessInfo.processInfo.environment["SIMULATOR_HOST_HOME"] ?? NSTemporaryDirectory()
        let folder = URL(fileURLWithPath: home).appendingPathComponent("qa-shots", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    override func setUp() {
        continueAfterFailure = true
    }

    func testScreens() throws {
        for screen in Self.screens {
            let app = XCUIApplication()
            app.launchArguments = ["-qaScreen", screen]
            app.launch()
            sleep(3)
            save(screen)
            if Self.scrolled.contains(screen) {
                app.swipeUp()
                sleep(1)
                app.swipeUp()
                sleep(2)
                save(screen + "-2")
            }
            app.terminate()
        }
    }

    private func save(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        try? shot.pngRepresentation.write(to: outputFolder.appendingPathComponent("\(name).png"))
    }
}
