# 0007 — Nullable object fields are written inline in the spec, for the Swift client generator

- Status: Accepted (2026-12-17)
- Date: 2026-12-17
- Milestone: 0 (clients)

## Context

- `docs/api.openapi.yaml` (OpenAPI 3.1) had three object fields that are
  present but may be null: `Record.committee`, `Record.ministry` and
  `Quote.speaker`. Each was written `oneOf: [{$ref: ...}, {type: 'null'}]`,
  which is valid OpenAPI 3.1.
- PROJECT.md requires client model types to be generated from the spec. The
  iOS client uses Apple's Swift OpenAPI Generator (1.14.4 resolved on
  2026-12-17). It warns `Schema "null" is not supported ... skipping` and leaves
  all three properties out of the generated types. Decoding still succeeds, so
  nothing fails visibly, but the app could never show a record's committee or
  ministry, or a quote's speaker. The generator's issue #906 describes the same
  limitation for `anyOf`.
- Measured on the owner's Mac (2026-12-17) with a scratch spec holding the same
  field written four ways:
  - `oneOf [$ref, null]` and `anyOf [$ref, null]`: dropped.
  - `$ref` with `type: [object, 'null']` beside it: kept as an optional
    property, but under JSON Schema 2020-12 the two keywords both apply, so
    null fails the referenced object's `type: object`. The contract tests
    (`api/tests/test_contract.py`, Draft 2020-12) would reject every null.
  - The object written inline as `type: [object, 'null']` with its `required`
    and `properties`: valid under Draft 2020-12 (null is accepted, a malformed
    object is rejected), kept by the generator as an optional nested type, and
    decoded correctly from both null and an object.

## Decision

1. The three fields are written inline as `type: [object, 'null']` with the
   `required` and `properties` of `Committee`, `MinistryAtDate` and `Person`.
   Their meaning is unchanged: the field is an object of that shape, or null.
2. The component schemas stay and remain the source of truth. A contract test
   asserts each inline copy has the same `required` and `properties` as its
   component, and that each field accepts null and rejects a malformed object.
3. Any new nullable object field follows the same rule.
4. When the generator supports a null branch in `oneOf` (issue #906), the
   fields go back to the `$ref` form and this record is superseded.

## Consequences

- The wire format and the API do not change: same JSON, same Pydantic models,
  same served spec apart from these three fields' spelling. `info.version`
  stays 1.0.0.
- In Swift, these fields are nested payload types generated per field, not
  `Components.Schemas.Committee` and friends. Client code maps them.
- The Android client's generator must be checked against the same spec when
  it is chosen.
