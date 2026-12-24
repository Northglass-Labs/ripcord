import SwiftUI
import Testing
import UIKit

@testable import Ripcord

@MainActor @Suite struct AppearanceTests {
    /// The scene carries the choice, so the window and what is presented in it (sheets, alerts, menus) have it too. Set
    /// on the window alone, a sheet draws the right colours but Apple's audit resolves its title's in the other
    /// appearance and fails its contrast.
    @Test func the_scene_takes_the_choice_and_every_change_of_it() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let isChosen = { scene.traitOverrides.contains(UITraitUserInterfaceStyle.self) }
        let host = UIHostingController(rootView: Text("Ripcord").appearance(.dark))
        window.rootViewController = host
        window.isHidden = false
        window.layoutIfNeeded()
        #expect(isChosen() && scene.traitCollection.userInterfaceStyle == .dark)
        #expect(window.traitCollection.userInterfaceStyle == .dark)
        host.rootView = Text("Ripcord").appearance(.light)
        window.layoutIfNeeded()
        #expect(isChosen() && scene.traitCollection.userInterfaceStyle == .light)
        #expect(window.traitCollection.userInterfaceStyle == .light)
        // Back to following the iPhone, also after a choice.
        host.rootView = Text("Ripcord").appearance(.system)
        window.layoutIfNeeded()
        #expect(!isChosen())
        window.isHidden = true
    }

    @Test func every_choice_has_its_own_word_and_symbol() {
        #expect(Appearance.allCases.map(\.word) == ["System", "Light", "Dark"])
        #expect(Set(Appearance.allCases.map(\.symbol)).count == 3)
    }
}
