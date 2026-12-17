"""Contract tests: the running API against docs/api.openapi.yaml.

Every response body is validated against the committed spec's own schemas
(JSON Schema 2020-12, which is what OpenAPI 3.1 schemas are). The Pydantic
models are not trusted to describe the contract; the YAML is.

Run: pytest api/tests -q
"""

from __future__ import annotations

import copy
import sys
from pathlib import Path

import pytest
import yaml
from fastapi.testclient import TestClient
from jsonschema import Draft202012Validator, FormatChecker
from referencing import Registry
from referencing.jsonschema import DRAFT202012

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "api"))

from pmg_api import stub
from pmg_api.main import create_app

SPEC = yaml.safe_load((ROOT / "docs" / "api.openapi.yaml").read_text())
REGISTRY = Registry().with_resource("urn:spec", DRAFT202012.create_resource(SPEC))
HEADERS = {"PMG-Client-Version": "ios/1.0.0"}


def errors(schema_name: str, instance) -> list[str]:
    v = Draft202012Validator(
        {"$ref": f"urn:spec#/components/schemas/{schema_name}"},
        registry=REGISTRY,
        format_checker=FormatChecker(),
    )
    return [f"{list(e.path)}: {e.message}" for e in v.iter_errors(instance)]


def client(**kw) -> TestClient:
    return TestClient(create_app(**kw), raise_server_exceptions=False)


# ------------------------------------------------------------ routes


def test_routes_match_spec_paths():
    app = create_app()
    served = {
        (r.path, m.lower())
        for r in app.routes
        for m in getattr(r, "methods", set())
        if r.path in {"/health", "/v1/query"} or r.path.startswith("/v")
    }
    spec = {(p, m) for p, ops in SPEC["paths"].items() for m in ops}
    assert served == spec


def test_served_openapi_is_the_committed_spec():
    r = client().get("/openapi.json")
    assert r.status_code == 200
    assert r.json() == SPEC


# ------------------------------------------------------------ health


def test_health():
    r = client().get("/health")
    assert r.status_code == 200
    assert errors("Health", r.json()) == []


# ------------------------------------------------------------ query: success


def test_answer_matches_schema():
    r = client().post("/v1/query", json={"question": "water policy?"}, headers=HEADERS)
    assert r.status_code == 200
    body = r.json()
    assert body["outcome"] == "answered"
    assert errors("QueryResponse", body) == []


def test_refusal_is_200_and_matches_schema():
    r = client().post("/v1/query", json={"question": "[refuse] anything"}, headers=HEADERS)
    assert r.status_code == 200
    body = r.json()
    assert body["outcome"] == "refused"
    assert errors("QueryResponse", body) == []


def test_every_citation_id_resolves():
    body = client().post("/v1/query", json={"question": "q"}, headers=HEADERS).json()
    ids = {c["id"] for c in body["citations"]}
    for s in body["answer"]["statements"]:
        assert set(s["citation_ids"]) <= ids


def test_speaker_key_always_present():
    body = client().post("/v1/query", json={"question": "q"}, headers=HEADERS).json()
    for c in body["citations"]:
        assert "speaker" in c["quote"]


def test_response_ids_are_fresh():
    c = client()
    a = c.post("/v1/query", json={"question": "q"}, headers=HEADERS).json()["response_id"]
    b = c.post("/v1/query", json={"question": "q"}, headers=HEADERS).json()["response_id"]
    assert a != b


def test_history_accepted():
    req = {
        "question": "What did they say?",
        "history": [{"question": "Earlier?", "answer_text": "Something.", "cited_record_ids": ["x"]}],
    }
    r = client().post("/v1/query", json=req, headers=HEADERS)
    assert r.status_code == 200


def test_stub_matches_spec_examples():
    """The stub's fictional data is the spec's examples, so the two cannot drift."""
    examples = SPEC["components"]["examples"]
    for name, body in (("Answered", stub.ANSWERED), ("Refused", stub.REFUSED)):
        want = copy.deepcopy(examples[name]["value"])
        want.pop("response_id")
        assert body == want, name

# ------------------------------------------------------------ query: errors


def problem_ok(r, status, code):
    assert r.status_code == status
    assert r.headers["content-type"].startswith("application/problem+json")
    body = r.json()
    assert errors("Problem", body) == []
    assert body["code"] == code
    assert body["status"] == status
    return body


def test_missing_client_version_is_422_problem():
    r = client().post("/v1/query", json={"question": "q"})
    problem_ok(r, 422, "invalid_request")


def test_malformed_client_version_is_422_problem():
    r = client().post("/v1/query", json={"question": "q"}, headers={"PMG-Client-Version": "web/1"})
    problem_ok(r, 422, "invalid_request")


def test_empty_question_is_422_problem():
    r = client().post("/v1/query", json={"question": ""}, headers=HEADERS)
    problem_ok(r, 422, "invalid_request")


def test_question_too_long_is_422_problem():
    r = client().post("/v1/query", json={"question": "x" * 1001}, headers=HEADERS)
    problem_ok(r, 422, "invalid_request")


def test_question_at_limit_is_accepted():
    r = client().post("/v1/query", json={"question": "x" * 1000}, headers=HEADERS)
    assert r.status_code == 200


def test_too_much_history_is_422_problem():
    req = {"question": "q", "history": [{"question": "h"}] * 11}
    r = client().post("/v1/query", json=req, headers=HEADERS)
    problem_ok(r, 422, "invalid_request")


def test_old_client_gets_426_with_minimum():
    r = client(min_client_version="1.2.0").post(
        "/v1/query", json={"question": "q"}, headers={"PMG-Client-Version": "android/1.1.9"}
    )
    body = problem_ok(r, 426, "upgrade_required")
    assert errors("UpgradeRequiredProblem", body) == []
    assert body["minimum_client_version"] == "1.2.0"


def test_minimum_client_is_served():
    r = client(min_client_version="1.2.0").post(
        "/v1/query", json={"question": "q"}, headers={"PMG-Client-Version": "ios/1.2.0"}
    )
    assert r.status_code == 200


def test_version_compare_is_numeric_not_lexical():
    r = client(min_client_version="1.2.0").post(
        "/v1/query", json={"question": "q"}, headers={"PMG-Client-Version": "ios/1.10.0"}
    )
    assert r.status_code == 200


def test_bad_minimum_version_fails_at_startup():
    with pytest.raises(ValueError):
        create_app(min_client_version="1.2")


def test_unhandled_error_is_500_problem_without_detail():
    app = create_app()

    @app.get("/v1/boom")
    def boom():
        raise RuntimeError("secret internals")

    r = TestClient(app, raise_server_exceptions=False).get("/v1/boom")
    body = problem_ok(r, 500, "internal_error")
    assert "secret" not in r.text
    assert "detail" not in body


# ------------------------------------------------------------ nullable objects written inline (ADR 0007)

INLINE_COPIES = [
    ("Record", "committee", "Committee"),
    ("Record", "ministry", "MinistryAtDate"),
    ("Quote", "speaker", "Person"),
]


@pytest.mark.parametrize(("owner", "field", "component"), INLINE_COPIES)
def test_inline_nullable_copy_matches_component(owner, field, component):
    inline = SPEC["components"]["schemas"][owner]["properties"][field]
    original = SPEC["components"]["schemas"][component]
    assert inline["type"] == ["object", "null"]
    assert original["type"] == "object"
    assert inline["required"] == original["required"]
    assert inline["properties"] == original["properties"]


@pytest.mark.parametrize(("owner", "field"), [(owner, field) for owner, field, _ in INLINE_COPIES])
def test_inline_nullable_field_accepts_null_and_rejects_a_bad_object(owner, field):
    schema = {"$ref": f"urn:spec#/components/schemas/{owner}/properties/{field}"}
    v = Draft202012Validator(schema, registry=REGISTRY, format_checker=FormatChecker())
    assert v.is_valid(None)
    assert not v.is_valid({})
