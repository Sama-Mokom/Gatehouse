"""Unit tests for the security-scan helper.

No Docker, AWS, Trivy, network, or ``gh`` process is used: the GitHub client is
a fake, and all scan inputs are local files.
"""

from __future__ import annotations

import importlib.util
import json
import shutil
import sys
import unittest
import uuid
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parents[4]
SCRIPT = Path(__file__).resolve().parents[1] / "scan.py"
TMP_ROOT = REPO_ROOT / ".test-tmp"

SHA = "0123456789abcdef0123456789abcdef01234567"
DIGEST = "sha256:" + "a" * 64


def _load_module() -> Any:
    spec = importlib.util.spec_from_file_location("scan_under_test", SCRIPT)
    if spec is None or spec.loader is None:  # pragma: no cover
        raise RuntimeError(f"cannot import {SCRIPT}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


scan = _load_module()


class FakeGitHub:
    def __init__(self, issues: list[Any] | None = None) -> None:
        self.issues = list(issues or [])
        self.actions: list[tuple[str, Any]] = []
        self._next = max((issue.number for issue in self.issues), default=0) + 1

    def list_issues(self) -> list[Any]:
        self.actions.append(("list", None))
        return list(self.issues)

    def ensure_label(self, name: str) -> None:
        self.actions.append(("label", name))

    def create_issue(self, title: str, body: str, labels: list[str]) -> None:
        self.actions.append(("create", title))
        self.issues.append(
            scan.Issue(number=self._next, title=title, state="OPEN", body=body)
        )
        self._next += 1

    def update_body(self, number: int, body: str) -> None:
        self.actions.append(("update", number))
        for issue in self.issues:
            if issue.number == number:
                issue.body = body

    def comment(self, number: int, body: str) -> None:
        self.actions.append(("comment", number))

    def close(self, number: int) -> None:
        self.actions.append(("close", number))
        for issue in self.issues:
            if issue.number == number:
                issue.state = "CLOSED"

    def reopen(self, number: int) -> None:
        self.actions.append(("reopen", number))
        for issue in self.issues:
            if issue.number == number:
                issue.state = "OPEN"


def trivy_report(vulnerabilities: list[dict[str, Any]]) -> dict[str, Any]:
    return {
        "SchemaVersion": 2,
        "Results": [
            {
                "Target": "example (debian 12)",
                "Class": "os-pkgs",
                "Vulnerabilities": vulnerabilities,
            }
        ],
    }


def vulnerability(
    advisory: str = "CVE-2026-0001",
    package: str = "openssl",
    installed: str = "3.0.1",
    fixed: str = "3.0.2",
    severity: str = "HIGH",
) -> dict[str, Any]:
    return {
        "VulnerabilityID": advisory,
        "PkgName": package,
        "InstalledVersion": installed,
        "FixedVersion": fixed,
        "Severity": severity,
        "Title": "Example vulnerability",
    }


class ScanTestCase(unittest.TestCase):
    def setUp(self) -> None:
        TMP_ROOT.mkdir(parents=True, exist_ok=True)
        self.root = TMP_ROOT / uuid.uuid4().hex
        self.root.mkdir(parents=True)

        def cleanup() -> None:
            shutil.rmtree(self.root, ignore_errors=True)

        self.addCleanup(cleanup)

    def write_json(self, name: str, payload: Any) -> Path:
        path = self.root / name
        path.write_text(json.dumps(payload), encoding="utf-8")
        return path

    def findings(self, items: list[dict[str, Any]]) -> list[Any]:
        return scan.load_findings(self.write_json("trivy.json", trivy_report(items)))


class MatrixTests(ScanTestCase):
    def write_dockerfile(self, name: str, text: str) -> Path:
        directory = self.root / name
        directory.mkdir(parents=True, exist_ok=True)
        path = directory / "Dockerfile"
        path.write_text(text, encoding="utf-8")
        return path

    def test_multi_stage_roles_and_pins(self) -> None:
        path = self.write_dockerfile(
            "api",
            f"# syntax=docker/dockerfile:1\nFROM node:22@{DIGEST} AS build\n"
            f"FROM gcr.io/distroless/nodejs22:latest@{DIGEST} AS runtime\n",
        )
        images = scan.base_images_for(path, self.root)
        self.assertEqual([image.role for image in images], ["build", "runtime"])
        self.assertEqual(images[0].tag, "node:22")
        self.assertEqual(images[0].digest, DIGEST)
        self.assertTrue(images[0].pinned)
        self.assertEqual(images[1].stage, "runtime")
        self.assertEqual(images[1].service, "api")

    def test_stage_reference_is_runtime(self) -> None:
        path = self.write_dockerfile(
            "web",
            "FROM ubuntu:24.04 AS base\nFROM base AS final\n",
        )
        images = scan.base_images_for(path, self.root)
        self.assertEqual(len(images), 1)
        self.assertEqual(images[0].image, "ubuntu:24.04")
        self.assertEqual(images[0].role, "runtime")

    def test_unpinned_tag_is_reported(self) -> None:
        path = self.write_dockerfile("web", "FROM nginx:1.29.8-alpine\n")
        images = scan.base_images_for(path, self.root)
        self.assertFalse(images[0].pinned)
        self.assertEqual(images[0].digest, "")

    def test_port_and_digest_parsing(self) -> None:
        name, tag, digest = scan.split_image(f"registry.example:5000/team/app:1.2@{DIGEST}")
        self.assertEqual(name, "registry.example:5000/team/app")
        self.assertEqual(tag, "1.2")
        self.assertEqual(digest, DIGEST)

    def test_missing_from_is_an_error(self) -> None:
        path = self.write_dockerfile("broken", "# no FROM here\nRUN echo hi\n")
        with self.assertRaises(scan.ScanError):
            scan.base_images_for(path, self.root)

    def test_matrix_command_emits_github_shape(self) -> None:
        path = self.write_dockerfile("api", "FROM node:22@sha256:" + "b" * 64 + "\n")
        args = scan.build_parser().parse_args(
            ["matrix", "--dockerfile", str(path), "--repo-root", str(self.root)]
        )
        output = self.capture(lambda: scan.command_matrix(args))
        payload = json.loads(output)
        self.assertEqual(len(payload["include"]), 1)
        self.assertEqual(payload["include"][0]["service"], "api")

    def capture(self, function: Any) -> str:
        import io
        from contextlib import redirect_stdout

        stream = io.StringIO()
        with redirect_stdout(stream):
            status = function()
        self.assertEqual(status, 0)
        return stream.getvalue()


class DriftTests(unittest.TestCase):
    def test_current_when_digests_match(self) -> None:
        result = scan.classify_drift(f"node:22@{DIGEST}", DIGEST)
        self.assertEqual(result["status"], "current")

    def test_stale_when_only_tag_matches(self) -> None:
        result = scan.classify_drift(f"node:22@{DIGEST}", "sha256:" + "b" * 64)
        self.assertEqual(result["status"], "stale")

    def test_unpinned_when_no_digest(self) -> None:
        self.assertEqual(scan.classify_drift("node:22", DIGEST)["status"], "unpinned")

    def test_unknown_when_resolution_failed(self) -> None:
        self.assertEqual(scan.classify_drift(f"node:22@{DIGEST}", "")["status"], "unknown")


class ResolveTests(ScanTestCase):
    def manifest(self, **overrides: Any) -> dict[str, Any]:
        payload = {
            "schema": 1,
            "sha": SHA,
            "images": {
                "api": {"repository": "gatehouse/api", "tag": SHA, "digest": DIGEST},
                "web": {
                    "repository": "gatehouse/web",
                    "tag": SHA,
                    "digest": "sha256:" + "b" * 64,
                },
            },
        }
        payload.update(overrides)
        return payload

    def test_resolves_without_registry_host(self) -> None:
        path = self.write_json("manifest.json", self.manifest())
        args = scan.build_parser().parse_args(
            ["resolve", "--release", SHA, "--manifest", str(path)]
        )
        output = capture(self, lambda: scan.command_resolve(args))
        payload = json.loads(output)
        self.assertEqual([entry["name"] for entry in payload["include"]], ["api", "web"])
        self.assertNotIn("amazonaws.com", output)
        self.assertEqual(payload["include"][0]["release"], SHA)

    def test_rejects_wrong_sha(self) -> None:
        path = self.write_json("manifest.json", self.manifest(sha="f" * 40))
        args = scan.build_parser().parse_args(
            ["resolve", "--release", SHA, "--manifest", str(path)]
        )
        with self.assertRaises(scan.ScanError):
            scan.command_resolve(args)

    def test_rejects_registry_host_in_repository(self) -> None:
        manifest = self.manifest()
        manifest["images"]["api"]["repository"] = (
            "123456789012.dkr.ecr.eu-west-1.amazonaws.com/gatehouse/api"
        )
        path = self.write_json("manifest.json", manifest)
        args = scan.build_parser().parse_args(
            ["resolve", "--release", SHA, "--manifest", str(path)]
        )
        with self.assertRaises(scan.ScanError):
            scan.command_resolve(args)

    def test_resolves_a_sha256_release(self) -> None:
        sha256 = "a" * 64
        manifest = self.manifest(sha=sha256)
        path = self.write_json("manifest.json", manifest)
        args = scan.build_parser().parse_args(
            ["resolve", "--release", sha256, "--manifest", str(path)]
        )
        payload = json.loads(capture(self, lambda: scan.command_resolve(args)))
        self.assertEqual(payload["include"][0]["release"], sha256)

    def test_rejects_malformed_digest(self) -> None:
        manifest = self.manifest()
        manifest["images"]["api"]["digest"] = "sha256:abc"
        path = self.write_json("manifest.json", manifest)
        args = scan.build_parser().parse_args(
            ["resolve", "--release", SHA, "--manifest", str(path)]
        )
        with self.assertRaises(scan.ScanError):
            scan.command_resolve(args)


def capture(test: unittest.TestCase, function: Any) -> str:
    import io
    from contextlib import redirect_stdout

    stream = io.StringIO()
    with redirect_stdout(stream):
        status = function()
    test.assertEqual(status, 0)
    return stream.getvalue()


class ReportTests(ScanTestCase):
    def test_creates_one_issue_and_label(self) -> None:
        findings = self.findings([vulnerability(), vulnerability(advisory="CVE-2026-0002")])
        client = FakeGitHub()
        action = scan.reconcile(
            client,
            subject="sha256:" + "c" * 64,
            subject_type="container",
            findings=findings,
            context={"drift": "current"},
        )
        self.assertEqual(action, "created")
        self.assertIn(("label", scan.SECURITY_LABEL), client.actions)
        self.assertEqual(len(client.issues), 1)
        self.assertEqual(
            client.issues[0].title,
            "[security] container findings in " + "sha256:" + "c" * 64,
        )
        self.assertIn("gatehouse-security-state", client.issues[0].body)

    def test_lockfile_title(self) -> None:
        self.assertEqual(
            scan.issue_title("lockfile", "apps/api/package-lock.json"),
            "[security] dependency findings in apps/api/package-lock.json",
        )

    def test_unchanged_fingerprint_and_context_is_a_noop(self) -> None:
        findings = self.findings([vulnerability()])
        client = FakeGitHub()
        scan.reconcile(
            client,
            subject="node:22",
            subject_type="container",
            findings=findings,
            context={"drift": "current", "scanned_at": "2026-01-01"},
        )
        writes_before = [action for action in client.actions if action[0] != "list"]
        self.assertEqual(scan.reconcile(
            client,
            subject="node:22",
            subject_type="container",
            findings=findings,
            context={"drift": "current", "scanned_at": "2026-01-01"},
        ), "unchanged")
        writes_after = [action for action in client.actions if action[0] != "list"]
        self.assertEqual(writes_before, writes_after)

    def test_context_change_rewrites_body_without_comment(self) -> None:
        findings = self.findings([vulnerability()])
        client = FakeGitHub()
        scan.reconcile(
            client,
            subject="node:22",
            subject_type="container",
            findings=findings,
            context={"drift": "current"},
        )
        action = scan.reconcile(
            client,
            subject="node:22",
            subject_type="container",
            findings=findings,
            context={"drift": "stale"},
        )
        self.assertEqual(action, "context-updated")
        self.assertFalse(any(entry[0] == "comment" for entry in client.actions))

    def test_changed_findings_add_one_comment_and_refresh_body(self) -> None:
        client = FakeGitHub()
        first = self.findings([vulnerability()])
        scan.reconcile(
            client,
            subject="node:22",
            subject_type="container",
            findings=first,
            context={},
        )
        second = self.findings(
            [vulnerability(), vulnerability(advisory="CVE-2026-9999", package="zlib")]
        )
        action = scan.reconcile(
            client,
            subject="node:22",
            subject_type="container",
            findings=second,
            context={},
        )
        self.assertEqual(action, "updated")
        comments = [entry for entry in client.actions if entry[0] == "comment"]
        self.assertEqual(len(comments), 1)
        self.assertIn("CVE-2026-9999", json.dumps(second, default=lambda value: value.key))

    def test_clean_closes_open_issue_once(self) -> None:
        client = FakeGitHub()
        findings = self.findings([vulnerability()])
        scan.reconcile(
            client,
            subject="node:22",
            subject_type="container",
            findings=findings,
            context={},
        )
        action = scan.reconcile(
            client,
            subject="node:22",
            subject_type="container",
            findings=[],
            context={},
        )
        self.assertEqual(action, "closed")
        self.assertEqual(
            [entry for entry in client.actions if entry[0] == "comment"], [("comment", 1)]
        )

    def test_clean_does_nothing_for_closed_or_absent_issue(self) -> None:
        client = FakeGitHub()
        self.assertEqual(
            scan.reconcile(
                client,
                subject="node:22",
                subject_type="container",
                findings=[],
                context={},
            ),
            "clean",
        )
        self.assertEqual(client.actions, [("list", None)])

    def test_closed_issue_is_reopened_when_findings_return(self) -> None:
        client = FakeGitHub()
        scan.reconcile(
            client,
            subject="node:22",
            subject_type="container",
            findings=self.findings([vulnerability()]),
            context={},
        )
        scan.reconcile(
            client,
            subject="node:22",
            subject_type="container",
            findings=[],
            context={},
        )
        action = scan.reconcile(
            client,
            subject="node:22",
            subject_type="container",
            findings=self.findings([vulnerability()]),
            context={},
        )
        self.assertEqual(action, "reopened")
        self.assertIn(("reopen", 1), client.actions)

    def test_dry_run_does_not_touch_github(self) -> None:
        client = FakeGitHub()
        action = scan.reconcile(
            client,
            subject="node:22",
            subject_type="container",
            findings=self.findings([vulnerability()]),
            context={},
            dry_run=True,
        )
        self.assertEqual(action, "dry-run")
        self.assertEqual(client.actions, [])

    def test_missing_report_is_an_error(self) -> None:
        with self.assertRaises(scan.ScanError):
            scan.load_findings(self.root / "absent.json")

    def test_malformed_report_is_an_error(self) -> None:
        path = self.root / "bad.json"
        path.write_text("{not json", encoding="utf-8")
        with self.assertRaises(scan.ScanError):
            scan.load_findings(path)

    def test_empty_results_are_clean(self) -> None:
        self.assertEqual(self.findings([]), [])

    def test_fingerprint_is_order_independent(self) -> None:
        one = self.findings([vulnerability(), vulnerability(advisory="CVE-2026-0002")])
        two = list(reversed(one))
        self.assertEqual(scan.fingerprint(one), scan.fingerprint(two))


if __name__ == "__main__":
    unittest.main()
