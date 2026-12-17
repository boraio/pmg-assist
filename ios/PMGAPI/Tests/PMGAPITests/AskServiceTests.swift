import Foundation
import HTTPTypes
import OpenAPIRuntime
import Testing
@testable import PMGAPI

/// Answers every request with a fixed response, without any network. Requests
/// without the PMG-Client-Version header get a status the contract doesn't describe.
private struct FakeTransport: ClientTransport {
    var status = 200
    var contentType = "application/problem+json"
    var responseBody = ""
    var retryAfter: String?
    var failure: URLError?

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        if let failure { throw failure }
        guard request.headerFields[HTTPField.Name("PMG-Client-Version")!] == PMGAPIInfo.clientVersion else {
            return (HTTPResponse(status: .init(code: 499)), nil)
        }
        var fields = HTTPFields()
        fields[.contentType] = contentType
        if let retryAfter { fields[HTTPField.Name("Retry-After")!] = retryAfter }
        return (HTTPResponse(status: .init(code: status), headerFields: fields), HTTPBody(responseBody))
    }
}

private func ask(_ transport: FakeTransport) async -> AskOutcome {
    await LiveAskService(serverURL: URL(string: "http://example.invalid")!, transport: transport).ask("test")
}

private func problem(_ status: Int, _ code: String, extra: String = "") -> String {
    #"{"type": "about:blank", "title": "x", "status": \#(status), "code": "\#(code)"\#(extra)}"#
}

private func exampleJSON(_ name: String) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: try specExample(name)), as: UTF8.self)
}

@Test func answerIsMappedAndTheVersionHeaderIsSent() async throws {
    let outcome = await ask(.init(contentType: "application/json", responseBody: try exampleJSON("Answered")))
    guard case .answered(let answered) = outcome else {
        Issue.record("expected an answer, got \(outcome)")
        return
    }
    #expect(answered.answer.statements.count == 2)
}

@Test func refusalIsMapped() async throws {
    let outcome = await ask(.init(contentType: "application/json", responseBody: try exampleJSON("Refused")))
    guard case .refused(let refused) = outcome else {
        Issue.record("expected a refusal, got \(outcome)")
        return
    }
    #expect(refused.refusal.reason == "insufficient_evidence")
}

@Test func invalidQuestion() async {
    #expect(await ask(.init(status: 422, responseBody: problem(422, "invalid_request"))) == .invalidQuestion)
}

@Test func updateRequired() async {
    let body = problem(426, "upgrade_required", extra: #", "minimum_client_version": "1.2.0""#)
    #expect(await ask(.init(status: 426, responseBody: body)) == .updateRequired)
}

@Test func rateLimitedCarriesRetryAfter() async {
    let fake = FakeTransport(status: 429, responseBody: problem(429, "rate_limited"), retryAfter: "30")
    #expect(await ask(fake) == .rateLimited(retryAfterSeconds: 30))
}

@Test func serverError() async {
    #expect(await ask(.init(status: 500, responseBody: problem(500, "internal_error"))) == .serverError)
}

@Test func unavailableCarriesRetryAfter() async {
    let fake = FakeTransport(status: 503, responseBody: problem(503, "unavailable"), retryAfter: "60")
    #expect(await ask(fake) == .unavailable(retryAfterSeconds: 60))
}

@Test func undocumentedStatusIsUnexpected() async {
    let fake = FakeTransport(status: 404, contentType: "application/json", responseBody: #"{"detail": "Not Found"}"#)
    #expect(await ask(fake) == .unexpected)
}

@Test func garbledAnswerIsUnexpected() async {
    #expect(await ask(.init(contentType: "application/json", responseBody: "not json")) == .unexpected)
}

@Test func noNetworkIsUnreachable() async {
    #expect(await ask(.init(failure: URLError(.notConnectedToInternet))) == .unreachable)
}
