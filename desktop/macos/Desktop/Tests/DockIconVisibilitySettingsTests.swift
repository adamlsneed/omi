import AppKit
import XCTest

@testable import Omi_Computer

final class DockIconVisibilitySettingsTests: XCTestCase {
  private func makeDefaults() throws -> UserDefaults {
    let suite = "DockIconVisibilitySettingsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    return defaults
  }

  func testDefaultsToShowingDockIcon() throws {
    let defaults = try makeDefaults()
    let settings = DockIconVisibilitySettings(defaults: defaults)

    XCTAssertFalse(settings.hidesDockIcon)
  }

  func testPersistsHiddenDockIconPreference() throws {
    let defaults = try makeDefaults()
    var settings = DockIconVisibilitySettings(defaults: defaults)

    settings.hidesDockIcon = true

    XCTAssertTrue(defaults.bool(forKey: DockIconVisibilitySettings.hideDockIconKey))
    XCTAssertTrue(DockIconVisibilitySettings(defaults: defaults).hidesDockIcon)
  }

  func testActivationPolicyMatchesPreference() {
    XCTAssertEqual(DockIconVisibilitySettings.activationPolicy(hidesDockIcon: false), .regular)
    XCTAssertEqual(DockIconVisibilitySettings.activationPolicy(hidesDockIcon: true), .accessory)
  }

  func testSettingsSearchIncludesDockIconSetting() {
    let item = SettingsSearchItem.allSearchableItems.first { $0.settingId == "general.dockicon" }

    XCTAssertEqual(item?.name, "Dock Icon")
    XCTAssertEqual(item?.section, .general)
  }
}
