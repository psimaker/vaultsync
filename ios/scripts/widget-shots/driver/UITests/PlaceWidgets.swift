import XCTest

/// Puts VaultSync's small and medium widget on the Home Screen of a
/// simulator and writes their frames for widget-shots.sh (#510), which runs
/// it with the simulator's language set to English: the steps find
/// SpringBoard's buttons by their English names. The widgets go on the page
/// that holds VaultSync's icon: closing the app returns to that page, where
/// the script then takes its pictures. A screenshot of each step goes to
/// WIDGET_SHOTS_STEPS, so a failed placement can be looked at.
final class PlaceWidgets: XCTestCase {
    private struct PlacementFailed: Error, CustomStringConvertible {
        let description: String
    }

    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private var stepsFolder: String?
    private var stepNumber = 0

    override func setUp() {
        continueAfterFailure = false
    }

    func testPlaceTheSmallAndTheMediumWidget() throws {
        let environment = ProcessInfo.processInfo.environment
        let framesPath = try XCTUnwrap(environment["WIDGET_SHOTS_FRAMES"], "widget-shots.sh passes WIDGET_SHOTS_FRAMES")
        stepsFolder = environment["WIDGET_SHOTS_STEPS"]
        goHome()
        try goToVaultSyncsPage()
        save("start")
        let placed = widgetFrames()
        if placed.small == nil || placed.medium == nil {
            // Only the missing size is added, so a run after a partial one
            // adds no second widget of a size. The gallery shows the small
            // size first and the medium one a page to the left.
            if placed.small == nil { try addVaultSyncWidget(galleryPage: 0, name: "small") }
            if placed.medium == nil { try addVaultSyncWidget(galleryPage: 1, name: "medium") }
            let done = springboard.buttons["Done"]
            if done.waitForExistence(timeout: 3) { done.tap() }
            sleep(2)
            try goToVaultSyncsPage()
        }
        // The widgets draw their first timeline a moment after they land.
        sleep(3)
        save("placed")
        try writeFrames(to: framesPath)
    }

    private func goHome() {
        XCUIDevice.shared.press(.home)
        sleep(1)
        XCUIDevice.shared.press(.home)
        sleep(2)
    }

    /// Swipes to the Home Screen page that holds VaultSync's icon.
    private func goToVaultSyncsPage() throws {
        let icons = springboard.icons
            .matching(NSPredicate(format: "identifier == %@ AND NOT (value CONTAINS %@)", "VaultSync", "Widget"))
        for _ in 0..<6 {
            if icons.allElementsBoundByIndex.contains(where: { onScreen($0.frame) }) { return }
            springboard.swipeLeft()
            sleep(1)
        }
        print(springboard.debugDescription)
        throw PlacementFailed(description: "VaultSync's icon is on no Home Screen page")
    }

    private func save(_ name: String) {
        guard let stepsFolder else { return }
        stepNumber += 1
        let path = "\(stepsFolder)/\(String(format: "%02d", stepNumber))-\(name).png"
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: path))
    }

    private func addVaultSyncWidget(galleryPage: Int, name: String) throws {
        let before = vaultSyncWidgets().count
        try enterEditMode()
        try tap(springboard.buttons["Edit"], "the Edit button of the Home Screen")
        try tap(springboard.buttons["Add Widget"], "Add Widget in the Edit menu")
        let search = springboard.searchFields.firstMatch
        try tap(search, "the gallery's search field")
        search.typeText("VaultSync")
        sleep(2)
        save("\(name)-search")
        // The search result is a cell named after the app.
        let result = springboard.cells.matching(NSPredicate(format: "label == %@", "VaultSync")).firstMatch
        try tap(result, "VaultSync among the gallery's search results")
        sleep(3)
        for _ in 0..<galleryPage {
            springboard.swipeLeft()
            sleep(2)
        }
        save("\(name)-gallery")
        // The gallery's own Add Widget button: its label starts with a
        // glyph, and the Home Screen's button of the same name may still be
        // in the tree behind the sheet, so it is the lowest button whose
        // label ends with the name.
        let adds = springboard.buttons.matching(NSPredicate(format: "label ENDSWITH %@", "Add Widget"))
            .allElementsBoundByIndex
            .filter { $0.isHittable }
            .sorted { $0.frame.minY > $1.frame.minY }
        guard let add = adds.first else {
            print(springboard.debugDescription)
            throw PlacementFailed(description: "the gallery's Add Widget button not found")
        }
        add.tap()
        sleep(3)
        save("\(name)-added")
        guard vaultSyncWidgets().count > before else {
            print(springboard.debugDescription)
            throw PlacementFailed(description: "the \(name) widget did not reach the Home Screen")
        }
    }

    /// Edit mode, from a long press on an empty part of the first page.
    private func enterEditMode() throws {
        if springboard.buttons["Edit"].isHittable { return }
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).press(forDuration: 1.5)
        guard springboard.buttons["Edit"].waitForExistence(timeout: 10) else {
            print(springboard.debugDescription)
            throw PlacementFailed(description: "the Home Screen did not enter edit mode")
        }
        sleep(1)
    }

    private func tap(_ element: XCUIElement, _ what: String) throws {
        guard element.waitForExistence(timeout: 10) else {
            save("missing")
            print(springboard.debugDescription)
            throw PlacementFailed(description: "\(what) not found")
        }
        element.tap()
        sleep(1)
    }

    /// VaultSync's widgets on the visible page: icons named after the app,
    /// with "Widget" in their value.
    private func vaultSyncWidgets() -> [XCUIElement] {
        springboard.icons
            .matching(NSPredicate(format: "identifier == %@ AND value CONTAINS %@", "VaultSync", "Widget"))
            .allElementsBoundByIndex
            .filter { onScreen($0.frame) }
    }

    /// An element on another page has an empty frame, or one off the screen.
    private func onScreen(_ frame: CGRect) -> Bool {
        !frame.isEmpty && springboard.frame.contains(frame)
    }

    /// The frames in points of VaultSync's small and medium widget on the
    /// visible page. A widget's own frame is the element inside its icon that
    /// carries the app's name; the icon's frame also takes in the name below
    /// the widget. The medium one is wider than tall.
    private func widgetFrames() -> (small: CGRect?, medium: CGRect?) {
        var small: CGRect?
        var medium: CGRect?
        for icon in vaultSyncWidgets() {
            let content = icon.otherElements.matching(NSPredicate(format: "label == %@", "VaultSync")).firstMatch
            guard content.exists else { continue }
            let frame: CGRect = content.frame
            if frame.width > frame.height * 1.5 { medium = frame } else { small = frame }
        }
        return (small, medium)
    }

    private func writeFrames(to path: String) throws {
        print(springboard.debugDescription)
        let (small, medium) = widgetFrames()
        guard let small, let medium else {
            throw PlacementFailed(description: "VaultSync's small and medium widget are not both on the Home Screen")
        }
        func line(_ name: String, _ r: CGRect) -> String {
            "\(name) \(r.minX) \(r.minY) \(r.width) \(r.height)"
        }
        let text = ["screen \(springboard.frame.width)", line("small", small), line("medium", medium)]
            .joined(separator: "\n") + "\n"
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        print("FRAMES>>> " + text.replacingOccurrences(of: "\n", with: " | "))
    }
}
