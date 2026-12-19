import Foundation
import Testing

/// The App Store requires `PrivacyInfo.xcprivacy` in the app bundle (keel-ios:tooling-and-release §20.4).
/// The tests run hosted in the app, so `Bundle.main` is the built app.
@Suite struct PrivacyManifestTests {
    private func manifest() throws -> [String: Any] {
        let url = try #require(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let data = try Data(contentsOf: url)
        return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    @Test func appBundle_manifest_declaresNoTracking() throws {
        let manifest = try manifest()

        #expect(manifest["NSPrivacyTracking"] as? Bool == false)
        #expect((manifest["NSPrivacyTrackingDomains"] as? [String])?.isEmpty == true)
    }

    /// The user id is the token `sub` the server stores against device keys; the email and name are what
    /// Keycloak's sign-up page, opened from the app, asks for. Message content is end-to-end encrypted.
    @Test func appBundle_manifest_declaresAccountDataLinkedForAppFunctionalityOnly() throws {
        let types = try #require(try manifest()["NSPrivacyCollectedDataTypes"] as? [[String: Any]])

        #expect(types.compactMap { $0["NSPrivacyCollectedDataType"] as? String } == [
            "NSPrivacyCollectedDataTypeUserID",
            "NSPrivacyCollectedDataTypeEmailAddress",
            "NSPrivacyCollectedDataTypeName"
        ])
        for type in types {
            #expect(type["NSPrivacyCollectedDataTypeLinked"] as? Bool == true)
            #expect(type["NSPrivacyCollectedDataTypeTracking"] as? Bool == false)
            #expect(type["NSPrivacyCollectedDataTypePurposes"] as? [String]
                == ["NSPrivacyCollectedDataTypePurposeAppFunctionality"])
        }
    }

    @Test func appBundle_manifest_declaresNoRequiredReasonAPIs() throws {
        let apis = try #require(try manifest()["NSPrivacyAccessedAPITypes"] as? [Any])

        #expect(apis.isEmpty)
    }
}
