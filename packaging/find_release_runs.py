#!/usr/bin/env python3
"""Find the successful, immutable platform artifacts for one release tag."""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from dataclasses import dataclass

TAG_PATTERN = re.compile(
    r"v(?:0|[1-9][0-9]*)\."
    r"(?:0|[1-9][0-9]*)\."
    r"(?:0|[1-9][0-9]*)"
    r"(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?"
    r"(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?"
)
SHA_PATTERN = re.compile(r"[0-9a-f]{40}")
REPOSITORY_PATTERN = re.compile(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+")


@dataclass(frozen=True)
class PlatformWorkflow:
    key: str
    workflow_file: str
    artifact_suffix: str

    def artifact_name(self, version: str) -> str:
        return f"stitcher-{version}-{self.artifact_suffix}"


WORKFLOWS = (
    PlatformWorkflow("android", "android.yml", "android"),
    PlatformWorkflow("linux", "linux.yml", "linux-x86_64"),
    PlatformWorkflow("windows", "windows.yml", "windows-x86_64"),
)


def gh_api(endpoint: str, fields: dict[str, str] | None = None) -> object:
    command = ["gh", "api", "--method", "GET", endpoint]
    for key, value in (fields or {}).items():
        command.extend(("-f", f"{key}={value}"))
    result = subprocess.run(
        command,
        check=False,
        text=True,
        capture_output=True,
    )
    if result.returncode != 0:
        raise RuntimeError(
            f"GitHub API request failed for {endpoint}: {result.stderr.strip()}"
        )
    try:
        return json.loads(result.stdout)
    except json.JSONDecodeError as exc:
        raise RuntimeError(f"GitHub API returned invalid JSON for {endpoint}") from exc


def artifact_is_available(repository: str, run_id: int, expected_name: str) -> bool:
    payload = gh_api(
        f"repos/{repository}/actions/runs/{run_id}/artifacts",
        {"per_page": "100"},
    )
    if not isinstance(payload, dict) or not isinstance(payload.get("artifacts"), list):
        raise TypeError("GitHub artifacts response has an unexpected shape")
    matches = [
        artifact
        for artifact in payload["artifacts"]
        if isinstance(artifact, dict)
        and artifact.get("name") == expected_name
        and artifact.get("expired") is False
    ]
    if len(matches) > 1:
        raise RuntimeError(
            f"run {run_id} contains more than one artifact named {expected_name}"
        )
    return len(matches) == 1


def find_run(
    repository: str,
    tag: str,
    commit_sha: str,
    workflow: PlatformWorkflow,
    version: str,
) -> int | None:
    payload = gh_api(
        f"repos/{repository}/actions/workflows/{workflow.workflow_file}/runs",
        {
            "branch": tag,
            "event": "push",
            "status": "success",
            "per_page": "100",
        },
    )
    if not isinstance(payload, dict) or not isinstance(
        payload.get("workflow_runs"), list
    ):
        raise TypeError("GitHub workflow-runs response has an unexpected shape")

    candidates: list[dict[str, object]] = []
    for run in payload["workflow_runs"]:
        if not isinstance(run, dict):
            continue
        head_repository = run.get("head_repository")
        if (
            run.get("event") == "push"
            and run.get("conclusion") == "success"
            and run.get("head_branch") == tag
            and run.get("head_sha") == commit_sha
            and isinstance(head_repository, dict)
            and head_repository.get("full_name") == repository
            and isinstance(run.get("id"), int)
        ):
            candidates.append(run)

    candidates.sort(
        key=lambda run: (str(run.get("updated_at", "")), int(run["id"])), reverse=True
    )
    expected_artifact = workflow.artifact_name(version)
    for run in candidates:
        run_id = int(run["id"])
        if artifact_is_available(repository, run_id, expected_artifact):
            return run_id
    return None


def write_outputs(path: str, values: dict[str, str]) -> None:
    with open(path, "a", encoding="utf-8") as output:
        output.writelines(f"{key}={value}\n" for key, value in values.items())


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repository", required=True)
    parser.add_argument("--tag", required=True)
    parser.add_argument("--sha", required=True)
    parser.add_argument("--github-output", default=os.environ.get("GITHUB_OUTPUT"))
    args = parser.parse_args()

    if REPOSITORY_PATTERN.fullmatch(args.repository) is None:
        parser.error("--repository must use the OWNER/REPOSITORY form")
    if TAG_PATTERN.fullmatch(args.tag) is None:
        parser.error("--tag must be a v-prefixed semantic version")
    if SHA_PATTERN.fullmatch(args.sha) is None:
        parser.error("--sha must be a lowercase 40-character commit SHA")
    if not args.github_output:
        parser.error("--github-output or GITHUB_OUTPUT is required")

    version = args.tag[1:]
    run_ids: dict[str, int] = {}
    try:
        for workflow in WORKFLOWS:
            run_id = find_run(args.repository, args.tag, args.sha, workflow, version)
            if run_id is None:
                print(
                    f"Release is not ready: {workflow.workflow_file} has no successful "
                    f"run at {args.tag}/{args.sha} with an unexpired "
                    f"{workflow.artifact_name(version)} artifact."
                )
                write_outputs(args.github_output, {"ready": "false"})
                return 0
            run_ids[workflow.key] = run_id
    except (RuntimeError, TypeError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    outputs = {"ready": "true"}
    outputs.update({f"{key}_run_id": str(value) for key, value in run_ids.items()})
    write_outputs(args.github_output, outputs)
    print(
        "All platform release runs are successful and expose unexpired immutable "
        f"artifacts for {args.tag}/{args.sha}."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
