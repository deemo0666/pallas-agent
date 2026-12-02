import XCTest
@testable import PallasCore

final class BundleConfigurationTests: XCTestCase {
    func testWidgetUsesAppVersionAndBuild() throws {
        let app = Bundle.main
        let plugIns = try XCTUnwrap(app.builtInPlugInsURL)
        let widget = try XCTUnwrap(Bundle(url: plugIns.appendingPathComponent("PallasCoreWidgets.appex")))
        for key in ["CFBundleShortVersionString", "CFBundleVersion"] {
            let value = try XCTUnwrap(app.object(forInfoDictionaryKey: key) as? String)
            XCTAssertFalse(value.isEmpty)
            XCTAssertEqual(widget.object(forInfoDictionaryKey: key) as? String, value)
        }
    }

    @MainActor
    func testEverySelectableAlternateIconIsInTheBundle() throws {
        let icons = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any])
        let alternatives = try XCTUnwrap(icons["CFBundleAlternateIcons"] as? [String: Any])
        let selectable = ThemeAppIconPicker.icons.map(\.0).filter { $0 != "AppIcon" }
        XCTAssertEqual(Set(alternatives.keys), Set(selectable))
    }

    func testShareLinksUseARegisteredScheme() throws {
        let app = Bundle.main
        let types = try XCTUnwrap(app.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]])
        let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        XCTAssertTrue(schemes.contains(try XCTUnwrap(app.bundleIdentifier)))
        let plugin = HostMarketPlugin(name: "example-plugin", title: "Fixture", summary: nil, author: nil, category: nil,
                                      featured: false, webOnly: false, version: "1", spec: "example-plugin", registry: nil,
                                      homepage: nil, repository: nil, haystack: "")
        let market = PluginShareCode.shareURL(plugin)
        XCTAssertTrue(schemes.contains(try XCTUnwrap(market.scheme)))
        XCTAssertEqual(PluginShareCode.link(market), .market(plugin.name))
        let code = try ShareCodec.encode(["v": 1, "kind": "profile"])
        let profile = try XCTUnwrap(URL(string: "dshlocal://share/profile?p=" + code))
        XCTAssertTrue(schemes.contains(try XCTUnwrap(profile.scheme)))
        XCTAssertEqual(try ShareCodec.code(in: profile.absoluteString), code)
    }
}
