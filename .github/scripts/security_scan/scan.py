#!/usr/bin/env python3
"""Security-scan helper for the scheduled Gatehouse scan.

Subcommands
-----------
``matrix``
    Derive base images from Dockerfiles and emit a GitHub Actions matrix.
``drift``
    Classify a Dockerfile base image against the current upstream digest.
``resolve``
    Turn the deployed release manifest into a matrix without a registry host.
``report``
    Reconcile one subject's findings into one GitHub issue.

The helper is standard-library only. It never calls AWS or Docker; the workflow
resolves digests and produces Trivy JSON, then passes both in. ``report``
accepts an injected ``gh`` executable and can be run with ``--dry-run``.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Iterable, Mapping, Protocol, Sequence

SHA_PATTERN = re.compile(r"^(?:[0-9a-f]{40}|[0-9a-f]{64})$")
DIGEST_PATTERN = re.compile(r"^sha256:[0-9a-f]{64}$")
REPOSITORY_PATTERN = re.compile(r"^[a-z0-9][a-z0-9._/-]*$")
FROM_PATTERN = re.compile(
    r"^\s*FROM\s+(?:--platform=\S+\s+)?(\S+)(?:\s+AS\s+(\S+))?\s*$",
    re.IGNORECASE,
)
MARKER_PATTERN = re.compile(r"<!-- gatehouse-security-state: (\{[^\n]*\}) -->")
SECURITY_LABEL = "security-scan"
MAX_ROWS = 100


class ScanError(Exception):
    """A scan input was missing or malformed; the workflow must stay red."""


# --------------------------------------------------------------------------
# Base image matrix
# --------------------------------------------------------------------------


@dataclass(frozen=True)
class Stage:
    index: int
    base: str
    alias: str


@dataclass(frozen=True)
class BaseImage:
    dockerfile: str
    service: str
    image: str
    tag: str
    digest: str
    stage: str
    role: str

    @property
    def pinned(self) -> bool:
        return bool(self.digest)

    def asdict(self) -> dict[str, Any]:
        return {
            "dockerfile": self.dockerfile,
            "service": self.service,
            "image": self.image,
            "tag": self.tag,
            "digest": self.digest,
            "pinned": self.pinned,
            "stage": self.stage,
            "role": self.role,
        }


def split_image(reference: str) -> tuple[str, str, str]:
    """Return ``(name, tag, digest)`` from an image reference."""
    digest = ""
    if "@" in reference:
        reference, digest = reference.split("@", 1)
    last_slash = reference.rfind("/")
    last_colon = reference.rfind(":")
    if last_colon > last_slash:
        name, tag = reference[:last_colon], reference[last_colon + 1 :]
    else:
        name, tag = reference, ""
    return name, tag, digest


def _read_from_lines(path: Path) -> list[Stage]:
    stages: list[Stage] = []
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except OSError as exc:
        raise ScanError(f"cannot read Dockerfile {path}: {exc}") from exc
    for line_number, line in enumerate(lines, start=1):
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        match = FROM_PATTERN.match(stripped)
        if not match:
            continue
        base = match.group(1)
        if base.startswith("--"):
            raise ScanError(f"{path}:{line_number}: unsupported FROM flags")
        stages.append(Stage(len(stages), base, match.group(2) or ""))
    if not stages:
        raise ScanError(f"{path}: no FROM line found")
    return stages


def _runtime_stages(stages: Sequence[Stage]) -> set[int]:
    aliases = {stage.alias.lower(): stage.index for stage in stages if stage.alias}
    runtime: set[int] = set()

    def mark(index: int) -> None:
        if index in runtime:
            return
        runtime.add(index)
        base = stages[index].base.lower()
        if base in aliases:
            mark(aliases[base])

    mark(len(stages) - 1)
    return runtime


def base_images_for(dockerfile: Path, repo_root: Path) -> list[BaseImage]:
    stages = _read_from_lines(dockerfile)
    runtime = _runtime_stages(stages)
    aliases = {stage.alias.lower() for stage in stages if stage.alias}
    try:
        relative = dockerfile.resolve().relative_to(repo_root.resolve()).as_posix()
    except ValueError:
        relative = dockerfile.as_posix()
    service = dockerfile.parent.name
    result: list[BaseImage] = []
    for stage in stages:
        # `FROM builder` is an internal stage reference, not an upstream image.
        # The external base of that stage is already represented separately.
        if stage.base.lower() in aliases:
            continue
        name, tag, digest = split_image(stage.base)
        result.append(
            BaseImage(
                dockerfile=relative,
                service=service,
                image=stage.base,
                tag=f"{name}:{tag}" if tag else name,
                digest=digest,
                stage=stage.alias or f"stage-{stage.index}",
                role="runtime" if stage.index in runtime else "build",
            )
        )
    return result


def command_matrix(args: argparse.Namespace) -> int:
    repo_root = Path(args.repo_root).resolve()
    images: list[BaseImage] = []
    for raw in args.dockerfile:
        path = Path(raw)
        if not path.is_absolute():
            path = repo_root / path
        images.extend(base_images_for(path, repo_root))
    if not images:
        raise ScanError("no Dockerfile produced a base image")
    print(json.dumps({"include": [image.asdict() for image in images]}, indent=2))
    return 0


# --------------------------------------------------------------------------
# Drift
# --------------------------------------------------------------------------


def classify_drift(image_ref: str, resolved_digest: str) -> dict[str, Any]:
    _, _, pinned = split_image(image_ref)
    resolved = resolved_digest.strip()
    if not pinned:
        status = "unpinned"
    elif not resolved:
        status = "unknown"
    elif resolved == pinned:
        status = "current"
    else:
        status = "stale"
    return {
        "image": image_ref,
        "pinned_digest": pinned,
        "resolved_digest": resolved,
        "status": status,
    }


def command_drift(args: argparse.Namespace) -> int:
    print(json.dumps(classify_drift(args.image_ref, args.resolved_digest), indent=2))
    return 0


# --------------------------------------------------------------------------
# Resolve the deployed release
# --------------------------------------------------------------------------


def command_resolve(args: argparse.Namespace) -> int:
    if not SHA_PATTERN.match(args.release):
        raise ScanError("release must be a 40- or 64-character lowercase hex commit SHA")
    try:
        manifest = json.loads(Path(args.manifest).read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise ScanError(f"cannot read release manifest: {exc}") from exc
    if not isinstance(manifest, dict):
        raise ScanError("release manifest must be a JSON object")
    if manifest.get("schema") != 1:
        raise ScanError("release manifest schema must be 1")
    if manifest.get("sha") != args.release:
        raise ScanError("release manifest SHA does not match the deployed SHA")
    images = manifest.get("images")
    if not isinstance(images, dict) or not images:
        raise ScanError("release manifest has no images")

    include = []
    for name, image in sorted(images.items()):
        if not isinstance(image, dict):
            raise ScanError(f"manifest image {name} must be an object")
        repository = image.get("repository")
        digest = image.get("digest")
        if not isinstance(repository, str) or not REPOSITORY_PATTERN.match(repository):
            raise ScanError(f"manifest image {name} has an invalid repository")
        if "amazonaws.com" in repository or "dkr.ecr" in repository:
            raise ScanError("manifest repository must not contain a registry host")
        if not isinstance(digest, str) or not DIGEST_PATTERN.match(digest):
            raise ScanError(f"manifest image {name} has an invalid digest")
        include.append(
            {
                "name": name,
                "repository": repository,
                "digest": digest,
                "release": args.release,
            }
        )
    print(json.dumps({"include": include}, indent=2))
    return 0


# --------------------------------------------------------------------------
# Findings and issue reconciliation
# --------------------------------------------------------------------------


@dataclass(frozen=True)
class Finding:
    advisory: str
    package: str
    installed_version: str
    fixed_version: str
    severity: str
    title: str

    @property
    def key(self) -> str:
        return "|".join(
            (self.advisory, self.package, self.installed_version, self.fixed_version)
        )


def load_findings(path: Path) -> list[Finding]:
    try:
        document = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise ScanError(f"cannot parse the Trivy report {path}: {exc}") from exc

    findings: list[Finding] = []
    if isinstance(document, dict) and "Results" in document:
        results = document.get("Results")
        if not isinstance(results, list):
            raise ScanError("Trivy report Results must be a list")
        for result in results:
            if not isinstance(result, dict):
                continue
            vulnerabilities = result.get("Vulnerabilities") or []
            if not isinstance(vulnerabilities, list):
                raise ScanError("Trivy Vulnerabilities must be a list")
            for item in vulnerabilities:
                if not isinstance(item, dict):
                    continue
                findings.append(_finding_from_trivy(item))
    elif isinstance(document, list):
        for item in document:
            if not isinstance(item, dict):
                raise ScanError("normalized findings must be objects")
            findings.append(_finding_from_normalized(item))
    else:
        raise ScanError("unrecognised findings format: expected Trivy JSON or a list")

    deduped: dict[str, Finding] = {}
    for finding in findings:
        deduped.setdefault(finding.key, finding)
    return sorted(deduped.values(), key=lambda finding: finding.key)


def _finding_from_trivy(item: Mapping[str, Any]) -> Finding:
    return Finding(
        advisory=str(item.get("VulnerabilityID", "")),
        package=str(item.get("PkgName", "")),
        installed_version=str(item.get("InstalledVersion", "")),
        fixed_version=str(item.get("FixedVersion", "")),
        severity=str(item.get("Severity", "UNKNOWN")).upper(),
        title=str(item.get("Title", "")),
    )


def _finding_from_normalized(item: Mapping[str, Any]) -> Finding:
    return Finding(
        advisory=str(item.get("advisory", item.get("VulnerabilityID", ""))),
        package=str(item.get("package", item.get("PkgName", ""))),
        installed_version=str(
            item.get("installed_version", item.get("InstalledVersion", ""))
        ),
        fixed_version=str(item.get("fixed_version", item.get("FixedVersion", ""))),
        severity=str(item.get("severity", item.get("Severity", "UNKNOWN"))).upper(),
        title=str(item.get("title", item.get("Title", ""))),
    )


def fingerprint(findings: Iterable[Finding]) -> str:
    keys = sorted(finding.key for finding in findings)
    return hashlib.sha256("\n".join(keys).encode("utf-8")).hexdigest()


def context_hash(context: Mapping[str, Any]) -> str:
    canonical = json.dumps(context, sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(canonical.encode("utf-8")).hexdigest()


def issue_title(subject_type: str, subject: str) -> str:
    if subject_type == "lockfile":
        return f"[security] dependency findings in {subject}"
    return f"[security] container findings in {subject}"


def _render_findings_table(findings: Sequence[Finding]) -> str:
    if not findings:
        return "_No findings._"
    lines = [
        "| Severity | Package | Installed | Fixed | Advisory |",
        "|---|---|---|---|---|",
    ]
    for finding in findings[:MAX_ROWS]:
        lines.append(
            "| {severity} | `{package}` | `{installed}` | `{fixed}` | {advisory} |".format(
                severity=finding.severity,
                package=finding.package,
                installed=finding.installed_version or "unknown",
                fixed=finding.fixed_version or "unfixed",
                advisory=finding.advisory,
            )
        )
    if len(findings) > MAX_ROWS:
        lines.append(
            f"\n_Showing {MAX_ROWS} of {len(findings)} findings; see the run artifact for the full report._"
        )
    return "\n".join(lines)


def _render_context(context: Mapping[str, Any]) -> str:
    if not context:
        return "_No context recorded._"
    lines = ["| Field | Value |", "|---|---|"]
    for key, value in sorted(context.items()):
        lines.append(f"| {key} | `{value}` |")
    return "\n".join(lines)


def render_body(
    subject: str,
    subject_type: str,
    findings: Sequence[Finding],
    context: Mapping[str, Any],
) -> str:
    marker = {
        "fingerprint": fingerprint(findings),
        "context": context_hash(context),
        "subject": subject,
        "subject_type": subject_type,
    }
    return "\n".join(
        [
            f"# {issue_title(subject_type, subject)}",
            "",
            "This issue is maintained by the scheduled security scan. It is not a"
            " statement that the release path is broken: findings never fail the scan run.",
            "",
            f"**Findings:** {len(findings)}",
            "",
            _render_findings_table(findings),
            "",
            "## Scan context",
            "",
            _render_context(context),
            "",
            f"<!-- gatehouse-security-state: {json.dumps(marker, separators=(',', ':'))} -->",
            "",
        ]
    )


def render_summary(subject: str, findings: Sequence[Finding]) -> str:
    return "\n".join(
        [
            f"### {subject}",
            "",
            f"Findings: **{len(findings)}**",
            "",
            _render_findings_table(findings),
            "",
        ]
    )


def parse_marker(body: str) -> dict[str, Any] | None:
    match = MARKER_PATTERN.search(body or "")
    if not match:
        return None
    try:
        marker = json.loads(match.group(1))
    except json.JSONDecodeError:
        return None
    return marker if isinstance(marker, dict) else None


@dataclass
class Issue:
    number: int
    title: str
    state: str
    body: str


class GitHub(Protocol):
    def list_issues(self) -> list[Issue]: ...
    def ensure_label(self, name: str) -> None: ...
    def create_issue(self, title: str, body: str, labels: Sequence[str]) -> None: ...
    def update_body(self, number: int, body: str) -> None: ...
    def comment(self, number: int, body: str) -> None: ...
    def close(self, number: int) -> None: ...
    def reopen(self, number: int) -> None: ...


class GhClient:
    """Thin wrapper around ``gh`` with no shell interpolation."""

    def __init__(self, gh: str = "gh") -> None:
        self.gh = gh

    def _run(
        self, args: Sequence[str], input_text: str | None = None, check: bool = True
    ) -> subprocess.CompletedProcess[str]:
        result = subprocess.run(
            [self.gh, *args],
            input=input_text,
            text=True,
            capture_output=True,
            check=False,
        )
        if check and result.returncode != 0:
            raise ScanError(
                f"gh {' '.join(args[:2])} failed with exit {result.returncode}: "
                f"{result.stderr.strip()}"
            )
        return result

    def list_issues(self) -> list[Issue]:
        result = self._run(
            [
                "issue",
                "list",
                "--label",
                SECURITY_LABEL,
                "--state",
                "all",
                "--limit",
                "200",
                "--json",
                "number,title,state,body",
            ]
        )
        try:
            payload = json.loads(result.stdout or "[]")
        except json.JSONDecodeError as exc:
            raise ScanError(f"could not parse gh issue list output: {exc}") from exc
        return [
            Issue(
                number=int(item["number"]),
                title=str(item["title"]),
                state=str(item["state"]),
                body=str(item.get("body") or ""),
            )
            for item in payload
        ]

    def ensure_label(self, name: str) -> None:
        self._run(
            [
                "label",
                "create",
                name,
                "--color",
                "B60205",
                "--description",
                "Maintained by the Gatehouse scheduled security scan",
            ],
            check=False,
        )

    def create_issue(self, title: str, body: str, labels: Sequence[str]) -> None:
        args = ["issue", "create", "--title", title, "--body-file", "-"]
        for label in labels:
            args.extend(["--label", label])
        self._run(args, input_text=body)

    def update_body(self, number: int, body: str) -> None:
        self._run(["issue", "edit", str(number), "--body-file", "-"], input_text=body)

    def comment(self, number: int, body: str) -> None:
        self._run(["issue", "comment", str(number), "--body-file", "-"], input_text=body)

    def close(self, number: int) -> None:
        self._run(["issue", "close", str(number)])

    def reopen(self, number: int) -> None:
        self._run(["issue", "reopen", str(number)])


def reconcile(
    client: GitHub,
    *,
    subject: str,
    subject_type: str,
    findings: Sequence[Finding],
    context: Mapping[str, Any],
    dry_run: bool = False,
) -> str:
    """Apply the issue lifecycle for one subject. Returns a short action name."""
    if dry_run:
        return "dry-run"

    title = issue_title(subject_type, subject)
    existing = [issue for issue in client.list_issues() if issue.title == title]
    issue = existing[0] if existing else None
    body = render_body(subject, subject_type, findings, context)

    if not findings:
        if issue is None or issue.state.upper() != "OPEN":
            return "clean"
        client.comment(
            issue.number,
            "No findings remain for this subject. Closing the issue. "
            "The scan completed successfully; this is not a pipeline failure.",
        )
        client.close(issue.number)
        return "closed"

    if issue is None:
        client.ensure_label(SECURITY_LABEL)
        client.create_issue(title, body, [SECURITY_LABEL])
        return "created"

    if issue.state.upper() == "CLOSED":
        client.reopen(issue.number)
        client.update_body(issue.number, body)
        return "reopened"

    previous = parse_marker(issue.body)
    new_fingerprint = fingerprint(findings)
    new_context = context_hash(context)
    if previous and previous.get("fingerprint") == new_fingerprint:
        if previous.get("context") == new_context and previous.get("subject") == subject:
            return "unchanged"
        client.update_body(issue.number, body)
        return "context-updated"

    delta = "\n".join(
        [
            "The finding set changed since the last scan.",
            "",
            f"- previous fingerprint: `{previous.get('fingerprint') if previous else 'none'}`",
            f"- new fingerprint: `{new_fingerprint}`",
            f"- current findings: **{len(findings)}**",
            "",
            _render_findings_table(findings),
            "",
            f"Context: `{json.dumps(dict(context), sort_keys=True)}`",
        ]
    )
    client.comment(issue.number, delta)
    client.update_body(issue.number, body)
    return "updated"


def command_report(args: argparse.Namespace) -> int:
    if args.subject_type not in {"container", "lockfile"}:
        raise ScanError("subject type must be container or lockfile")
    findings = load_findings(Path(args.trivy_json))
    try:
        context = json.loads(args.context_json)
    except json.JSONDecodeError as exc:
        raise ScanError(f"--context-json is not valid JSON: {exc}") from exc
    if not isinstance(context, dict):
        raise ScanError("--context-json must be a JSON object")

    print(render_summary(args.subject, findings))
    client = GhClient(args.gh)
    action = reconcile(
        client,
        subject=args.subject,
        subject_type=args.subject_type,
        findings=findings,
        context=context,
        dry_run=args.dry_run,
    )
    print(f"security-report: {action} for {args.subject}")
    return 0


# --------------------------------------------------------------------------
# CLI
# --------------------------------------------------------------------------


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)

    matrix = subparsers.add_parser("matrix", help="derive base images from Dockerfiles")
    matrix.add_argument("--dockerfile", action="append", required=True)
    matrix.add_argument("--repo-root", default=".")
    matrix.set_defaults(handler=command_matrix)

    drift = subparsers.add_parser("drift", help="classify base image drift")
    drift.add_argument("--image-ref", required=True)
    drift.add_argument("--resolved-digest", default="")
    drift.set_defaults(handler=command_drift)

    resolve = subparsers.add_parser("resolve", help="resolve a deployed manifest")
    resolve.add_argument("--release", required=True)
    resolve.add_argument("--manifest", required=True)
    resolve.set_defaults(handler=command_resolve)

    report = subparsers.add_parser("report", help="reconcile findings into one issue")
    report.add_argument("--subject", required=True)
    report.add_argument("--subject-type", required=True, choices=("container", "lockfile"))
    report.add_argument("--trivy-json", required=True)
    report.add_argument("--context-json", default="{}")
    report.add_argument("--gh", default="gh")
    report.add_argument("--dry-run", action="store_true")
    report.set_defaults(handler=command_report)

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        return int(args.handler(args))
    except ScanError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    except Exception as exc:  # noqa: BLE001 - the workflow must fail loudly
        print(f"error: unexpected failure: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
