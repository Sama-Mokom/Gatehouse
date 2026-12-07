#!/usr/bin/env python3
"""Validate ``platform.config.yaml`` and emit its workflow outputs.

The file is the reusability contract of the platform: workflows read it, the
SSM registration script reads it, and humans edit it.  Consequently the parser
is deliberately strict.  It rejects:

* unknown keys at every level (typos are not silently ignored);
* missing required keys and wrong types;
* duplicate YAML keys (YAML normally keeps the last one silently);
* duplicate image names, ECR repositories, or SSM document parameters;
* references to files, Dockerfiles, and compose services that do not exist;
* values that look like secrets, credentials, ARNs, account IDs, or emails.

Usage::

    python .github/scripts/platform_config.py validate
    python .github/scripts/platform_config.py outputs

``outputs`` writes GitHub Actions step outputs to ``$GITHUB_OUTPUT`` when that
variable is set, and otherwise prints them as JSON to stdout.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
from pathlib import Path
from typing import Any, Iterable

REPO_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_CONFIG = REPO_ROOT / "platform.config.yaml"

SLUG_RE = re.compile(r"^[a-z][a-z0-9]*$")
DISPLAY_NAME_RE = re.compile(r"^[A-Za-z][A-Za-z0-9-]*$")
ENVIRONMENT_RE = re.compile(r"^[a-z][a-z0-9-]*$")
BRANCH_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._/-]*$")
REGION_RE = re.compile(r"^[a-z]{2}(-[a-z]+)+-[0-9]+$")
IMAGE_NAME_RE = re.compile(r"^[a-z][a-z0-9-]*$")
REPOSITORY_RE = re.compile(r"^[a-z0-9][a-z0-9._/-]*$")
SSM_PARAMETER_NAME_RE = re.compile(r"^[A-Za-z][A-Za-z0-9]*$")
IDENTIFIER_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_-]*$")
SERVICE_NAME_RE = re.compile(r"^[a-zA-Z0-9][a-zA-Z0-9_.-]*$")
ECOSYSTEMS = frozenset({"npm", "pip", "docker", "gomod", "cargo", "composer"})

# Patterns that must never appear in a configuration file.  They are checked
# against every scalar so a well-meaning contributor cannot commit a secret in
# a field the schema does not even know about (which would also be rejected).
SECRET_PATTERNS: tuple[tuple[str, re.Pattern[str]], ...] = (
    ("an AWS access key ID", re.compile(r"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b")),
    ("a private key", re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----")),
    ("an ARN", re.compile(r"\barn:aws[a-z-]*:")),
    ("a 12-digit AWS account ID", re.compile(r"(?<![0-9])[0-9]{12}(?![0-9])")),
    ("a GitHub token", re.compile(r"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}\b")),
    ("an API token", re.compile(r"\bsk-[A-Za-z0-9]{20,}\b")),
    ("a Slack token", re.compile(r"\bxox[baprs]-[A-Za-z0-9-]{10,}\b")),
    ("an email address", re.compile(r"\b[^@\s]+@[^@\s]+\.[A-Za-z]{2,}\b")),
    ("a password assignment", re.compile(r"(?i)\bpassword\s*[:=]\s*\S+")),
)


class ConfigError(Exception):
    """One or more validation failures.  ``str(error)`` is newline separated."""

    def __init__(self, errors: Iterable[str]) -> None:
        self.errors = list(errors)
        super().__init__("\n".join(self.errors))


def _construct_mapping(loader: Any, node: Any, deep: bool = False) -> dict[Any, Any]:
    seen: set[Any] = set()
    mapping: dict[Any, Any] = {}
    for key_node, value_node in node.value:
        key = loader.construct_object(key_node, deep=deep)
        try:
            duplicate = key in seen
        except TypeError as exc:  # pragma: no cover - unhashable YAML keys
            raise ConfigError(
                [f"line {key_node.start_mark.line + 1}: mapping key is not a scalar"]
            ) from exc
        if duplicate:
            raise ConfigError(
                [
                    f"line {key_node.start_mark.line + 1}: duplicate key {key!r}; "
                    "remove one of the entries"
                ]
            )
        seen.add(key)
        mapping[key] = loader.construct_object(value_node, deep=deep)
    return mapping


def _unique_key_loader() -> type[Any]:
    """Build (once) a SafeLoader subclass that rejects duplicate mapping keys."""
    global _LOADER

    if _LOADER is None:
        import yaml

        class UniqueKeyLoader(yaml.SafeLoader):
            pass

        UniqueKeyLoader.add_constructor("tag:yaml.org,2002:map", _construct_mapping)
        _LOADER = UniqueKeyLoader
    return _LOADER


_LOADER: type[Any] | None = None


def _rel(path: Path, root: Path) -> str:
    try:
        return path.relative_to(root).as_posix()
    except ValueError:
        return str(path)


class _Validator:
    def __init__(self, repo_root: Path) -> None:
        self.root = repo_root
        self.errors: list[str] = []

    # -- primitive helpers -------------------------------------------------
    def error(self, path: str, message: str) -> None:
        self.errors.append(f"{path}: {message}")

    def mapping(
        self,
        value: Any,
        path: str,
        required: tuple[str, ...],
        optional: tuple[str, ...] = (),
    ) -> dict[str, Any] | None:
        if not isinstance(value, dict):
            self.error(path, f"must be a mapping, got {type(value).__name__}")
            return None
        unknown = sorted(set(value) - set(required) - set(optional))
        for key in unknown:
            self.error(
                f"{path}.{key}",
                "unknown key; remove it or add it to the documented contract",
            )
        for key in required:
            if key not in value:
                self.error(f"{path}.{key}", "is required")
        return value

    def string(
        self,
        value: Any,
        path: str,
        *,
        pattern: re.Pattern[str] | None = None,
        description: str = "a non-empty string",
        max_length: int = 256,
    ) -> str | None:
        if not isinstance(value, str) or not value.strip():
            self.error(path, f"must be {description}")
            return None
        if len(value) > max_length:
            self.error(path, f"must be at most {max_length} characters")
            return None
        if pattern is not None and not pattern.match(value):
            self.error(path, f"must match {pattern.pattern}, got {value!r}")
            return None
        return value

    def integer(self, value: Any, path: str, minimum: int, maximum: int) -> int | None:
        if isinstance(value, bool) or not isinstance(value, int):
            self.error(path, "must be an integer")
            return None
        if not minimum <= value <= maximum:
            self.error(path, f"must be between {minimum} and {maximum}")
            return None
        return value

    def path_exists(self, value: Any, path: str, *, directory: bool = False) -> str | None:
        raw = self.string(value, path)
        if raw is None:
            return None
        if raw.startswith("/") or ".." in Path(raw).parts:
            self.error(path, f"must be a relative path inside the repository, got {raw!r}")
            return None
        target = (self.root / raw).resolve()
        try:
            target.relative_to(self.root.resolve())
        except ValueError:
            self.error(path, f"must resolve inside the repository, got {raw!r}")
            return None
        if directory and not target.is_dir():
            self.error(path, f"directory does not exist: {raw}")
            return None
        if not directory and not target.is_file():
            self.error(path, f"file does not exist: {raw}")
            return None
        return raw

    # -- sections ----------------------------------------------------------
    def validate(self, config: Any) -> dict[str, Any] | None:
        top = self.mapping(
            config,
            "config",
            required=("project", "aws", "images", "compose", "health", "lockfiles"),
        )
        if top is None:
            return None

        self._scan_for_secrets(config, "config")

        project = self.mapping(
            top.get("project", {}),
            "project",
            required=("slug", "display_name", "release_branch", "environment"),
        )
        aws = self.mapping(
            top.get("aws", {}),
            "aws",
            required=(
                "region",
                "parameter_prefix",
                "ssm_document",
                "ssm_document_version",
            ),
        )
        compose = self.mapping(
            top.get("compose", {}),
            "compose",
            required=("local_file", "staging_file", "staging_env_example"),
        )
        health = self.mapping(
            top.get("health", {}),
            "health",
            required=("db_service", "api_service", "worker_service", "web_service"),
        )

        slug = self._validate_project(project)
        self._validate_aws(aws, slug, project)
        image_names = self._validate_images(top.get("images", {}), slug)
        local_file = staging_file = None
        if compose is not None:
            local_file = self.path_exists(compose.get("local_file"), "compose.local_file")
            staging_file = self.path_exists(
                compose.get("staging_file"), "compose.staging_file"
            )
            self.path_exists(
                compose.get("staging_env_example"), "compose.staging_env_example"
            )

        services = self._validate_health(health)
        self._validate_compose(local_file, staging_file, services, image_names)
        self._validate_lockfiles(top.get("lockfiles", []))

        if self.errors:
            return None
        return top

    def _validate_project(self, project: dict[str, Any] | None) -> str | None:
        if project is None:
            return None
        slug = self.string(
            project.get("slug"), "project.slug", pattern=SLUG_RE, description="a lowercase slug"
        )
        self.string(
            project.get("display_name"),
            "project.display_name",
            pattern=DISPLAY_NAME_RE,
            description="letters, digits, and hyphens (SSM document names forbid spaces)",
            max_length=64,
        )
        branch = self.string(
            project.get("release_branch"),
            "project.release_branch",
            pattern=BRANCH_RE,
            description="a branch name",
            max_length=128,
        )
        if branch and (
            ".." in branch or branch.endswith("/") or branch.endswith(".lock")
        ):
            self.error("project.release_branch", f"is not a safe branch name: {branch!r}")
        self.string(
            project.get("environment"),
            "project.environment",
            pattern=ENVIRONMENT_RE,
            description="a lowercase environment name",
            max_length=32,
        )
        return slug

    def _validate_aws(
        self,
        aws: dict[str, Any] | None,
        slug: str | None,
        project: dict[str, Any] | None,
    ) -> None:
        if aws is None:
            return
        self.string(
            aws.get("region"),
            "aws.region",
            pattern=REGION_RE,
            description="an AWS region such as eu-west-1",
            max_length=32,
        )
        prefix = self.string(
            aws.get("parameter_prefix"),
            "aws.parameter_prefix",
            description="an SSM parameter prefix such as /gatehouse",
            max_length=128,
        )
        if prefix is not None:
            if not re.match(r"^/[a-z][a-z0-9]*(/[a-z0-9-]+)*$", prefix):
                self.error(
                    "aws.parameter_prefix",
                    f"must be a slash-separated SSM prefix, got {prefix!r}",
                )
            elif slug is not None and prefix != f"/{slug}":
                self.error(
                    "aws.parameter_prefix",
                    f"must equal '/{slug}' to match project.slug, got {prefix!r}",
                )
        document = self.string(
            aws.get("ssm_document"),
            "aws.ssm_document",
            description="an SSM document name",
            max_length=128,
        )
        display = project.get("display_name") if project else None
        if (
            document is not None
            and isinstance(display, str)
            and document != f"{display}-DeployStaging"
        ):
            self.error(
                "aws.ssm_document",
                f"must equal '{display}-DeployStaging', got {document!r}",
            )
        if document is not None and not re.match(r"^[A-Za-z0-9_.-]{3,128}$", document):
            self.error(
                "aws.ssm_document",
                "must use only letters, digits, hyphens, underscores, and dots",
            )
        self.integer(
            aws.get("ssm_document_version"),
            "aws.ssm_document_version",
            minimum=1,
            maximum=10_000,
        )

    def _validate_images(self, images: Any, slug: str | None) -> set[str]:
        if not isinstance(images, dict) or not images:
            self.error("images", "must be a non-empty mapping of service name to image")
            return set()
        names: set[str] = set()
        repositories: dict[str, str] = {}
        parameters: dict[str, str] = {}
        for name, raw in sorted(images.items()):
            path = f"images.{name}"
            if not isinstance(name, str) or not IMAGE_NAME_RE.match(name):
                self.error(path, "image name must be lowercase letters, digits, and hyphens")
                continue
            names.add(name)
            image = self.mapping(
                raw,
                path,
                required=("context", "dockerfile", "repository", "ssm_parameter"),
                optional=("smoke", "version", "runtime_config"),
            )
            if image is None:
                continue
            self.path_exists(image.get("context"), f"{path}.context", directory=True)
            self.path_exists(image.get("dockerfile"), f"{path}.dockerfile")
            repository = self.string(
                image.get("repository"),
                f"{path}.repository",
                pattern=REPOSITORY_RE,
                description="an ECR repository name",
                max_length=256,
            )
            if repository is not None:
                if slug is not None and not repository.startswith(f"{slug}/"):
                    self.error(
                        f"{path}.repository",
                        f"must start with '{slug}/' to match project.slug",
                    )
                if repository in repositories:
                    self.error(
                        f"{path}.repository",
                        f"duplicates images.{repositories[repository]}.repository",
                    )
                repositories[repository] = name
            parameter = self.string(
                image.get("ssm_parameter"),
                f"{path}.ssm_parameter",
                pattern=SSM_PARAMETER_NAME_RE,
                description="an SSM document parameter name",
                max_length=64,
            )
            if parameter is not None:
                if parameter in parameters:
                    self.error(
                        f"{path}.ssm_parameter",
                        f"duplicates images.{parameters[parameter]}.ssm_parameter",
                    )
                parameters[parameter] = name

            smoke = self.mapping(
                image.get("smoke"),
                f"{path}.smoke",
                required=("port", "path", "expect"),
            )
            if smoke is not None:
                self.integer(smoke.get("port"), f"{path}.smoke.port", 1, 65535)
                smoke_path = self.string(
                    smoke.get("path"),
                    f"{path}.smoke.path",
                    description="an absolute HTTP path",
                    max_length=256,
                )
                if smoke_path is not None and not smoke_path.startswith("/"):
                    self.error(f"{path}.smoke.path", "must start with '/'")
                self.integer(smoke.get("expect"), f"{path}.smoke.expect", 100, 599)

            if "version" in image:
                version = self.mapping(
                    image.get("version"),
                    f"{path}.version",
                    required=("path", "sha_field", "time_field"),
                )
                if version is not None:
                    self._http_path(version.get("path"), f"{path}.version.path")
                    self.string(
                        version.get("sha_field"),
                        f"{path}.version.sha_field",
                        pattern=IDENTIFIER_RE,
                        description="a JSON field name",
                        max_length=64,
                    )
                    self.string(
                        version.get("time_field"),
                        f"{path}.version.time_field",
                        pattern=IDENTIFIER_RE,
                        description="a JSON field name",
                        max_length=64,
                    )

            if "runtime_config" in image:
                runtime = self.mapping(
                    image.get("runtime_config"),
                    f"{path}.runtime_config",
                    required=("path", "meta_name", "sha_field"),
                )
                if runtime is not None:
                    self._http_path(runtime.get("path"), f"{path}.runtime_config.path")
                    self.string(
                        runtime.get("meta_name"),
                        f"{path}.runtime_config.meta_name",
                        pattern=re.compile(r"^[a-z][a-z0-9-]*$"),
                        description="a lowercase meta tag name",
                        max_length=64,
                    )
                    self.string(
                        runtime.get("sha_field"),
                        f"{path}.runtime_config.sha_field",
                        pattern=IDENTIFIER_RE,
                        description="a JavaScript property name",
                        max_length=64,
                    )
        return names

    def _http_path(self, value: Any, path: str) -> None:
        raw = self.string(value, path, description="an absolute HTTP path", max_length=256)
        if raw is not None and not raw.startswith("/"):
            self.error(path, "must start with '/'")

    def _validate_health(self, health: dict[str, Any] | None) -> set[str]:
        services: set[str] = set()
        if health is None:
            return services
        for key in ("db_service", "api_service", "worker_service", "web_service"):
            name = self.string(
                health.get(key),
                f"health.{key}",
                pattern=SERVICE_NAME_RE,
                description="a compose service name",
                max_length=64,
            )
            if name is not None:
                if name in services:
                    self.error(f"health.{key}", f"duplicates another health service ({name!r})")
                services.add(name)
        return services

    def _validate_compose(
        self,
        local_file: str | None,
        staging_file: str | None,
        services: set[str],
        image_names: set[str],
    ) -> None:
        for label, raw in (("compose.local_file", local_file), ("compose.staging_file", staging_file)):
            if raw is None:
                continue
            try:
                document = _load_yaml(self.root / raw)
            except ConfigError as exc:
                self.error(label, f"is not valid YAML: {exc}")
                continue
            if not isinstance(document, dict) or not isinstance(document.get("services"), dict):
                self.error(label, "must contain a 'services' mapping")
                continue
            compose_services = document["services"]
            for service in sorted(services):
                if service not in compose_services:
                    self.error(label, f"is missing the health service {service!r}")
            for name in sorted(image_names):
                if name not in compose_services:
                    self.error(label, f"is missing a service for image {name!r}")
            for service, definition in sorted(compose_services.items()):
                if not isinstance(definition, dict):
                    self.error(f"{label}.services.{service}", "must be a mapping")
                    continue
                if "build" in definition and "staging" in label:
                    self.error(
                        f"{label}.services.{service}.build",
                        "staging compose must consume immutable images; "
                        "building is forbidden on the deploy path",
                    )

    def _validate_lockfiles(self, lockfiles: Any) -> None:
        if not isinstance(lockfiles, list) or not lockfiles:
            self.error("lockfiles", "must be a non-empty list")
            return
        seen: set[str] = set()
        for index, raw in enumerate(lockfiles):
            path = f"lockfiles[{index}]"
            entry = self.mapping(raw, path, required=("path", "ecosystem"))
            if entry is None:
                continue
            lock_path = self.path_exists(entry.get("path"), f"{path}.path")
            if lock_path is not None:
                if lock_path in seen:
                    self.error(f"{path}.path", f"duplicate lockfile: {lock_path}")
                seen.add(lock_path)
            ecosystem = self.string(
                entry.get("ecosystem"),
                f"{path}.ecosystem",
                description="a supported ecosystem",
                max_length=32,
            )
            if ecosystem is not None and ecosystem not in ECOSYSTEMS:
                self.error(
                    f"{path}.ecosystem",
                    f"must be one of {', '.join(sorted(ECOSYSTEMS))}; got {ecosystem!r}",
                )
            if isinstance(entry.get("path"), str):
                expected = {
                    "npm": "package-lock.json",
                    "pip": "requirements.lock",
                    "docker": "Dockerfile",
                    "gomod": "go.sum",
                    "cargo": "Cargo.lock",
                    "composer": "composer.lock",
                }.get(ecosystem or "", "")
                if expected and Path(entry["path"]).name != expected:
                    self.error(
                        f"{path}.path",
                        f"ecosystem {ecosystem!r} expects a file named {expected}",
                    )

    def _scan_for_secrets(self, value: Any, path: str) -> None:
        if isinstance(value, dict):
            for key, child in value.items():
                self._scan_for_secrets(key, f"{path}.{key}")
                self._scan_for_secrets(child, f"{path}.{key}")
            return
        if isinstance(value, list):
            for index, child in enumerate(value):
                self._scan_for_secrets(child, f"{path}[{index}]")
            return
        if isinstance(value, str):
            for label, pattern in SECRET_PATTERNS:
                if pattern.search(value):
                    self.error(
                        path,
                        f"looks like {label}; account-specific and secret values "
                        "belong in GitHub variables or the host environment file",
                    )
                    return


def _load_yaml(path: Path) -> Any:
    import yaml  # imported lazily so --help works without PyYAML

    try:
        text = path.read_text(encoding="utf-8")
    except OSError as exc:
        raise ConfigError([f"{path}: cannot read file: {exc}"]) from exc
    try:
        return yaml.load(text, Loader=_unique_key_loader())
    except ConfigError:
        raise
    except yaml.YAMLError as exc:
        raise ConfigError([f"{path}: invalid YAML: {exc}"]) from exc


def load_config(path: Path | str = DEFAULT_CONFIG, repo_root: Path | str | None = None) -> dict[str, Any]:
    """Load and validate a platform configuration or raise :class:`ConfigError`."""
    config_path = Path(path).resolve()
    root = Path(repo_root).resolve() if repo_root else config_path.parent
    if not config_path.is_file():
        raise ConfigError([f"{config_path}: file does not exist"])
    try:
        document = _load_yaml(config_path)
    except ConfigError as exc:
        raise ConfigError(exc.errors) from exc
    validator = _Validator(root)
    config = validator.validate(document)
    if validator.errors or config is None:
        raise ConfigError(validator.errors or ["platform.config.yaml: invalid configuration"])
    return config


def build_outputs(config: dict[str, Any]) -> dict[str, str]:
    """Return the GitHub Actions outputs derived from a validated config."""
    images = []
    for name, image in sorted(config["images"].items()):
        images.append({"name": name, **image})
    lockfiles = list(config["lockfiles"])
    return {
        "project": config["project"]["slug"],
        "display_name": config["project"]["display_name"],
        "release_branch": config["project"]["release_branch"],
        "environment": config["project"]["environment"],
        "region": config["aws"]["region"],
        "parameter_prefix": config["aws"]["parameter_prefix"],
        "ssm_document": config["aws"]["ssm_document"],
        "ssm_document_version": str(config["aws"]["ssm_document_version"]),
        "images": json.dumps(images, separators=(",", ":"), sort_keys=True),
        "lockfiles": json.dumps(lockfiles, separators=(",", ":"), sort_keys=True),
        "services": json.dumps(config["health"], separators=(",", ":"), sort_keys=True),
    }


def write_github_outputs(outputs: dict[str, str], stream: Any) -> None:
    for key, value in outputs.items():
        # The heredoc form is safe for JSON values that contain newlines or '='.
        stream.write(f"{key}<<__GATEHOUSE_EOF__\n{value}\n__GATEHOUSE_EOF__\n")


def _parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Validate platform.config.yaml and emit workflow outputs.",
    )
    parser.add_argument(
        "command",
        nargs="?",
        choices=("validate", "outputs", "resolve"),
        default="validate",
        help="validate (default), outputs, or resolve one image service",
    )
    parser.add_argument("--service", default=None, help="image service name for 'resolve'")
    parser.add_argument("--path", default=str(DEFAULT_CONFIG), help="path to the config file")
    parser.add_argument(
        "--repo-root",
        default=None,
        help="repository root used to resolve paths (defaults to the config's directory)",
    )
    parser.add_argument("--quiet", action="store_true", help="suppress the success line")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = _parse_args(argv)
    try:
        config = load_config(args.path, args.repo_root)
    except ConfigError as exc:
        for error in exc.errors:
            print(f"error: {error}", file=sys.stderr)
        print(
            f"error: {Path(args.path).name} failed validation with "
            f"{len(exc.errors)} problem(s)",
            file=sys.stderr,
        )
        return 1

    outputs = build_outputs(config)
    if args.command == "outputs":
        github_output = os.environ.get("GITHUB_OUTPUT")
        if github_output:
            with open(github_output, "a", encoding="utf-8") as stream:
                write_github_outputs(outputs, stream)
        if not args.quiet:
            print(json.dumps(outputs, indent=2, sort_keys=True))
        return 0

    if args.command == "resolve":
        service = args.service
        if not service:
            print("error: --service is required for 'resolve'", file=sys.stderr)
            return 1
        image = config["images"].get(service)
        if image is None:
            known = ", ".join(sorted(config["images"]))
            print(
                f"error: unknown image service {service!r}; known services: {known}",
                file=sys.stderr,
            )
            return 1
        resolved = {
            "name": service,
            **image,
            "project": config["project"]["slug"],
            "display_name": config["project"]["display_name"],
            "parameter_prefix": config["aws"]["parameter_prefix"],
        }
        print(json.dumps(resolved, sort_keys=True))
        return 0

    if not args.quiet:
        print(
            f"platform.config.yaml: OK "
            f"({len(config['images'])} image(s), {len(config['lockfiles'])} lockfile(s), "
            f"project {config['project']['slug']!r})"
        )
    return 0


if __name__ == "__main__":
    sys.exit(main())
