import XCTest
import UIKit

final class SelectionTests: XCTestCase {
    private let sentence = "母乳亲喂按需喂养，不必强求奶量。"

    @MainActor private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor private func copySample(_ variant: String, dragging: Bool) -> String {
        let app = XCUIApplication()
        app.launchEnvironment["VARIANT"] = variant
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let label = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", sentence)).firstMatch
        guard label.waitForExistence(timeout: 5) else { return "no-label" }
        let tag = variant + (dragging ? "-drag" : "-baseline")
        let frame = label.frame
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let font = UIFont.preferredFont(forTextStyle: .subheadline)
        func point(_ prefix: String, dy: CGFloat) -> XCUICoordinate {
            let width = (prefix as NSString).size(withAttributes: [.font: font]).width
            return origin.withOffset(CGVector(dx: frame.minX + width, dy: frame.midY + dy))
        }
        capture(tag + "-before")
        let prefix = "母乳亲喂按需喂养，"
        point(prefix + "不", dy: 0).press(forDuration: 0.85)
        let copy = app.buttons["Copy"].firstMatch
        guard copy.waitForExistence(timeout: 3) else {
            capture(tag + "-no-menu")
            return "no-menu"
        }
        capture(tag + "-selected")
        if dragging {
            let handle = point(prefix + "不必", dy: font.lineHeight / 2 + 6)
            handle.press(forDuration: 0.2, thenDragTo: handle.withOffset(CGVector(dx: 60, dy: 0)),
                         withVelocity: .slow, thenHoldForDuration: 0.3)
            Thread.sleep(forTimeInterval: 0.6)
            capture(tag + "-after")
            guard copy.waitForExistence(timeout: 3) else { return "lost-menu" }
        }
        copy.tap()
        app.buttons["Read clipboard"].tap()
        let result = app.staticTexts["result"]
        guard result.waitForExistence(timeout: 2) else { return "no-result" }
        capture(tag + "-copied")
        return result.label
    }

    @MainActor func testRightHandle() {
        for variant in ["A", "B", "C", "D", "E", "F", "G", "H"] {
            let start = copySample(variant, dragging: false)
            let end = start == "不必" ? copySample(variant, dragging: true) : "skipped"
            let outcome: String
            if start != "不必" { outcome = "uncalibrated" }
            else if end == "母乳亲喂按需喂养，" { outcome = "reversed" }
            else if end == start { outcome = "unchanged" }
            else if end.hasPrefix(start) && sentence.contains(end) { outcome = "extended" }
            else { outcome = "inconclusive" }
            print("SELECTION_RESULT \(variant) \(outcome) \(start) -> \(end)")
        }
    }
}
