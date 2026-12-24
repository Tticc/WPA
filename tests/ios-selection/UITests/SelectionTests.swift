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

    @MainActor private func attachText(_ name: String, _ text: String) {
        let attachment = XCTAttachment(string: text)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor private func findCopyElement(
        in app: XCUIApplication,
        timeout: TimeInterval
    ) -> (element: XCUIElement, source: String)? {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let fastCandidates: [(String, () -> XCUIElement)] = [
            ("app.menuItems", { app.menuItems["Copy"].firstMatch }),
            ("app.buttons", { app.buttons["Copy"].firstMatch }),
            ("app.staticTexts", { app.staticTexts["Copy"].firstMatch }),
            ("springboard.menuItems", { springboard.menuItems["Copy"].firstMatch }),
            ("springboard.buttons", { springboard.buttons["Copy"].firstMatch }),
            ("springboard.staticTexts", { springboard.staticTexts["Copy"].firstMatch })
        ]
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            for (name, makeElement) in fastCandidates {
                let candidate = makeElement()
                if candidate.exists {
                    return (candidate, name)
                }
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        let predicate = NSPredicate(format: "label == %@ OR title == %@ OR identifier == %@", "Copy", "Copy", "Copy")
        let fallbackCandidates: [(String, XCUIElement)] = [
            ("app.descendants", app.descendants(matching: .any).matching(predicate).firstMatch),
            ("springboard.descendants", springboard.descendants(matching: .any).matching(predicate).firstMatch)
        ]
        for (name, candidate) in fallbackCandidates where candidate.exists {
            return (candidate, name)
        }
        return nil
    }

    @MainActor private func copySample(_ variant: String, dragging: Bool) -> String {
        let app = XCUIApplication()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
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
        func offset(_ prefix: String, dy: CGFloat) -> CGVector {
            let width = (prefix as NSString).size(withAttributes: [.font: font]).width
            return CGVector(dx: frame.minX + width, dy: frame.midY + dy)
        }
        let prefix = "母乳亲喂按需喂养，"
        let pressOffset = offset(prefix + "不", dy: 0)
        print("SELECTION_DEBUG \(tag) labelFrame=\(frame) press=(\(pressOffset.dx), \(pressOffset.dy)) lineHeight=\(font.lineHeight)")
        capture(tag + "-before")
        origin.withOffset(pressOffset).press(forDuration: 0.85)
        guard let initialCopy = findCopyElement(in: app, timeout: 3) else {
            let hierarchy = "=== APP ===\n\(app.debugDescription)\n=== SPRINGBOARD ===\n\(springboard.debugDescription)"
            attachText(tag + "-no-menu-hierarchy", hierarchy)
            print("SELECTION_NO_MENU \(tag) appPrefix=\(hierarchy.prefix(1200))")
            capture(tag + "-no-menu")
            return "no-menu"
        }
        print("SELECTION_MENU \(tag) source=\(initialCopy.source) type=\(initialCopy.element.elementType.rawValue) frame=\(initialCopy.element.frame) hittable=\(initialCopy.element.isHittable)")
        capture(tag + "-selected")
        var copyToTap = initialCopy.element
        if dragging {
            let handleOffset = offset(prefix + "不必", dy: font.lineHeight / 2 + 6)
            let handle = origin.withOffset(handleOffset)
            print("SELECTION_DRAG \(tag) handle=(\(handleOffset.dx), \(handleOffset.dy)) dx=60")
            handle.press(forDuration: 0.2, thenDragTo: handle.withOffset(CGVector(dx: 60, dy: 0)),
                         withVelocity: .slow, thenHoldForDuration: 0.3)
            Thread.sleep(forTimeInterval: 0.6)
            capture(tag + "-after")
            guard let afterCopy = findCopyElement(in: app, timeout: 3) else { return "lost-menu" }
            print("SELECTION_MENU \(tag)-after source=\(afterCopy.source) type=\(afterCopy.element.elementType.rawValue) frame=\(afterCopy.element.frame) hittable=\(afterCopy.element.isHittable)")
            copyToTap = afterCopy.element
        }
        if copyToTap.isHittable {
            copyToTap.tap()
        } else {
            copyToTap.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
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
