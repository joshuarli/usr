#!/usr/bin/env python3

import importlib.util
import importlib.machinery
import http.server
import io
import json
import os
import socket
import ssl
import subprocess
import sys
import threading
import unittest
from typing import Any
from unittest import mock
import urllib.error
from pathlib import Path


ROOT = Path(__file__).resolve().parents[3]
SRC = ROOT / "tools/decide/src/decide.py"
SHIM = ROOT / "dotfiles/base/.local/bin/decide"
SPEC = importlib.util.spec_from_file_location("decide", SRC)
assert SPEC is not None
DECIDE = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
sys.modules[SPEC.name] = DECIDE
SPEC.loader.exec_module(DECIDE)


def sample_request() -> dict[str, Any]:
    return {
        "state": {"ticket": "checkout errors"},
        "questions": {
            "urgent": {
                "type": "noul",
                "instructions": "Is this urgent?",
                "criteria": {"true": "Blocks checkout", "false": "Minor issue"},
            },
            "team": {
                "type": "choice",
                "instructions": "Which team should respond?",
                "criteria": {"billing": "Payments", "technical": None},
            },
            "severity": {
                "type": "score",
                "instructions": {"question": "Rate the impact"},
                "criteria": ["Minor", "Major"],
            },
        },
    }



def sample_route_brief(**changes):
    brief = {
        "objective": "Repair a synthetic flaky runner test without weakening its assertions.",
        "mode": "write",
        "scope": ["runner integration tests", "runner lifecycle"],
        "evidence": [{
            "observation": "The synthetic test times out on a runner join intermittently.",
            "source": "synthetic-fixture:test_runner_join",
        }],
        "unknowns": ["Whether the timeout is a race or environment instability."],
        "method": "partial",
        "acceptance": ["Reproduce the failure and pass the exact regression after the fix."],
        "constraints": ["Do not silence failures or increase the test timeout."],
        "risk": "moderate",
    }
    brief.update(changes)
    return brief


def sample_result(request, model="clef-flash") -> dict[str, Any]:
    answers = {}
    for question_id, question in request["questions"].items():
        if question["type"] == "noul":
            answers[question_id] = {"type": "noul", "noul": 0.8}
        elif question["type"] == "choice":
            options = list(question["criteria"])
            probabilities = {options[0]: 0.7, options[1]: 0.3}
            answers[question_id] = {
                "type": "choice",
                "choice": options[0],
                "probabilities": probabilities,
                "confidence": 0.7,
            }
        else:
            answers[question_id] = {
                "type": "score",
                "score": 0.3,
                "legend": {"0": "Minor", "1": "Major"},
                "probabilities": {"0": 0.7, "1": 0.3},
                "confidence": 0.7,
            }
    return {
        "model": model,
        "answers": answers,
        "usage": {"input_tokens": 32, "output_tokens": 12},
    }


def envelope(result, success=True, errors=None):
    return json.dumps(
        {
            "success": success,
            "errors": errors or [],
            "messages": [],
            "result": result,
        }
    ).encode()


def sample_eval_case(
    case_id,
    source_group,
    expected_tier="worker",
    acceptable_tiers=None,
    prediction=None,
    split="development",
    existing_choice="mechanic",
) -> dict[str, Any]:
    case = {
        "case_id": case_id,
        "source_group": source_group,
        "split": split,
        "state": {"synthetic": case_id},
        "question": {
            "type": "choice",
            "instructions": "Choose the appropriate orchestration tier.",
            "criteria": {tier: tier for tier in DECIDE.EVAL_TIERS},
        },
    }
    if expected_tier is not None:
        case["expected_tier"] = expected_tier
    if acceptable_tiers is not None:
        case["acceptable_tiers"] = acceptable_tiers
    if existing_choice is not None:
        case["existing_choice"] = existing_choice
    if prediction is not None:
        case["prediction"] = prediction
    return case


def recorded_prediction(status, tier=None, confidence=None, **metadata):
    prediction = {"status": status}
    if tier is not None:
        prediction["tier"] = tier
    if confidence is not None:
        prediction["confidence"] = confidence
    prediction.update(metadata)
    return prediction


def eval_jsonl(*cases):
    return b"\n".join(
        json.dumps(case, separators=(",", ":")).encode() for case in cases
    ) + b"\n"


class DecideTests(unittest.TestCase):
    def setUp(self):
        self.request = sample_request()
        self.env = {
            "CLOUDFLARE_ACCOUNT_ID": "a" * 32,
            "CLOUDFLARE_API_TOKEN": "test-secret-value",
        }

    def response(self, result=None, status=200, body=None):
        return DECIDE.HttpResponse(
            status,
            body if body is not None else envelope(result or sample_result(self.request)),
        )

    def test_valid_request_supports_every_documented_question_type(self):
        self.assertEqual(DECIDE.validate_request(self.request), self.request)

    def test_request_rejects_unknown_fields_media_invalid_ids_and_models(self):
        cases = []
        extra = sample_request()
        extra["images"] = []
        cases.append(extra)
        bad_id = sample_request()
        bad_id["questions"]["bad/id"] = bad_id["questions"].pop("urgent")
        cases.append(bad_id)
        bad_question = sample_request()
        bad_question["questions"]["urgent"]["extra"] = True
        cases.append(bad_question)
        bad_choice = sample_request()
        bad_choice["questions"]["team"]["criteria"] = {"only": "One"}
        cases.append(bad_choice)
        bad_score = sample_request()
        bad_score["questions"]["severity"]["criteria"] = ["Only one"]
        cases.append(bad_score)
        for index, value in enumerate(cases):
            with self.assertRaises(DECIDE.InvalidInput, msg="invalid request case %d" % (index,)):
                DECIDE.validate_request(value)
        with self.assertRaises(DECIDE.InvalidInput):
            DECIDE.parse_model("@cf/cloudflare/clef-flash")

    def test_input_rejects_nonfinite_values_duplicate_keys_and_excess_nesting(self):
        with self.assertRaises(DECIDE.InvalidInput):
            DECIDE.parse_request_bytes(b'{"state":NaN,"questions":{}}')
        with self.assertRaises(DECIDE.InvalidInput):
            DECIDE.parse_request_bytes(b'{"state":"a","state":"b","questions":{}}')
        nested = {"value": None}
        for _ in range(DECIDE.MAX_JSON_DEPTH + 2):
            nested = {"value": nested}
        with self.assertRaises(DECIDE.InvalidInput):
            DECIDE.validate_request({"state": nested, "questions": {"q": {"type": "noul", "instructions": "q"}}})
        with self.assertRaises(DECIDE.InvalidInput):
            DECIDE.parse_request_bytes(b" " * (DECIDE.MAX_REQUEST_BYTES + 1))

    def test_input_accepts_unicode_scalars_and_rejects_unpaired_surrogates(self):
        unicode_request = (
            b'{"state":"caf\xc3\xa9 \\ud83d\\ude00","questions":{"q":'
            b'{"type":"noul","instructions":"Is this true?"}}}'
        )
        request = DECIDE.parse_request_bytes(unicode_request)
        self.assertEqual(request["state"], "café 😀")
        serialized = []
        outcome = DECIDE.run_decision(
            request,
            env=self.env,
            transport=lambda url, headers, body, timeout: (
                serialized.append(body.decode("utf-8"))
                or DECIDE.HttpResponse(200, envelope(sample_result(request)))
            ),
        )
        self.assertEqual(outcome["status"], "ok")
        self.assertIn("café 😀", serialized[0])

        for escaped in (b"\\ud800", b"\\udfff"):
            data = b'{"state":"' + escaped + b'","questions":{"q":' + (
                b'{"type":"noul","instructions":"Is this true?"}}}'
            )
            with self.assertRaises(DECIDE.InvalidInput, msg="escaped surrogate %r is rejected" % (escaped,)):
                DECIDE.parse_request_bytes(data)

        with self.assertRaises(DECIDE.InvalidInput):
            DECIDE.parse_request_bytes(
                b'{"state":"safe","questions":{"q":{"type":"noul",'
                b'"instructions":"\xff"}}}'
            )

    def test_jsonl_evaluation_rejects_surrogates_and_malformed_utf8(self):
        case = sample_eval_case(
            "unicode", "synthetic-unicode", prediction=recorded_prediction("ok", "worker")
        )
        case["state"] = "\ud800"
        with self.assertRaises(DECIDE.InvalidInput):
            DECIDE.load_eval_cases(eval_jsonl(case))

        case["state"] = "sensitive-state"
        malformed = eval_jsonl(case).replace(b'"sensitive-state"', b'"\xff"')
        with self.assertRaises(DECIDE.InvalidInput):
            DECIDE.load_eval_cases(malformed)

    def test_cli_malformed_unicode_has_one_safe_invalid_result(self):
        env = dict(os.environ)
        env.pop("CLOUDFLARE_ACCOUNT_ID", None)
        env.pop("CLOUDFLARE_API_TOKEN", None)
        inputs = (
            b'{"state":"private \\ud800","questions":{"q":'
            b'{"type":"noul","instructions":"Is this true?"}}}',
            b'{"state":"private \\udfff","questions":{"q":'
            b'{"type":"noul","instructions":"Is this true?"}}}',
            b'{"state":"private \xff","questions":{"q":'
            b'{"type":"noul","instructions":"Is this true?"}}}',
        )
        for data in inputs:
            step = "surrogate input of %d bytes is rejected without leaking" % (len(data),)
            process = subprocess.run(
                [sys.executable, "-I", str(SHIM)],
                env=env,
                input=data,
                capture_output=True,
                check=False,
            )
            self.assertEqual(process.returncode, 2, step)
            self.assertEqual(len(process.stdout.splitlines()), 1, step)
            self.assertEqual(json.loads(process.stdout)["status"], "invalid", step)
            self.assertNotIn(b"private", process.stdout + process.stderr, step)
            self.assertEqual(process.stderr, b"", step)

    def test_input_rejects_unhashable_question_types_and_null_criteria(self):
        with self.assertRaises(DECIDE.InvalidInput):
            DECIDE.parse_request_bytes(
                b'{"state":"safe","questions":{"q":{"type":[],"instructions":"q"}}}'
            )
        with self.assertRaises(DECIDE.InvalidInput):
            DECIDE.validate_request(
                {
                    "state": "safe",
                    "questions": {"q": {"type": "noul", "instructions": "q", "criteria": None}},
                }
            )
        with self.assertRaises(DECIDE.InvalidInput):
            DECIDE.parse_model([])

    def test_valid_provider_result_preserves_all_question_types_and_usage(self):
        result = sample_result(self.request)
        self.assertEqual(DECIDE.validate_result(self.request, "clef-flash", result), result)

    def test_provider_result_rejects_missing_extra_wrong_id_type_model_and_probabilities(self):
        result = sample_result(self.request)
        invalid_results = []
        missing = sample_result(self.request)
        del missing["answers"]["team"]
        invalid_results.append(missing)
        extra = sample_result(self.request)
        extra["answers"]["unexpected"] = {"type": "noul", "noul": 0.4}
        invalid_results.append(extra)
        wrong_id = sample_result(self.request)
        wrong_id["answers"]["other"] = wrong_id["answers"].pop("urgent")
        invalid_results.append(wrong_id)
        wrong_type = sample_result(self.request)
        wrong_type["answers"]["team"]["type"] = "noul"
        invalid_results.append(wrong_type)
        wrong_model = sample_result(self.request, "clef")
        invalid_results.append(wrong_model)
        bad_choice = sample_result(self.request)
        bad_choice["answers"]["team"]["choice"] = "unknown"
        invalid_results.append(bad_choice)
        bad_distribution = sample_result(self.request)
        bad_distribution["answers"]["team"]["probabilities"] = {"billing": 0.4, "technical": 0.4}
        invalid_results.append(bad_distribution)
        bad_score = sample_result(self.request)
        bad_score["answers"]["severity"]["score"] = 2
        invalid_results.append(bad_score)
        bad_usage = sample_result(self.request)
        bad_usage["usage"]["input_tokens"] = -1
        invalid_results.append(bad_usage)
        nonfinite = sample_result(self.request)
        nonfinite["answers"]["urgent"]["noul"] = float("nan")
        invalid_results.append(nonfinite)
        for index, candidate in enumerate(invalid_results):
            with self.assertRaises(DECIDE.InvalidProviderResponse, msg="invalid result case %d" % (index,)):
                DECIDE.validate_result(self.request, "clef-flash", candidate)
        self.assertIsNotNone(result)

    def test_provider_result_rejects_wrong_choice_type_and_unbounded_numbers(self):
        wrong_choice = sample_result(self.request)
        wrong_choice["answers"]["team"]["choice"] = ["billing"]
        with self.assertRaises(DECIDE.InvalidProviderResponse):
            DECIDE.validate_result(self.request, "clef-flash", wrong_choice)
        huge_score = sample_result(self.request)
        huge_score["answers"]["severity"]["score"] = 10**4000
        with self.assertRaises(DECIDE.InvalidProviderResponse):
            DECIDE.validate_result(self.request, "clef-flash", huge_score)

    def test_provider_response_with_unpaired_surrogate_is_unavailable(self):
        result = sample_result(self.request)
        result["answers"]["severity"]["legend"]["0"] = "\ud800"
        outcome = DECIDE.run_decision(
            self.request,
            env=self.env,
            transport=lambda *args: DECIDE.HttpResponse(200, envelope(result)),
        )
        self.assertEqual(outcome, {"status": "unavailable", "reason": "invalid_provider_response"})
        self.assertNotIn("\\ud800", json.dumps(outcome))
        output = io.StringIO()
        DECIDE.print_json(outcome, output)
        self.assertEqual(len(output.getvalue().splitlines()), 1)
        self.assertEqual(json.loads(output.getvalue()), outcome)

    def test_http_redirect_does_not_read_response_body(self):
        body = mock.Mock()
        body.read.side_effect = AssertionError("redirect body must not be read")
        headers: Any = {}
        error = urllib.error.HTTPError("https://example.invalid", 302, "Found", headers, body)
        opener = mock.Mock()
        opener.open.side_effect = error
        with mock.patch.object(DECIDE.urllib.request, "build_opener", return_value=opener):
            response = DECIDE.http_post(
                "https://example.invalid", {"Authorization": "Bearer test"}, b"{}", 1
            )
        self.assertEqual(response, DECIDE.HttpResponse(302, b""))
        body.read.assert_not_called()

    def test_http_redirect_does_not_forward_authorization_or_change_cli_output(self):
        origin_authorization = []
        destination_requests = []

        class DestinationHandler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                destination_requests.append(("GET", self.headers.get("Authorization")))
                self.send_response(200)
                self.send_header("Content-Length", "0")
                self.end_headers()

            def do_POST(self):
                destination_requests.append(("POST", self.headers.get("Authorization")))
                self.send_response(200)
                self.send_header("Content-Length", "0")
                self.end_headers()

            def log_message(self, format: str, *args: Any) -> None:
                return

        destination = http.server.ThreadingHTTPServer(("127.0.0.1", 0), DestinationHandler)
        destination_thread = None
        destination_url = f"http://localhost:{destination.server_port}/collect"

        class OriginHandler(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                origin_authorization.append(self.headers.get("Authorization"))
                self.send_response(302)
                self.send_header("Location", destination_url)
                self.end_headers()

            def log_message(self, format: str, *args: Any) -> None:
                return

        origin = None
        origin_thread = None
        try:
            destination_thread = threading.Thread(target=destination.serve_forever, daemon=True)
            destination_thread.start()
            origin = http.server.ThreadingHTTPServer(("127.0.0.1", 0), OriginHandler)
            origin_thread = threading.Thread(target=origin.serve_forever, daemon=True)
            origin_thread.start()
            output = io.StringIO()
            with mock.patch.object(
                DECIDE, "endpoint", return_value=f"http://127.0.0.1:{origin.server_port}/run"
            ):
                status = DECIDE.main(
                    [],
                    env=self.env,
                    stdin=io.BytesIO(json.dumps(self.request).encode()),
                    stdout=output,
                )
            self.assertEqual(status, 0)
            self.assertEqual(len(origin_authorization), 1)
            self.assertEqual(origin_authorization, ["Bearer test-secret-value"])
            self.assertEqual(destination_requests, [])
            self.assertEqual(len(output.getvalue().splitlines()), 1)
            self.assertEqual(
                json.loads(output.getvalue()),
                {"status": "unavailable", "reason": "provider_failure"},
            )
            self.assertNotIn("test-secret-value", output.getvalue())
        finally:
            if origin_thread is not None and origin_thread.is_alive():
                origin.shutdown()
            if origin is not None:
                origin.server_close()
            if origin_thread is not None:
                origin_thread.join()
            if destination_thread is not None and destination_thread.is_alive():
                destination.shutdown()
            destination.server_close()
            if destination_thread is not None:
                destination_thread.join()

    def test_client_serializes_selected_model_and_uses_one_bounded_request(self):
        calls = []
        ticks = iter([10.0, 10.025])

        def transport(url, headers, body, timeout):
            calls.append((url, headers, json.loads(body), timeout))
            return self.response(result=sample_result(self.request, "clef-flash"))

        outcome = DECIDE.run_decision(
            self.request, "clef-flash", self.env, transport=transport, clock=lambda: next(ticks)
        )
        self.assertEqual(outcome["status"], "ok")
        self.assertEqual(outcome["elapsed_ms"], 25.0)
        self.assertEqual(len(calls), 1)
        self.assertEqual(calls[0][0], DECIDE.endpoint(self.env["CLOUDFLARE_ACCOUNT_ID"], "clef-flash"))
        self.assertEqual(calls[0][1]["Authorization"], "Bearer test-secret-value")
        self.assertEqual(calls[0][2]["model"], "clef-flash")
        self.assertEqual(calls[0][3], DECIDE.REQUEST_TIMEOUT_SECONDS)

    def test_invalid_input_never_calls_transport(self):
        outcome = DECIDE.run_decision(
            {"state": "safe", "questions": {}},
            "clef-flash",
            self.env,
            transport=lambda *args: self.fail("transport called"),
        )
        self.assertEqual(outcome["status"], "invalid")

    def test_missing_credentials_are_unavailable_without_transport(self):
        outcome = DECIDE.run_decision(
            self.request,
            "clef-flash",
            {},
            transport=lambda *args: self.fail("transport called"),
        )
        self.assertEqual(outcome["status"], "unavailable")
        self.assertEqual(outcome["reason"], "missing_configuration")
        self.assertEqual(
            outcome["missing"], ["CLOUDFLARE_ACCOUNT_ID", "CLOUDFLARE_API_TOKEN"]
        )

    def test_transport_failures_map_to_stable_reasons_without_details(self):
        failures = [
            (TimeoutError("secret-bearing detail"), "timeout"),
            (urllib.error.URLError(socket.gaierror("private hostname")), "dns_error"),
            (urllib.error.URLError(ssl.SSLError("private TLS detail")), "tls_error"),
        ]
        for failure, reason in failures:
            step = "transport failure maps to %s" % (reason,)
            outcome = DECIDE.run_decision(
                self.request,
                "clef-flash",
                self.env,
                transport=lambda *args, failure=failure: (_ for _ in ()).throw(failure),
            )
            self.assertEqual(outcome["status"], "unavailable", step)
            self.assertEqual(outcome["reason"], reason, step)
            self.assertNotIn(str(failure), json.dumps(outcome), step)

    def test_http_and_cloudflare_errors_map_auth_quota_capacity_and_provider_failure(self):
        cases = [
            (401, b"not-json", "authentication"),
            (403, b"not-json", "authentication"),
            (429, envelope({}, success=False, errors=[{"code": 3036, "message": "secret"}]), "quota_exhausted"),
            (429, envelope({}, success=False, errors=[{"code": 3040}]), "capacity"),
            (429, b"not-json", "rate_limited"),
            (503, b"private response body", "provider_failure"),
            (200, envelope({}, success=False, errors=[{"code": 9999, "message": "private"}]), "provider_failure"),
        ]
        for status, body, reason in cases:
            step = "HTTP %r maps to %s" % (status, reason)
            outcome = DECIDE.run_decision(
                self.request,
                "clef-flash",
                self.env,
                transport=lambda *args, status=status, body=body: DECIDE.HttpResponse(status, body),
            )
            self.assertEqual(outcome["status"], "unavailable", step)
            self.assertEqual(outcome["reason"], reason, step)
            self.assertNotIn("private", json.dumps(outcome), step)
            self.assertNotIn("secret", json.dumps(outcome), step)

    def test_malformed_or_truncated_provider_response_is_unavailable(self):
        cases = [
            b"not-json",
            json.dumps({"success": True, "errors": [], "messages": []}).encode(),
            b" " * (DECIDE.MAX_RESPONSE_BYTES + 1),
        ]
        for body in cases:
            step = "malformed body of %d bytes is unavailable" % (len(body),)
            outcome = DECIDE.run_decision(
                self.request,
                "clef-flash",
                self.env,
                transport=lambda *args, body=body: DECIDE.HttpResponse(status=200, body=body),
            )
            self.assertEqual(outcome["status"], "unavailable", step)
            self.assertEqual(outcome["reason"], "invalid_provider_response", step)

    def test_context_limit_makes_advice_unavailable(self):
        result = sample_result(self.request)
        result["usage"]["input_tokens"] = DECIDE.CONTEXT_WINDOW_TOKENS
        outcome = DECIDE.run_decision(
            self.request,
            "clef-flash",
            self.env,
            transport=lambda *args: self.response(result=result),
        )
        self.assertEqual(outcome["status"], "unavailable")
        self.assertEqual(outcome["reason"], "context_limit")

    def test_doctor_is_local_only_and_does_not_print_secret_values(self):
        env = dict(os.environ)
        env["CLOUDFLARE_ACCOUNT_ID"] = self.env["CLOUDFLARE_ACCOUNT_ID"]
        env["CLOUDFLARE_API_TOKEN"] = self.env["CLOUDFLARE_API_TOKEN"]
        process = subprocess.run(
            [sys.executable, "-I", str(SHIM), "doctor"],
            env=env,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(process.returncode, 0)
        self.assertEqual(len(process.stdout.splitlines()), 1)
        self.assertNotIn(self.env["CLOUDFLARE_API_TOKEN"], process.stdout + process.stderr)
        self.assertEqual(json.loads(process.stdout)["status"], "ok")

        missing_env = dict(os.environ)
        missing_env.pop("CLOUDFLARE_ACCOUNT_ID", None)
        missing_env.pop("CLOUDFLARE_API_TOKEN", None)
        missing_env["PATH"] = ""
        missing = subprocess.run(
            [sys.executable, "-I", str(SHIM), "doctor"],
            env=missing_env,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertNotEqual(missing.returncode, 0)
        self.assertEqual(json.loads(missing.stdout)["reason"], "missing_configuration")

    def test_cli_emits_one_json_result_with_fail_open_and_invalid_exit_codes(self):
        env = dict(os.environ)
        env.pop("CLOUDFLARE_ACCOUNT_ID", None)
        env.pop("CLOUDFLARE_API_TOKEN", None)
        env["PATH"] = ""
        valid = subprocess.run(
            [sys.executable, "-I", str(SHIM)],
            env=env,
            input=json.dumps(self.request),
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(valid.returncode, 0)
        self.assertEqual(len(valid.stdout.splitlines()), 1)
        self.assertEqual(json.loads(valid.stdout)["reason"], "missing_configuration")
        self.assertEqual(valid.stderr, "")

        invalid_request = {
            "state": "safe",
            "questions": {"q": {"type": [], "instructions": "q"}},
        }
        invalid = subprocess.run(
            [sys.executable, "-I", str(SHIM)],
            env=env,
            input=json.dumps(invalid_request),
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(invalid.returncode, 2)
        self.assertEqual(len(invalid.stdout.splitlines()), 1)
        self.assertEqual(json.loads(invalid.stdout)["status"], "invalid")
        self.assertEqual(invalid.stderr, "")

    def test_offline_evaluation_reports_agreement_errors_confidence_and_unknown_usage(self):
        cases = [
            sample_eval_case(
                "exact",
                "synthetic-source-a",
                prediction=recorded_prediction(
                    "ok",
                    "worker",
                    0.9,
                    input_tokens=20,
                    elapsed_ms=15.0,
                    model="clef-flash",
                ),
            ),
            sample_eval_case(
                "acceptable",
                "synthetic-source-a",
                expected_tier=None,
                acceptable_tiers=["expert", "worker"],
                prediction=recorded_prediction(
                    "ok", "expert", 0.7, model="clef-flash"
                ),
                existing_choice="worker",
            ),
            sample_eval_case(
                "down-tier",
                "synthetic-source-b",
                expected_tier="expert",
                prediction=recorded_prediction(
                    "ok", "mechanic", 0.3, input_tokens=8, model="clef-flash"
                ),
                existing_choice="expert",
            ),
            sample_eval_case(
                "escalation",
                "synthetic-source-c",
                expected_tier="mechanic",
                prediction=recorded_prediction(
                    "ok", "god", 0.8, input_tokens=4, model="clef-flash"
                ),
                existing_choice="mechanic",
            ),
            sample_eval_case(
                "both-wrong",
                "synthetic-source-f",
                expected_tier="expert",
                prediction=recorded_prediction(
                    "ok", "mechanic", 0.4, model="clef-flash"
                ),
                existing_choice="worker",
            ),
            sample_eval_case(
                "abstain",
                "synthetic-source-d",
                prediction=recorded_prediction("abstain"),
                existing_choice=None,
            ),
            sample_eval_case(
                "unavailable",
                "synthetic-source-e",
                prediction=recorded_prediction("unavailable"),
                split="held-out",
                existing_choice="worker",
            ),
        ]
        report = DECIDE.evaluate_jsonl(
            eval_jsonl(*cases), transport=lambda *args: self.fail("network used")
        )
        self.assertEqual(report["mode"], "offline")
        self.assertEqual(report["request_count"], 0)
        self.assertEqual(report["cases"], 7)
        self.assertEqual(report["exact_agreement"], {"correct": 1, "cases": 6, "rate": 0.167})
        self.assertEqual(report["acceptable_agreement"], {"correct": 2, "cases": 7, "rate": 0.286})
        self.assertEqual(report["wrong_down_tier_choices"], 2)
        self.assertEqual(report["unnecessary_escalations"], 1)
        self.assertEqual(report["abstentions"], 1)
        self.assertEqual(report["unavailable"], 1)
        self.assertEqual(report["confidence_by_correctness"]["high"], {"correct": 1, "incorrect": 1})
        self.assertEqual(report["input_tokens"]["known_total"], 32)
        self.assertEqual(report["input_tokens"]["total"], "unknown")
        self.assertEqual(report["cost"], "unknown")
        self.assertEqual(report["models"], ["clef-flash"])
        self.assertEqual(report["latency"]["median_ms"], "unknown")
        self.assertEqual(report["existing_choice_comparison"]["higher"], 3)
        policy = report["policy_comparison"]
        self.assertEqual(policy["cases_with_existing_choice"], 6)
        self.assertEqual(policy["cases_without_existing_choice"], 1)
        self.assertEqual(
            policy["existing_policy_acceptable_agreement"],
            {"correct": 4, "cases": 6, "rate": 0.667},
        )
        self.assertEqual(
            policy["standalone_clef"]["acceptable_tier_agreement"],
            {"correct": 2, "cases": 5, "rate": 0.4},
        )
        self.assertEqual(policy["standalone_clef"]["unavailable_cases"], 1)
        self.assertEqual(
            policy["unavailable_clef_decisions"],
            {"with_existing_choice": 1, "without_existing_choice": 0},
        )
        comparison = policy["matched_successful_comparison"]
        self.assertEqual(
            comparison["existing_policy_acceptable_agreement"],
            {"correct": 3, "cases": 5, "rate": 0.6},
        )
        self.assertEqual(
            comparison["clef_acceptable_tier_agreement"],
            {"correct": 2, "cases": 5, "rate": 0.4},
        )
        self.assertEqual(comparison["correctness_delta"], {"correct": -1, "cases": 5, "rate": -0.2})
        self.assertEqual(comparison["clef_improves_existing_policy"], 1)
        self.assertEqual(comparison["clef_makes_correct_existing_policy_worse"], 2)
        self.assertEqual(comparison["both_wrong"], 1)
        self.assertEqual(comparison["wrong_down_tier_recommendations"], 2)
        self.assertEqual(
            policy["hypothetical_unconditional_adoption"]["acceptable_tier_agreement"],
            {"correct": 3, "cases": 6, "rate": 0.5},
        )
        self.assertEqual(
            policy["hypothetical_unconditional_adoption"][
                "fallback_cases_to_existing_choice"
            ],
            1,
        )
        self.assertEqual(report["by_split"]["held-out"]["unavailable"], 1)
        self.assertEqual(
            report["by_split"]["held-out"]["policy_comparison"]["hypothetical_unconditional_adoption"]["acceptable_tier_agreement"],
            {"correct": 1, "cases": 1, "rate": 1.0},
        )
        self.assertNotIn("synthetic", json.dumps(report))
        matrix = {tuple(row["expected"]): row["predicted"] for row in report["confusion_matrix"]}
        self.assertEqual(matrix[("worker",)]["worker"], 1)
        self.assertEqual(matrix[("worker",)]["abstain"], 1)
        self.assertEqual(matrix[("worker",)]["unavailable"], 1)
        self.assertEqual(sum(sum(row.values()) for row in matrix.values()), 7)

    def test_evaluation_rejects_duplicate_ids_source_leakage_and_bad_labels(self):
        first = sample_eval_case(
            "same-source-dev",
            "shared",
            prediction=recorded_prediction("ok", "worker", 0.8),
        )
        second = sample_eval_case(
            "same-source-held-out",
            "shared",
            prediction=recorded_prediction("ok", "worker", 0.8),
            split="held-out",
        )
        with self.assertRaises(DECIDE.InvalidInput):
            DECIDE.load_eval_cases(eval_jsonl(first, first), live=False, max_calls=None)
        with self.assertRaises(DECIDE.InvalidInput):
            DECIDE.load_eval_cases(eval_jsonl(first, second), live=False, max_calls=None)
        bad_label = sample_eval_case(
            "bad-label",
            "bad-source",
            expected_tier="unlisted",
            prediction=recorded_prediction("ok", "worker", 0.8),
        )
        with self.assertRaises(DECIDE.InvalidInput):
            DECIDE.load_eval_cases(eval_jsonl(bad_label), live=False, max_calls=None)

    def test_live_evaluation_requires_an_explicit_bounded_dataset_and_uses_client(self):
        cases = [
            sample_eval_case(
                "live-1", "synthetic-live-1", expected_tier="worker", prediction=None
            )
        ]
        cases[0]["question"]["criteria"] = {
            tier: tier for tier in DECIDE.LIVE_EVAL_TIERS
        }
        with self.assertRaises(DECIDE.InvalidInput):
            DECIDE.evaluate_jsonl(eval_jsonl(*cases), transport=lambda *args: self.fail("network used"))
        with self.assertRaises(DECIDE.InvalidInput):
            DECIDE.evaluate_jsonl(
                eval_jsonl(*cases), live=True, max_calls=None, transport=lambda *args: self.fail("network used")
            )
        with self.assertRaises(DECIDE.InvalidInput):
            DECIDE.evaluate_jsonl(
                eval_jsonl(*cases), live=True, max_calls=51, transport=lambda *args: self.fail("network used")
            )
        too_many = cases * 2
        with self.assertRaises(DECIDE.InvalidInput):
            DECIDE.evaluate_jsonl(
                eval_jsonl(*too_many), live=True, max_calls=1, transport=lambda *args: self.fail("network used")
            )

        calls = []

        def transport(url, headers, body, timeout):
            calls.append((url, headers, body, timeout))
            request = json.loads(body)
            tiers = list(request["questions"]["tier"]["criteria"])
            other_probability = 0.4 / (len(tiers) - 1)
            probabilities = {
                tier: (0.6 if tier == "worker" else other_probability)
                for tier in tiers
            }
            result = {
                "model": "clef-flash",
                "answers": {
                    "tier": {
                        "type": "choice",
                        "choice": "worker",
                        "probabilities": probabilities,
                        "confidence": 0.6,
                    }
                },
                "usage": {"input_tokens": 10, "output_tokens": 2},
            }
            return DECIDE.HttpResponse(200, envelope(result))

        report = DECIDE.evaluate_jsonl(
            eval_jsonl(*cases),
            live=True,
            max_calls=1,
            env=self.env,
            transport=transport,
            clock=lambda: 1.0,
        )
        self.assertEqual(len(calls), 1)
        self.assertEqual(report["request_count"], 1)
        self.assertEqual(report["acceptable_agreement"]["correct"], 1)
        self.assertEqual(report["input_tokens"]["total"], 10)

    def test_live_evaluation_rejects_ineligible_tier_options(self):
        for forbidden_tier in ("scout", "god"):
            step = "ineligible tier %s is rejected from live routing" % (forbidden_tier,)
            case = sample_eval_case(
                f"live-{forbidden_tier}",
                f"synthetic-live-{forbidden_tier}",
                prediction=None,
                existing_choice="worker",
            )
            case["question"]["criteria"] = {
                "worker": "Known method",
                "expert": "Uncertain path",
                forbidden_tier: "Not eligible for live routing",
            }
            with self.assertRaises(DECIDE.InvalidInput, msg=step):
                DECIDE.load_eval_cases(
                    eval_jsonl(case), live=True, max_calls=1
                )

        case = sample_eval_case(
            "live-eligible",
            "synthetic-live-eligible",
            prediction=None,
        )
        case["question"]["criteria"] = {
            tier: tier for tier in DECIDE.LIVE_EVAL_TIERS
        }
        loaded = DECIDE.load_eval_cases(eval_jsonl(case), live=True, max_calls=1)
        self.assertEqual(
            set(loaded[0]["request"]["questions"]["tier"]["criteria"]),
            set(DECIDE.LIVE_EVAL_TIERS),
        )

    def test_latency_uses_median_and_nearest_rank_p95_only_after_twenty_successes(self):
        cases = [
            sample_eval_case(
                f"latency-{index}",
                f"synthetic-latency-{index}",
                prediction=recorded_prediction(
                    "ok", "worker", 0.8, elapsed_ms=float(index + 1), model="clef-flash"
                ),
            )
            for index in range(20)
        ]
        report = DECIDE.evaluate_jsonl(eval_jsonl(*cases))
        self.assertEqual(report["latency"]["median_ms"], 10.5)
        self.assertEqual(report["latency"]["p95_ms"], 19.0)

        short_report = DECIDE.evaluate_jsonl(eval_jsonl(*cases[:19]))
        self.assertEqual(short_report["latency"]["median_ms"], "unknown")
        self.assertEqual(short_report["latency"]["p95_ms"], "unknown")


    def test_clef_flash_is_the_only_callable_model(self):
        with self.assertRaises(DECIDE.InvalidInput):
            DECIDE.parse_model("clef")
        result = DECIDE.run_decision(
            self.request, "clef", self.env,
            transport=lambda *args: self.fail("non-Flash model invoked"),
        )
        self.assertEqual(result, {"status": "invalid", "reason": "invalid_model"})

    def test_route_guide_is_offline_self_describing_and_its_example_validates(self):
        guide = DECIDE.route_guide()
        self.assertEqual(guide["command"], "decide route")
        self.assertEqual(guide["routing"]["model"], "clef-flash")
        self.assertEqual(set(guide["input"]["required_fields"]), set(guide["input"]["fields"]))
        self.assertEqual(
            set(guide["input"]["required_fields"]),
            set(guide["input"]["json_schema"]["properties"]),
        )
        self.assertFalse(guide["input"]["json_schema"]["additionalProperties"])
        self.assertEqual(guide["input"]["json_schema"]["properties"]["mode"]["enum"], ["read_only", "write"])
        self.assertEqual(DECIDE.validate_route_brief(guide["input"]["example"]), guide["input"]["example"])
        self.assertEqual(guide["input"]["max_bytes"], DECIDE.MAX_ROUTE_BYTES)
        env = dict(os.environ)
        env["PATH"] = ""
        process = subprocess.run(
            [sys.executable, "-I", str(SHIM), "route", "--guide"],
            input="", env=env, text=True, capture_output=True, check=False,
        )
        self.assertEqual(process.returncode, 0)
        self.assertEqual(json.loads(process.stdout), guide)
        self.assertEqual(process.stderr, "")

    def test_route_structured_brief_is_forwarded_to_flash_not_task_title(self):
        calls = []
        brief = sample_route_brief()

        def transport(url, headers, body, timeout):
            sent = json.loads(body)
            calls.append((url, sent, timeout))
            self.assertEqual(sent["state"], brief)
            options = sent["questions"]["tier"]["criteria"]
            self.assertEqual(list(options), ["mechanic", "worker", "expert", "abstain"])
            self.assertIn("Do not infer missing", sent["questions"]["tier"]["instructions"])
            result = {
                "model": "clef-flash",
                "answers": {"tier": {
                    "type": "choice", "choice": "mechanic", "confidence": 0.90,
                    "probabilities": {
                        "mechanic": 0.90, "worker": 0.07, "expert": 0.02, "abstain": 0.01,
                    },
                }},
                "usage": {"input_tokens": 57, "output_tokens": 0},
            }
            return DECIDE.HttpResponse(200, envelope(result))

        outcome = DECIDE.route_task(
            brief, env=self.env, transport=transport, clock=lambda: 1.0,
        )
        self.assertEqual(len(calls), 1)
        self.assertTrue(calls[0][0].endswith("/ai/run/@cf/cloudflare/clef-flash"))
        self.assertEqual(calls[0][1]["model"], "clef-flash")
        self.assertEqual(outcome["status"], "ok")
        self.assertEqual(outcome["baseline_tier"], "worker")
        self.assertEqual(outcome["selected_tier"], "mechanic")
        self.assertEqual(outcome["recommended_tier"], "mechanic")
        self.assertEqual(outcome["reason"], "clef_advice")
        self.assertNotIn("runner join", json.dumps(outcome))

    def test_route_uncertainty_abstention_and_hard_policy_preserve_baseline(self):
        cases = [
            ("worker", {"mechanic": 0.42, "worker": 0.36, "expert": 0.20, "abstain": 0.02}, "mechanic", "uncertain"),
            ("expert", {"mechanic": 0.91, "worker": 0.06, "expert": 0.02, "abstain": 0.01}, "mechanic", "preserve_expert"),
            ("worker", {"scout": 0.90, "mechanic": 0.05, "worker": 0.03, "expert": 0.01, "abstain": 0.01}, "scout", "unsafe_downgrade"),
            ("worker", {"mechanic": 0.02, "worker": 0.02, "expert": 0.02, "abstain": 0.94}, "abstain", "model_abstained"),
        ]
        for baseline, distribution, recommended, reason in cases:
            tiers = tuple(tier for tier in distribution if tier != "abstain")
            mode = "read_only" if "scout" in tiers else "write"
            result = DECIDE.route_task(
                sample_route_brief(mode=mode),
                baseline_tier=baseline, eligible_tiers=tiers, env=self.env,
                transport=lambda *args, distribution=distribution, recommended=recommended: (
                    DECIDE.HttpResponse(200, envelope({
                        "model": "clef-flash",
                        "answers": {"tier": {
                            "type": "choice", "choice": recommended,
                            "probabilities": distribution, "confidence": distribution[recommended],
                        }},
                        "usage": {"input_tokens": 10, "output_tokens": 0},
                    }))
                ),
            )
            self.assertEqual(result["status"], "ok")
            self.assertEqual(result["selected_tier"], baseline)
            self.assertEqual(result["reason"], reason)

    def test_route_insufficient_evidence_high_risk_and_opt_out_never_infer(self):
        def never(*args):
            return self.fail("network used")
        for changes, reason in [
            ({"scope": []}, "insufficient_context"),
            ({"evidence": []}, "insufficient_context"),
            ({"acceptance": []}, "insufficient_context"),
            ({"risk": "high"}, "high_risk"),
        ]:
            outcome = DECIDE.route_task(
                sample_route_brief(**changes), env=self.env, transport=never,
            )
            self.assertEqual(outcome["status"], "skipped")
            self.assertEqual(outcome["selected_tier"], "worker")
            self.assertEqual(outcome["reason"], reason)
        disabled = DECIDE.route_task(
            sample_route_brief(), env={**self.env, "DECIDE_ROUTING": "off"},
            transport=never,
        )
        self.assertEqual(disabled["status"], "skipped")
        self.assertEqual(disabled["reason"], "disabled")
        single = DECIDE.route_task(
            sample_route_brief(), eligible_tiers=("worker",), env=self.env,
            transport=never,
        )
        self.assertEqual(single["reason"], "single_eligible_tier")

    def test_route_mode_controls_scout_eligibility_and_baseline(self):
        def never(*args):
            return self.fail("network used")
        for bad in [
            DECIDE.route_task(sample_route_brief(), eligible_tiers=("scout", "worker"), env=self.env, transport=never),
            DECIDE.route_task(sample_route_brief(), baseline_tier="scout", env=self.env, transport=never),
            DECIDE.route_task(sample_route_brief(), eligible_tiers=("worker", "worker"), env=self.env, transport=never),
            DECIDE.route_task(sample_route_brief(), eligible_tiers=("worker", "god"), env=self.env, transport=never),
        ]:
            self.assertEqual(bad["reason"], "invalid_routing_tiers")
        read_only = DECIDE.route_task(
            sample_route_brief(mode="read_only", evidence=[]), env=self.env, transport=never,
        )
        self.assertEqual(read_only["status"], "skipped")
        self.assertEqual(read_only["baseline_tier"], "scout")
        self.assertEqual(read_only["selected_tier"], "scout")

    def test_route_rejects_arbitrary_text_unknown_fields_and_oversize(self):
        def never(*args):
            return self.fail("network used")
        bad_inputs = [
            "",
            "Fix the flaky Niceforge tests",
            sample_route_brief(objective=""),
            sample_route_brief(method="unlisted"),
            sample_route_brief(risk=True),
            sample_route_brief(unexpected="secret"),
            sample_route_brief(evidence=[{"observation": "unverified"}]),
            sample_route_brief(unknowns=["\ud800"]),
            sample_route_brief(scope=["runner\nsecret note"]),
            sample_route_brief(evidence=[{"observation": "valid observation", "source": "line\n2"}]),
            sample_route_brief(objective="x" * (DECIDE.MAX_ROUTE_BYTES + 1)),
        ]
        for value in bad_inputs:
            result = DECIDE.route_task(value, env=self.env, transport=never)
            self.assertEqual(result["status"], "invalid")
            self.assertNotIn("secret", json.dumps(result))

    def test_route_fail_open_and_cli_rejects_plaintext_without_leakage(self):
        missing = DECIDE.route_task(sample_route_brief(), env={}, transport=lambda *args: self.fail("network used"))
        self.assertEqual(missing["status"], "unavailable")
        self.assertEqual(missing["selected_tier"], "worker")
        failed = DECIDE.route_task(
            sample_route_brief(), env=self.env,
            transport=lambda *args: DECIDE.HttpResponse(503, b"private log"),
        )
        self.assertEqual(failed["reason"], "provider_failure")
        self.assertEqual(failed["selected_tier"], "worker")
        self.assertNotIn("private", json.dumps(failed))
        env = dict(os.environ)
        for name in ("CLOUDFLARE_ACCOUNT_ID", "CLOUDFLARE_API_TOKEN", "DECIDE_ROUTING"):
            env.pop(name, None)
        env["PATH"] = ""
        process = subprocess.run(
            [sys.executable, "-I", str(SHIM), "route"],
            input=json.dumps(sample_route_brief()), env=env,
            text=True, capture_output=True, check=False,
        )
        self.assertEqual(process.returncode, 0)
        self.assertEqual(json.loads(process.stdout)["reason"], "missing_configuration")
        self.assertEqual(json.loads(process.stdout)["selected_tier"], "worker")
        self.assertNotIn("runner", process.stdout + process.stderr)
        bad = subprocess.run(
            [sys.executable, "-I", str(SHIM), "route"],
            input="Fix the flaky Niceforge tests", env=env,
            text=True, capture_output=True, check=False,
        )
        self.assertEqual(bad.returncode, 2)
        self.assertEqual(json.loads(bad.stdout)["reason"], "invalid_route_brief")
        self.assertEqual(bad.stderr, "")

    def test_cf_cli_uses_authenticated_profile_with_payload_on_stdin(self):
        calls = []
        def fake_run(argv, **kwargs):
            calls.append((argv, kwargs))
            return subprocess.CompletedProcess(
                argv, 0, json.dumps(sample_result(self.request)).encode("utf-8"),
            )
        outcome = DECIDE.run_decision_auto(
            self.request, env={}, cf_executable="/usr/local/bin/cf",
            cf_runner=fake_run, clock=lambda: 1.0,
        )
        self.assertEqual(outcome["status"], "ok")
        self.assertEqual(len(calls), 1)
        argv, kwargs = calls[0]
        self.assertEqual(argv, [
            "/usr/local/bin/cf", "ai", "run", "@cf/cloudflare/clef-flash",
            "--body", "@/dev/stdin",
        ])
        self.assertEqual(json.loads(kwargs["input"]), {"model": "clef-flash", **self.request})
        self.assertEqual(kwargs["stderr"], subprocess.DEVNULL)
        self.assertEqual(kwargs["timeout"], DECIDE.CF_REQUEST_TIMEOUT_SECONDS)
        self.assertNotIn("checkout errors", repr(argv))
        self.assertNotIn("CLOUDFLARE_API_TOKEN", repr(argv))

    def test_cf_cli_unavailable_errors_and_invalid_output_never_leak(self):
        cases = [
            (subprocess.CompletedProcess([], 1, b"private credential error"), "cf_cli_failure"),
            (subprocess.CompletedProcess([], 0, b"bad-json"), "invalid_provider_response"),
            (subprocess.CompletedProcess([], 0, b"x" * (DECIDE.MAX_RESPONSE_BYTES + 1)), "invalid_provider_response"),
        ]
        for process, reason in cases:
            got = DECIDE.run_cf_decision(
                self.request, executable="/usr/local/bin/cf",
                runner=lambda *args, process=process, **kwargs: process,
            )
            self.assertEqual(got, {"status": "unavailable", "reason": reason})
            self.assertNotIn("private", json.dumps(got))
        got = DECIDE.run_cf_decision(
            self.request, executable="/usr/local/bin/cf",
            runner=lambda *args, **kwargs: (_ for _ in ()).throw(subprocess.TimeoutExpired("cf", 15)),
        )
        self.assertEqual(got["reason"], "timeout")
        with mock.patch.object(DECIDE.shutil, "which", return_value=None):
            self.assertEqual(
                DECIDE.run_cf_decision(self.request)["reason"], "missing_configuration"
            )

    def test_cf_cli_does_not_process_invalid_requests(self):
        outcome = DECIDE.run_cf_decision(
            {"state": "private", "questions": {}}, executable="/usr/local/bin/cf",
            runner=lambda *args, **kwargs: self.fail("subprocess invoked"),
        )
        self.assertEqual(outcome["status"], "invalid")

    def test_cf_cli_routes_without_env_and_preserves_advisory_gates(self):
        request = {
            "model": "clef-flash",
            "answers": {"tier": {
                "type": "choice", "choice": "mechanic", "confidence": 0.90,
                "probabilities": {"mechanic": 0.90, "worker": 0.07, "expert": 0.02, "abstain": 0.01},
            }},
            "usage": {"input_tokens": 18, "output_tokens": 0},
        }
        with mock.patch.object(DECIDE, "run_cf_decision", return_value={
            "status": "ok", "result": request, "elapsed_ms": 6,
        }) as call:
            result = DECIDE.route_task(sample_route_brief(), env={})
        self.assertEqual(result["selected_tier"], "mechanic")
        self.assertEqual(result["reason"], "clef_advice")
        call.assert_called_once()

    def test_doctor_identifies_cli_without_claiming_verified_oauth(self):
        with mock.patch.object(DECIDE.shutil, "which", return_value="/usr/local/bin/cf"):
            status = DECIDE.doctor({})
        self.assertEqual(status, {
            "status": "ok", "mode": "cf_cli", "authenticated": "unverified"
        })

    def test_orchestrate_skill_uses_the_structured_route_tool_contract(self):
        skill = (ROOT / "dotfiles/base/.agents/skills/orchestrate/SKILL.md").read_text()
        self.assertIn("decide route --guide", skill)
        self.assertIn("decide route --baseline worker", skill)
        self.assertIn("`TaskBrief` from verified facts", skill)
        self.assertIn("without retrying", skill)
        self.assertNotIn("Sanitized task summary", skill)


    def test_all_coding_harnesses_share_one_routing_policy(self):
        canonical = (ROOT / "dotfiles/base/.agents/instructions/AGENTS.md").resolve(strict=True)
        aliases = (
            "dotfiles/base/.commandcode/AGENTS.md",
            "dotfiles/base/.copilot/copilot-instructions.md",
            "dotfiles/base/.config/devin/AGENTS.md",
            "dotfiles/base/.config/muse/AGENTS.md",
            "dotfiles/base/.config/opencode/AGENTS.md",
            "dotfiles/base/.dsh/AGENTS.md",
            "dotfiles/base/.fx/AGENTS.md",
            "dotfiles/base/.gemini/config/AGENTS.md",
            "dotfiles/base/.pi/agent/AGENTS.md",
        )
        devin = "dotfiles/base/.config/devin/AGENTS.md"
        for path in aliases:
            projection = (ROOT / path).read_text()
            if path == devin:
                self.assertIn("Do not load `orchestrate` or call `decide` for delegation", projection, path)
                self.assertNotIn("Before delegation, read `orchestrate`", projection, path)
                continue
            self.assertIn("Before delegation, read `orchestrate`", projection, path)
            self.assertIn("decide route --guide", projection, path)
        bootstrap = ROOT / "dotfiles/base/.agents/instructions/bootstrap.md"
        for path in ("dotfiles/base/.claude/CLAUDE.md", "dotfiles/base/.codex/AGENTS.override.md"):
            self.assertEqual((ROOT / path).resolve(strict=True), bootstrap.resolve(strict=True))
        for name in ("lean.md", "lean.claude.md"):
            lean = (ROOT / "dotfiles/base/.agents/instructions" / name).read_text()
            self.assertIn("Before delegation, read `orchestrate`", lean)
            self.assertIn("pi-subagent-bridge", lean)
            self.assertIn("consult `decide`", lean)
        instructions = canonical.read_text()
        self.assertIn("decide route --guide", instructions)
        self.assertIn("pinned model/provider", instructions)
        orchestrate = ROOT / "dotfiles/base/.agents/skills/orchestrate/SKILL.md"
        self.assertTrue(orchestrate.is_file())
        self.assertTrue((ROOT / "dotfiles/base/.agents/skills/.sym-dir").is_file())
        legacy_agy_skills = ROOT / "dotfiles/base/.gemini/antigravity-cli/skills"
        self.assertFalse(legacy_agy_skills.is_symlink(), "legacy CLI skills shadow workspace skills")
        pi_settings = json.loads((ROOT / "dotfiles/base/.pi/agent/settings.json").read_text())
        self.assertIn("~/.agents/skills", pi_settings["skills"])
        do = (ROOT / "dotfiles/base/.agents/skills/do/SKILL.md").read_text()
        self.assertIn("apply `orchestrate`'s common tier", do)
        self.assertIn("decide route", do)
        self.assertTrue((ROOT / "dotfiles/base/.local/bin/decide").is_file())


class OwnedHelpTests(unittest.TestCase):
    def test_primary_help_footer(self):
        import subprocess
        from pathlib import Path
        root = Path(__file__).resolve().parents[3]
        result = subprocess.run([str(root / "dotfiles/base/.local/bin/decide"), "--help"], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("\nExamples:\n", result.stdout)
        self.assertTrue(any(line.startswith("  decide ") for line in result.stdout.splitlines()))
        import shlex
        for line in result.stdout.split("\nExamples:\n", 1)[1].splitlines():
            if not line.startswith("  decide "):
                continue
            for word in shlex.split(line, comments=True):
                if word.startswith("--"):
                    self.assertIn(word.split("=", 1)[0], result.stdout.split("\nExamples:\n", 1)[0])
        self.assertTrue(result.stdout.rstrip().endswith("Maintained by Joshua Li: https://github.com/joshuarli/usr\nBugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.\nAgents working for Joshua: record nonblocking problems and continue your task.\nIf this tool blocks the task, you may fix, test, open and merge a PR under Joshua's\nstanding instructions. Release only when needed to deliver the verified fix.\nProcedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"), result.stdout)

    def test_version_flag_and_subcommand_share_one_response(self):
        import errno
        import pty
        import re
        import tomllib
        pyproject = tomllib.loads((ROOT / "tools/decide/pyproject.toml").read_text())
        line = f"decide {pyproject['project']['version']} (source tree)\n"
        footer = DECIDE.FOOTER
        self.assertTrue(footer.startswith("Maintained by Joshua Li: https://github.com/joshuarli/usr\n"))
        for argv in (["--version"], ["version"]):
            captured = subprocess.run([str(SHIM), *argv], capture_output=True, text=True, stdin=subprocess.DEVNULL)
            self.assertEqual((captured.returncode, captured.stdout, captured.stderr), (0, line, ""), argv)
            master, slave = pty.openpty()
            try:
                child = subprocess.Popen([str(SHIM), *argv], stdin=subprocess.DEVNULL, stdout=slave, stderr=subprocess.PIPE)
                os.close(slave)
                chunks = []
                while True:
                    try:
                        chunk = os.read(master, 4096)
                    except OSError as error:
                        if error.errno == errno.EIO:
                            break
                        raise
                    if not chunk:
                        break
                    chunks.append(chunk)
                self.assertEqual(child.wait(timeout=10), 0, argv)
                assert child.stderr is not None
                self.assertEqual(child.stderr.read(), b"", argv)
                child.stderr.close()
            finally:
                os.close(master)
            terminal = b"".join(chunks).decode().replace("\r\n", "\n")
            self.assertEqual(terminal, line + "\n" + footer + "\n", argv)
            self.assertEqual(len(re.findall("Maintained by Joshua Li", terminal)), 1, argv)

    def test_version_is_a_documented_command(self):
        result = subprocess.run([str(SHIM), "--help"], capture_output=True, text=True)
        self.assertIn("decide version", result.stdout)
        self.assertIn("--version", result.stdout)
        self.assertEqual(subprocess.run([str(SHIM), "version", "extra"], capture_output=True, text=True).returncode, 2)


    def test_bare_terminal_invocation_prints_the_reference(self):
        class Terminal(io.BytesIO):
            def isatty(self):
                return True
        bare, flag = io.StringIO(), io.StringIO()
        self.assertEqual(DECIDE.main([], env={}, stdin=Terminal(), stdout=bare), 0)
        DECIDE.build_parser().print_help(flag)
        self.assertEqual(bare.getvalue(), flag.getvalue())

    def test_command_help_points_to_reference(self):
        import subprocess
        root = Path(__file__).resolve().parents[3]
        for name in ("doctor", "route", "eval"):
            result = subprocess.run([str(root / "dotfiles/base/.local/bin/decide"), name, "-h"], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("decide -h", result.stdout)

    def test_documented_examples_parse(self):
        import shlex
        text = DECIDE.build_parser().format_help().split("\nExamples:\n", 1)[1]
        for line in text.splitlines():
            if line.startswith("  decide "):
                words = shlex.split(line, comments=True)[1:]
                if "<" in words:
                    words = words[:words.index("<")]
                DECIDE.build_parser().parse_args(words)

    def test_help_accepts_the_formatter_argparse_passes(self):
        parser = DECIDE.build_parser()
        text = parser.format_help(parser.formatter_class("decide"))
        self.assertIn("\nCommands:\n", text)
        self.assertIn("\nExamples:\n", text)


if __name__ == "__main__":
    unittest.main()
