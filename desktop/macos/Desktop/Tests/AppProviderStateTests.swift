import XCTest

@testable import Omi_Computer

@MainActor
final class AppProviderStateTests: XCTestCase {
  func testIsAppEnabledPrefersLiveProviderStateOverStaleValue() async throws {
    let provider = AppProvider()
    provider.apps = [try makeApp(id: "spotify", enabled: true)]
    let staleApp = try makeApp(id: "spotify", enabled: false)

    XCTAssertTrue(provider.isAppEnabled(staleApp))
  }

  func testIsAppEnabledReadsCategoryFilteredState() async throws {
    let provider = AppProvider()
    provider.filteredApps = [try makeApp(id: "notes", enabled: true)]
    let staleApp = try makeApp(id: "notes", enabled: false)

    XCTAssertTrue(provider.isAppEnabled(staleApp))
  }

  private func makeApp(id: String, enabled: Bool) throws -> OmiApp {
    let json = """
      {
        "id": "\(id)",
        "name": "\(id)",
        "description": "",
        "image": "",
        "category": "other",
        "author": "Omi",
        "capabilities": [],
        "approved": true,
        "private": false,
        "installs": 0,
        "rating_count": 0,
        "is_paid": false,
        "enabled": \(enabled)
      }
      """
    return try JSONDecoder().decode(OmiApp.self, from: Data(json.utf8))
  }
}
