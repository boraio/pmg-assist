import Foundation
import HTTPTypes
import OpenAPIRuntime
import OpenAPIURLSession

/// Everything the app can show after asking a question, one case per screen state.
/// Refusals, errors and "unreachable" stay distinct (UI strategy, section 2).
public enum AskOutcome: Sendable, Equatable {
    case answered(Components.Schemas.AnsweredResponse)
    case refused(Components.Schemas.RefusedResponse)
    /// 422: the question failed validation, for example empty or too long.
    case invalidQuestion
    /// 426: this app version is no longer supported.
    case updateRequired
    /// 429.
    case rateLimited(retryAfterSeconds: Int?)
    /// 500.
    case serverError
    /// 503: a dependency is down. Distinct from a refusal.
    case unavailable(retryAfterSeconds: Int?)
    /// No response at all: offline, timed out, host unreachable.
    case unreachable
    /// A response the contract does not describe, or one that did not decode.
    case unexpected
}

public protocol AskService: Sendable {
    func ask(_ question: String) async -> AskOutcome
}

/// The generator percent-encodes header values, so "ios/0.1.0" goes out as
/// "ios%2F0.1.0", which the contract's pattern (and the API) rejects with 422.
/// This writes the header back unencoded, after the generated code has run.
struct ClientVersionHeader: ClientMiddleware {
    func intercept(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var request = request
        request.headerFields[HTTPField.Name("PMG-Client-Version")!] = PMGAPIInfo.clientVersion
        return try await next(request, body, baseURL)
    }
}

public struct LiveAskService: AskService {
    private let client: Client

    public init(serverURL: URL, transport: any ClientTransport = URLSessionTransport()) {
        client = Client(serverURL: serverURL, transport: transport, middlewares: [ClientVersionHeader()])
    }

    public func ask(_ question: String) async -> AskOutcome {
        let output: Operations.postQuery.Output
        do {
            output = try await client.postQuery(
                headers: .init(PMG_hyphen_Client_hyphen_Version: PMGAPIInfo.clientVersion),
                body: .json(.init(question: question))
            )
        } catch let error as ClientError where error.underlyingError is URLError {
            return .unreachable
        } catch {
            return .unexpected
        }
        switch output {
        case .ok(let ok):
            guard let response = try? ok.body.json else { return .unexpected }
            switch response {
            case .answered(let answered): return .answered(answered)
            case .refused(let refused): return .refused(refused)
            }
        case .unprocessableContent: return .invalidQuestion
        case .upgradeRequired: return .updateRequired
        case .tooManyRequests(let r): return .rateLimited(retryAfterSeconds: r.headers.Retry_hyphen_After)
        case .internalServerError: return .serverError
        case .serviceUnavailable(let r): return .unavailable(retryAfterSeconds: r.headers.Retry_hyphen_After)
        case .undocumented: return .unexpected
        }
    }
}
