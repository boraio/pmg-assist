import Foundation
import Testing
import Yams
@testable import PMGAPI

/// The contract's own example responses, read from docs/api.openapi.yaml so these
/// tests cannot drift from the spec.
private func specExample(_ name: String) throws -> [String: Any] {
    let spec = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // PMGAPITests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // PMGAPI
        .deletingLastPathComponent()  // ios
        .deletingLastPathComponent()  // repo root
        .appendingPathComponent("docs/api.openapi.yaml")
    let root = try #require(try Yams.load(yaml: String(contentsOf: spec, encoding: .utf8)) as? [String: Any])
    let components = try #require(root["components"] as? [String: Any])
    let examples = try #require(components["examples"] as? [String: Any])
    let example = try #require(examples[name] as? [String: Any])
    return try #require(example["value"] as? [String: Any])
}

private func decode(_ object: [String: Any]) throws -> Components.Schemas.QueryResponse {
    let data = try JSONSerialization.data(withJSONObject: object)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(Components.Schemas.QueryResponse.self, from: data)
}

@Test func answeredExampleDecodes() throws {
    guard case .answered(let answered) = try decode(specExample("Answered")) else {
        Issue.record("expected an answer")
        return
    }
    #expect(answered.answer.statements.count == 2)
    let citation = try #require(answered.citations.first)
    #expect(citation.record.committee?.name == "Portfolio Committee on Water and Sanitation")
    #expect(citation.record.ministry?.as_of == "2026-09-10")
    #expect(citation.quote.speaker?.name == "Example Person A")
    let ids = Set(answered.citations.map(\.id))
    for statement in answered.answer.statements {
        #expect(!statement.citation_ids.isEmpty)
        #expect(Set(statement.citation_ids).isSubset(of: ids))
    }
}

@Test func refusedExampleDecodes() throws {
    guard case .refused(let refused) = try decode(specExample("Refused")) else {
        Issue.record("expected a refusal")
        return
    }
    #expect(refused.refusal.reason == "insufficient_evidence")
    #expect(!refused.refusal.message.isEmpty)
}

@Test func nullSpeakerCommitteeAndMinistryDecode() throws {
    var example = try specExample("Answered")
    var citations = try #require(example["citations"] as? [[String: Any]])
    var record = try #require(citations[0]["record"] as? [String: Any])
    var quote = try #require(citations[0]["quote"] as? [String: Any])
    record["committee"] = NSNull()
    record["ministry"] = NSNull()
    quote["speaker"] = NSNull()
    citations[0]["record"] = record
    citations[0]["quote"] = quote
    example["citations"] = citations
    guard case .answered(let answered) = try decode(example) else {
        Issue.record("expected an answer")
        return
    }
    let citation = try #require(answered.citations.first)
    #expect(citation.record.committee == nil)
    #expect(citation.record.ministry == nil)
    #expect(citation.quote.speaker == nil)
}
