import Testing

@testable import Ripcord

@Suite struct AboutTests {
    @Test func site_links_point_at_getripcord_app() {
        let links = SiteLink.allCases
        #expect(links.map(\.url.absoluteString) == [
            "https://getripcord.app/privacy", "https://getripcord.app/security", "https://getripcord.app/support",
        ])
        #expect(links.map(\.title) == ["Privacy Policy", "Security", "Support"])
        #expect(links.map(\.identifier) == ["about-privacy-policy", "about-security", "about-support"])
    }
}
