// SPDX-License-Identifier: MIT

@testable import EeperUI
import XCTest

/// The apps repeat the web app's safety wording and colors. These tests read the web
/// sources, so a change there fails the next run here instead of leaving the apps behind.
final class WebCopyTests: XCTestCase {
    /// A file under web/src, or a skip when the package is built outside the repository.
    private func webSource(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // EeperUITests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // EeperKit
            .deletingLastPathComponent() // apple
            .deletingLastPathComponent() // the repository
        let url = root.appendingPathComponent("web/src").appendingPathComponent(path)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw XCTSkip("web/src/\(path) is not here")
        }
        return text
    }

    /// The text without tags, with every run of white space as one space.
    private func plain(_ html: String) -> String {
        html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }

    func testFooterIsTheWebFooter() throws {
        let layout = try webSource("routes/+layout.svelte")
        XCTAssertTrue(layout.contains(">\(SafetyCopy.footer)</footer>"))
    }

    func testSoundNoteIsTheWebNote() throws {
        let monitor = try webSource("lib/AudioMonitor.svelte")
        XCTAssertTrue(plain(monitor).contains(SafetyCopy.sound))
    }

    func testColorsAreTheWebDarkPalette() throws {
        let css = try webSource("app.css")
        // The first block of app.css is the dark default; the light themes come after it.
        let dark = try XCTUnwrap(css.components(separatedBy: "}").first)
        for (name, value) in Theme.palette {
            let line = String(format: "--%@: #%06x;", name, value)
            XCTAssertTrue(dark.contains(line), "app.css does not have \(line)")
        }
    }
}
