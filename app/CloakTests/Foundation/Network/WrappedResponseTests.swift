import Testing
import Foundation
import GRDB
@testable import Cloak

@Suite struct WrappedResponseTests {
    private struct Item: Decodable, Equatable { let name: String }

    @Test func successReply_dataIsReturned_unknownFieldsIgnored() throws {
        let body = Data(#"{"data":{"name":"a","extra":1},"errors":null,"traceId":"t1","more":true}"#.utf8)
        #expect(try WrappedResponse<Item>.data(from: body) == Item(name: "a"))
    }

    @Test func replyWithoutData_throwsStatusErrorWithCodesAndTraceId() throws {
        let body = Data(#"{"data":null,"errors":[{"code":"NOT_FOUND","message":"x"}],"traceId":"t2"}"#.utf8)
        #expect(throws: HTTPStatusError(status: 200, codes: ["NOT_FOUND"], traceId: "t2")) {
            try WrappedResponse<Item>.data(from: body)
        }
    }

    @Test func errorBody_codesAndTraceIdAreRead() {
        let json = #"{"data":null,"errors":[{"code":"A","message":"m","field":"f"},{"code":"B"}],"traceId":"t3"}"#
        let body = Data(json.utf8)
        let error = HTTPStatusError(status: 400, body: body)
        #expect(error == HTTPStatusError(status: 400, codes: ["A", "B"], traceId: "t3"))
    }

    @Test func errorBodyWithData_codesAndTraceIdAreRead() {
        let body = Data(#"{"data":{"anything":1},"errors":[{"code":"C"}],"traceId":"t4"}"#.utf8)
        #expect(HTTPStatusError(status: 409, body: body).traceId == "t4")
    }

    @Test func nonEnvelopeBody_keepsStatusOnly() {
        let error = HTTPStatusError(status: 502, body: Data("<html>Bad gateway</html>".utf8))
        #expect(error == HTTPStatusError(status: 502))
    }
}

@Suite struct LogKindTests {
    @Test func statusError_labelCarriesStatusCodesAndTraceId() {
        let error = HTTPStatusError(status: 404, codes: ["NOT_FOUND", "X"], traceId: "abc")
        #expect(Log.kind(of: error) == "http status=404 codes=NOT_FOUND,X traceId=abc")
    }

    @Test func statusErrorWithoutEnvelope_labelUsesDashes() {
        #expect(Log.kind(of: HTTPStatusError(status: 502)) == "http status=502 codes=- traceId=-")
    }

    @Test func lookupError_labelIsItsCase_withCodeAndTraceIdWhenRejected() {
        #expect(Log.kind(of: UserLookupError.offline) == "lookup case=offline")
        #expect(Log.kind(of: UserLookupError.unauthorized) == "lookup case=unauthorized")
        #expect(Log.kind(of: UserLookupError.rejected(code: "INVALID_HANDLE", traceId: "t9"))
            == "lookup case=rejected code=INVALID_HANDLE traceId=t9")
        #expect(Log.kind(of: UserLookupError.rejected(code: nil, traceId: nil))
            == "lookup case=rejected code=- traceId=-")
    }

    @Test func signInError_logsTheCaseName() {
        #expect(Log.kind(of: SignInError.unavailable) == "signIn case=unavailable")
    }

    @Test func urlError_labelIsItsCode() {
        #expect(Log.kind(of: URLError(.notConnectedToInternet)) == "url code=-1009")
    }

    @Test func databaseError_labelIsItsResultCode_notItsSQL() {
        let error = DatabaseError(
            resultCode: .SQLITE_CONSTRAINT, message: "x", sql: "INSERT INTO t VALUES ('secret')")
        #expect(Log.kind(of: error) == "sqlite code=19")
    }

    @Test func decodingError_labelIsItsCaseOnly_notItsContext() throws {
        let missing = #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(MessageEnvelope.self, from: Data(#"{"toSub":"bob@example.com"}"#.utf8))
        }
        #expect(Log.kind(of: try #require(missing)) == "decoding case=keyNotFound")
        let corrupt = #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(MessageEnvelope.self, from: Data("bob@example.com".utf8))
        }
        #expect(Log.kind(of: try #require(corrupt)) == "decoding case=dataCorrupted")
    }

    @Test func fileError_labelIsItsCode_notItsPath() throws {
        let name = "user@example.com-\(UUID().uuidString)"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let missing = #expect(throws: (any Error).self) { try FileManager.default.removeItem(at: file) }
        let error = try #require(missing)
        try #require(String(describing: error).contains(name))

        let label = Log.kind(of: error)

        #expect(label == "cocoa code=\(CocoaError.fileNoSuchFile.rawValue)")
        #expect(!label.contains(name))
    }

    @Test func otherError_labelIsItsTypeOnly() {
        struct SecretBearingError: Error, LocalizedError {
            var errorDescription: String? { "contains user@example.com" }
        }
        #expect(Log.kind(of: SecretBearingError()) == "type=SecretBearingError")
    }
}
