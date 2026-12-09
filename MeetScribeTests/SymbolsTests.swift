import AppKit
import XCTest

final class SymbolsTests: XCTestCase {
    /// A symbol name that does not exist renders as nothing; in the menu bar that
    /// makes MeetScribe invisible.
    func testEverySymbolExists() {
        for name in Symbols.all {
            XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), "SF Symbol \"\(name)\" does not exist")
        }
    }

    /// Existing on the build Mac is not enough: each symbol must also exist on the
    /// oldest macOS the app supports (the deployment target, 14.4).
    func testEverySymbolIsAvailableOnTheDeploymentTarget() throws {
        let url = URL(fileURLWithPath: "/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources/name_availability.plist")
        guard let data = try? Data(contentsOf: url),
              let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let symbols = plist["symbols"] as? [String: String],
              let releases = plist["year_to_release"] as? [String: [String: String]]
        else {
            throw XCTSkip("The SF Symbols availability list is not readable on this Mac")
        }
        let deploymentTarget = [14, 4]
        for name in Symbols.all {
            guard let year = symbols[name], let macOS = releases[year]?["macOS"] else {
                XCTFail("No release information for \"\(name)\"")
                continue
            }
            let version = macOS.split(separator: ".").compactMap { Int($0) }
            let availableOnTarget = version == deploymentTarget || version.lexicographicallyPrecedes(deploymentTarget)
            XCTAssertTrue(availableOnTarget, "\"\(name)\" needs macOS \(macOS), newer than the 14.4 deployment target")
        }
    }
}
