"""Unit tests for the platform configuration validator.

The tests need no AWS account, Docker daemon, or network access. They build a
throwaway repository tree under ``.test-tmp/`` so file-existence checks run
against real files.
"""

from __future__ import annotations

import copy
import importlib.util
import json
import os
import shutil
import sys
import unittest
import uuid
from pathlib import Path
from typing import Any

import yaml

REPO_ROOT = Path(__file__).resolve().parents[3]
SCRIPT = Path(__file__).resolve().parents[1] / "platform_config.py"
TMP_ROOT = REPO_ROOT / ".test-tmp"


def _load_module() -> Any:
    spec = importlib.util.spec_from_file_location("platform_config_under_test", SCRIPT)
    if spec is None or spec.loader is None:  # pragma: no cover - import machinery
        raise RuntimeError(f"cannot import {SCRIPT}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


platform_config = _load_module()


def base_config() -> dict[str, Any]:
    return {
        "project": {
            "slug": "gatehouse",
            "display_name": "Gatehouse",
            "release_branch": "main",
            "environment": "staging",
        },
        "aws": {
            "region": "eu-west-1",
            "parameter_prefix": "/gatehouse",
            "ssm_document": "Gatehouse-DeployStaging",
            "ssm_document_version": 1,
        },
        "images": {
            "api": {
                "context": "apps/api",
                "dockerfile": "apps/api/Dockerfile",
                "repository": "gatehouse/api",
                "ssm_parameter": "ApiImage",
                "smoke": {"port": 8000, "path": "/healthz", "expect": 200},
                "version": {
                    "path": "/api/version",
                    "sha_field": "build_sha",
                    "time_field": "build_time",
                },
            },
            "web": {
                "context": "apps/web",
                "dockerfile": "apps/web/Dockerfile",
                "repository": "gatehouse/web",
                "ssm_parameter": "WebImage",
                "smoke": {"port": 80, "path": "/", "expect": 200},
                "runtime_config": {
                    "path": "/config.js",
                    "meta_name": "app-build",
                    "sha_field": "buildSha",
                },
            },
        },
        "compose": {
            "local_file": "deploy/compose.local.yaml",
            "staging_file": "deploy/compose.staging.yaml",
            "staging_env_example": "deploy/env/.env.staging.example",
        },
        "health": {
            "db_service": "db",
            "api_service": "api",
            "worker_service": "worker",
            "web_service": "web",
        },
        "lockfiles": [
            {"path": "apps/api/package-lock.json", "ecosystem": "npm"},
            {"path": "apps/web/package-lock.json", "ecosystem": "npm"},
        ],
    }


LOCAL_COMPOSE = """\
name: gatehouse-local
services:
  db:
    image: postgres:16.16-alpine
  api:
    build: {context: ../apps/api}
    image: gatehouse/api
  worker:
    build: {context: ../apps/api}
    image: gatehouse/api
  scheduler:
    build: {context: ../apps/api}
    image: gatehouse/api
  migrate:
    build: {context: ../apps/api}
    image: gatehouse/api
  web:
    build: {context: ../apps/web}
    image: gatehouse/web
"""

STAGING_COMPOSE = """\
name: gatehouse-staging
services:
  db:
    image: postgres:16.16-alpine
  api:
    image: ${API_IMAGE}
  worker:
    image: ${API_IMAGE}
  scheduler:
    image: ${API_IMAGE}
  web:
    image: ${WEB_IMAGE}
"""


class ValidatorTestCase(unittest.TestCase):
    def setUp(self) -> None:
        TMP_ROOT.mkdir(parents=True, exist_ok=True)
        self.root = TMP_ROOT / uuid.uuid4().hex
        (self.root / "apps/api").mkdir(parents=True)
        (self.root / "apps/web").mkdir(parents=True)
        (self.root / "deploy/env").mkdir(parents=True)
        (self.root / "apps/api/Dockerfile").write_text("FROM scratch\n", encoding="utf-8")
        (self.root / "apps/web/Dockerfile").write_text("FROM scratch\n", encoding="utf-8")
        (self.root / "apps/api/package-lock.json").write_text("{}\n", encoding="utf-8")
        (self.root / "apps/web/package-lock.json").write_text("{}\n", encoding="utf-8")
        (self.root / "deploy/compose.local.yaml").write_text(LOCAL_COMPOSE, encoding="utf-8")
        (self.root / "deploy/compose.staging.yaml").write_text(
            STAGING_COMPOSE, encoding="utf-8"
        )
        (self.root / "deploy/env/.env.staging.example").write_text(
            "APP_BUILD_SHA=example\n", encoding="utf-8"
        )
        self.config = base_config()
        self.write_config()
        self.addCleanup(shutil.rmtree, self.root, True)

    @property
    def config_path(self) -> Path:
        return self.root / "platform.config.yaml"

    def write_config(self, config: dict[str, Any] | None = None) -> None:
        payload = self.config if config is None else config
        self.config_path.write_text(yaml.safe_dump(payload, sort_keys=False), encoding="utf-8")

    def write_raw(self, text: str) -> None:
        self.config_path.write_text(text, encoding="utf-8")

    def load(self) -> dict[str, Any]:
        return platform_config.load_config(self.config_path, repo_root=self.root)

    def errors(self) -> list[str]:
        with self.assertRaises(platform_config.ConfigError) as raised:
            self.load()
        return raised.exception.errors

    def assert_error(self, needle: str) -> None:
        errors = self.errors()
        joined = "\n".join(errors)
        self.assertIn(needle, joined, f"expected {needle!r} in errors:\n{joined}")

    # -- positive path -----------------------------------------------------
    def test_valid_configuration_loads(self) -> None:
        config = self.load()
        self.assertEqual(config["project"]["slug"], "gatehouse")
        self.assertEqual(sorted(config["images"]), ["api", "web"])

    # -- structure ---------------------------------------------------------
    def test_rejects_unknown_top_level_key(self) -> None:
        self.config["unexpected"] = "value"
        self.write_config()
        self.assert_error("config.unexpected: unknown key")

    def test_rejects_unknown_nested_key(self) -> None:
        self.config["images"]["api"]["surprise"] = True
        self.write_config()
        self.assert_error("images.api.surprise: unknown key")

    def test_rejects_missing_required_key(self) -> None:
        del self.config["aws"]["region"]
        self.write_config()
        self.assert_error("aws.region: is required")

    def test_rejects_duplicate_yaml_key(self) -> None:
        self.write_raw(
            "project:\n"
            "  slug: gatehouse\n"
            "  slug: other\n"
            "  display_name: Gatehouse\n"
            "  release_branch: main\n"
            "  environment: staging\n"
        )
        self.assert_error("duplicate key 'slug'")

    def test_rejects_invalid_yaml(self) -> None:
        self.write_raw("project: [unclosed\n")
        self.assert_error("invalid YAML")

    # -- naming and secrets ------------------------------------------------
    def test_rejects_uppercase_slug(self) -> None:
        self.config["project"]["slug"] = "Gatehouse"
        self.write_config()
        self.assert_error("project.slug: must match")

    def test_rejects_aws_access_key(self) -> None:
        self.config["project"]["display_name"] = "AKIA1234567890ABCDEF"
        self.write_config()
        self.assert_error("AWS access key ID")

    def test_rejects_account_id(self) -> None:
        self.config["project"]["display_name"] = "Gatehouse123456789012"
        self.write_config()
        self.assert_error("12-digit AWS account ID")

    def test_rejects_private_key(self) -> None:
        self.config["project"]["display_name"] = "-----BEGIN RSA PRIVATE KEY-----"
        self.write_config()
        self.assert_error("private key")

    def test_rejects_email_address(self) -> None:
        self.config["images"]["api"]["repository"] = "gatehouse/admin@example.com"
        self.write_config()
        self.assert_error("email address")

    def test_rejects_arn(self) -> None:
        self.config["images"]["api"]["ssm_parameter"] = "arn:aws:ssm:eu-west-1"
        self.write_config()
        self.assert_error("an ARN")

    # -- cross references --------------------------------------------------
    def test_rejects_duplicate_ssm_parameter(self) -> None:
        self.config["images"]["web"]["ssm_parameter"] = "ApiImage"
        self.write_config()
        self.assert_error("duplicates images.api.ssm_parameter")

    def test_rejects_duplicate_repository(self) -> None:
        self.config["images"]["web"]["repository"] = "gatehouse/api"
        self.write_config()
        self.assert_error("duplicates images.api.repository")

    def test_rejects_repository_outside_slug(self) -> None:
        self.config["images"]["api"]["repository"] = "someone/api"
        self.write_config()
        self.assert_error("must start with 'gatehouse/'")

    def test_rejects_missing_dockerfile(self) -> None:
        self.config["images"]["api"]["dockerfile"] = "apps/api/Missing.Dockerfile"
        self.write_config()
        self.assert_error("file does not exist")

    def test_rejects_parameter_prefix_mismatch(self) -> None:
        self.config["aws"]["parameter_prefix"] = "/other"
        self.write_config()
        self.assert_error("must equal '/gatehouse'")

    def test_rejects_bad_region(self) -> None:
        self.config["aws"]["region"] = "eu-west"
        self.write_config()
        self.assert_error("aws.region: must match")

    def test_rejects_out_of_range_port(self) -> None:
        self.config["images"]["api"]["smoke"]["port"] = 70000
        self.write_config()
        self.assert_error("between 1 and 65535")

    def test_rejects_duplicate_lockfile(self) -> None:
        self.config["lockfiles"].append(
            {"path": "apps/api/package-lock.json", "ecosystem": "npm"}
        )
        self.write_config()
        self.assert_error("duplicate lockfile")

    def test_rejects_unknown_ecosystem(self) -> None:
        self.config["lockfiles"][0]["ecosystem"] = "maven"
        self.write_config()
        self.assert_error("must be one of")

    # -- compose contract --------------------------------------------------
    def test_rejects_missing_health_service(self) -> None:
        (self.root / "deploy/compose.local.yaml").write_text(
            LOCAL_COMPOSE.replace(
                "  worker:\n    build: {context: ../apps/api}\n    image: gatehouse/api\n",
                "",
            ),
            encoding="utf-8",
        )
        self.assert_error("missing the health service 'worker'")

    def test_rejects_staging_build(self) -> None:
        (self.root / "deploy/compose.staging.yaml").write_text(
            STAGING_COMPOSE.replace(
                "    image: ${API_IMAGE}", "    build: ../apps/api\n    image: ${API_IMAGE}"
            ),
            encoding="utf-8",
        )
        self.assert_error("building is forbidden on the deploy path")

    # -- outputs -----------------------------------------------------------
    def test_outputs_are_json_serialisable(self) -> None:
        outputs = platform_config.build_outputs(self.load())
        self.assertEqual(outputs["project"], "gatehouse")
        self.assertEqual(outputs["region"], "eu-west-1")
        images = json.loads(outputs["images"])
        self.assertEqual([image["name"] for image in images], ["api", "web"])
        self.assertEqual(images[0]["smoke"]["path"], "/healthz")
        self.assertEqual(json.loads(outputs["lockfiles"])[0]["ecosystem"], "npm")

    def test_outputs_do_not_contain_account_ids(self) -> None:
        outputs = platform_config.build_outputs(self.load())
        blob = json.dumps(outputs)
        self.assertNotRegex(blob, r"(?<![0-9])[0-9]{12}(?![0-9])")

    # -- CLI ---------------------------------------------------------------
    def test_cli_exit_codes(self) -> None:
        self.assertEqual(
            platform_config.main(["validate", "--path", str(self.config_path), "--repo-root", str(self.root)]),
            0,
        )
        broken = copy.deepcopy(self.config)
        broken["project"]["slug"] = "Bad-Slug"
        self.write_config(broken)
        self.assertEqual(
            platform_config.main(["validate", "--path", str(self.config_path), "--repo-root", str(self.root)]),
            1,
        )

    def test_cli_resolves_a_service(self) -> None:
        import io
        from contextlib import redirect_stdout

        stream = io.StringIO()
        with redirect_stdout(stream):
            status = platform_config.main(
                [
                    "resolve",
                    "--service",
                    "api",
                    "--path",
                    str(self.config_path),
                    "--repo-root",
                    str(self.root),
                ]
            )
        self.assertEqual(status, 0)
        resolved = json.loads(stream.getvalue())
        self.assertEqual(resolved["name"], "api")
        self.assertEqual(resolved["repository"], "gatehouse/api")
        self.assertEqual(resolved["smoke"]["path"], "/healthz")

        self.assertEqual(
            platform_config.main(
                [
                    "resolve",
                    "--service",
                    "missing",
                    "--path",
                    str(self.config_path),
                    "--repo-root",
                    str(self.root),
                ]
            ),
            1,
        )


if __name__ == "__main__":
    unittest.main()
