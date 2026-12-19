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

    @Test func appBundle_manifest_declaresOnlyTheLinkedUserIDForAppFunctionality() throws {
        let types = try #require(try manifest()["NSPrivacyCollectedDataTypes"] as? [[String: Any]])

        #expect(types.count == 1)
        let userID = try #require(types.first)
        #expect(userID["NSPrivacyCollectedDataType"] as? String == "NSPrivacyCollectedDataTypeUserID")
        #expect(userID["NSPrivacyCollectedDataTypeLinked"] as? Bool == true)
        #expect(userID["NSPrivacyCollectedDataTypeTracking"] as? Bool == false)
        #expect(userID["NSPrivacyCollectedDataTypePurposes"] as? [String]
            == ["NSPrivacyCollectedDataTypePurposeAppFunctionality"])
    }

    @Test func appBundle_manifest_declaresNoRequiredReasonAPIs() throws {
        let apis = try #require(try manifest()["NSPrivacyAccessedAPITypes"] as? [Any])

        #expect(apis.isEmpty)
    }
}
