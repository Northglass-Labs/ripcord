import Foundation
import RipcordKit
import Testing
import UIKit
import UserNotifications

@testable import Ripcord

@Suite struct CategoryTests {
    private func categories() throws -> [String: UNNotificationCategory] {
        Dictionary(uniqueKeysWithValues: try AppModel.notificationCategories().map { ($0.identifier, $0) })
    }

    @Test func categories_carry_the_exact_action_options() throws {
        let all = try categories()
        #expect(Set(all.keys) == ["RIPCORD_APPROVE_UNLOCK", "RIPCORD_APPROVE_BIOMETRIC", "RIPCORD_NOTICE"])

        let unlock = try #require(all["RIPCORD_APPROVE_UNLOCK"]).actions
        #expect(unlock.map(\.identifier) == ["approve", "deny"])
        #expect(unlock[0].options == [.authenticationRequired])
        #expect(unlock[1].options == [.authenticationRequired, .destructive])

        let biometric = try #require(all["RIPCORD_APPROVE_BIOMETRIC"]).actions
        #expect(biometric.map(\.identifier) == ["review", "deny"])
        #expect(biometric[0].options == [.foreground])
        #expect(biometric[1].options == [.foreground, .destructive])

        #expect(try #require(all["RIPCORD_NOTICE"]).actions.isEmpty)
    }

    @Test func an_unknown_option_name_throws() {
        #expect(throws: AppModel.UnknownOption(name: "authenticationRequire")) {
            try AppModel.options(["authenticationRequire"])
        }
        #expect(throws: AppModel.UnknownOption(name: "x")) {
            try AppModel.notificationCategories(from: [("C", [("a", "A", ["x"])])])
        }
    }
}

@Suite struct BuildSettingTests {
    @Test func only_sandbox_and_production_are_apns_environments() {
        #expect(RipcordEnvironment.apnsEnvironment("sandbox") == "sandbox")
        #expect(RipcordEnvironment.apnsEnvironment("production") == "production")
        #expect(RipcordEnvironment.apnsEnvironment(nil) == nil)
        #expect(RipcordEnvironment.apnsEnvironment("") == nil)
        #expect(RipcordEnvironment.apnsEnvironment("Production") == nil)
        #expect(RipcordEnvironment.apnsEnvironment("staging") == nil)
    }

    /// A bundle whose Info.plist holds `info`, in a temporary folder.
    private func bundle(_ info: [String: String]) throws -> Bundle {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).bundle")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try (info as NSDictionary).write(to: url.appendingPathComponent("Info.plist"))
        return try #require(Bundle(url: url))
    }

    @MainActor @Test func a_bad_apns_environment_disables_pairing() throws {
        for value in [nil, "", "staging"] {
            var info = ["RipcordRelayURL": "http://127.0.0.1:8788", "RipcordKeychainGroup": "T.group"]
            if let value { info["RipcordApnsEnvironment"] = value }
            let model = AppModel(bundle: try bundle(info))
            #expect(!model.canPair)
            #expect(model.problem == AppModel.misconfiguredMessage)
        }
    }

    @MainActor @Test func an_empty_relay_url_still_says_no_relay() throws {
        let model = AppModel(bundle: try bundle(["RipcordRelayURL": "", "RipcordApnsEnvironment": "sandbox"]))
        #expect(!model.canPair)
        #expect(model.problem == AppModel.noRelayMessage)
    }
}

@Suite struct InfoPlistTests {
    @Test func the_app_explains_why_it_needs_the_camera_and_face_id() throws {
        let info = try #require(Bundle.main.infoDictionary)
        let camera = try #require(info["NSCameraUsageDescription"] as? String)
        let faceID = try #require(info["NSFaceIDUsageDescription"] as? String)
        #expect(!camera.isEmpty)
        #expect(!faceID.isEmpty)
    }
}

@MainActor @Suite struct ShownRequestTests {
    /// Whether showing `id` counts as one request taking the place of another.
    private func replaces(_ model: AppModel, _ id: String?) -> Bool {
        var replaced = false
        model.show(itemID: id, replaced: { replaced = true })
        return replaced
    }

    @Test func only_a_request_that_takes_the_place_of_another_is_announced() {
        let model = AppModel(fixture: .inboxMixed)
        #expect(!replaces(model, "a"), "pushed on the inbox")
        #expect(model.route == ["a"])
        #expect(!replaces(model, "a"), "already open")
        #expect(replaces(model, "b"), "in the place of the open one")
        #expect(model.route == ["b"])
        #expect(!replaces(model, nil), "back to the inbox")
        #expect(model.route.isEmpty)
    }

    /// What a person sees of a request decides whether a notification has to say how their answer ended.
    @Test func a_request_is_in_sight_only_while_its_own_screen_is() {
        let model = AppModel(fixture: .inboxMixed)
        model.show(itemID: "a")
        #expect(model.place(of: "a", in: .active) == .request)
        #expect(model.place(of: "a", in: .inactive) == .request, "Face ID is asking")
        #expect(model.place(of: "a", in: .background) == .away)
        #expect(model.place(of: "b", in: .active) == .elsewhere, "another request is open")
        model.show(itemID: nil)
        #expect(model.place(of: "a", in: .active) == .elsewhere, "back in the inbox")
        #expect(model.place(of: "a", in: .background) == .away)
    }
}
