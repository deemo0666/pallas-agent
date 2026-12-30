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

    func testPrimaryIconAndLaunchMark() throws {
        let app = Bundle.main
        let icons = try XCTUnwrap(app.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any])
        let primary = try XCTUnwrap(icons["CFBundlePrimaryIcon"] as? [String: Any])
        XCTAssertEqual(primary["CFBundleIconName"] as? String, "AppIcon")
        XCTAssertNil(icons["CFBundleAlternateIcons"])
        let launch = try XCTUnwrap(app.object(forInfoDictionaryKey: "UILaunchScreen") as? [String: Any])
        XCTAssertEqual(launch["UIImageName"] as? String, "LaunchMark")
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
