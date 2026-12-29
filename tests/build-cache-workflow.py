#!/usr/bin/env python3
"""Exercise the build-cache workflow against local command mocks."""

import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import textwrap
import unittest


ROOT = Path(__file__).resolve().parents[1]
HELPER = ROOT / ".github/scripts/nix-github.sh"
WORKFLOW = (ROOT / ".github/workflows/build-cache.yml").read_text()
BASH = shutil.which("bash")


class BuildCacheWorkflow(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.scratch = Path(scratch.name)
        self.env = {
            "PATH": f"{self.scratch}:{os.environ['PATH']}",
            "TMPDIR": scratch.name,
            "NIX_GITHUB_TOKEN": "fixture_token",
            "GITHUB_WORKSPACE": str(ROOT),
        }
        self.mock("sleep", 'printf "%s\\n" "$1" >> "$TMPDIR/sleeps"')
        self.mock(
            "nix",
            """
            if [[ "$*" == "config show access-tokens" ]]; then
              printf '%s\\n' "${MOCK_NIX_TOKENS-github.com=fixture_token}"
            else
              printf '%s\\n' "$*" >> "$TMPDIR/nix_calls"
              printf '%s\\n' "${MOCK_NIX_STDERR:-}" >&2
              if [[ "${MOCK_NIX_WAIT:-}" == yes ]]; then
                while (( SECONDS < 3 )); do :; done
              fi
              printf '%s\\n' '/example.drv'
              exit "${MOCK_NIX_STATUS:-0}"
            fi
            """,
        )
        self.mock(
            "curl",
            """
            [[ "$1" == -q && "$*" == *https://api.github.com/rate_limit ]] || exit 98
            read -r authorization
            [[ "$authorization" == 'Authorization: token fixture_token' ]] || exit 97
            while [[ "$1" != --output ]]; do shift; done
            printf '%s' "${MOCK_BODY:-private response fixture_token}" > "$2"
            attempt=1
            if [[ -f "$TMPDIR/requests" ]]; then
              read -r attempt < "$TMPDIR/requests"
              attempt=$((attempt + 1))
            fi
            printf '%s\\n' "$attempt" > "$TMPDIR/requests"
            if (( attempt == 1 )) && [[ -n "${MOCK_FIRST:-}" ]]; then
              printf '%s\\r\\n' "HTTP/2 $MOCK_FIRST" "$MOCK_HEADERS"
            else
              printf '%s\\r\\n' 'HTTP/2 200' "X-RateLimit-Limit: ${MOCK_LIMIT:-5000}" \
                'x-ratelimit-remaining: 4998' 'x-ratelimit-reset: 1900000000'
            fi
            """,
        )

    def mock(self, name, content):
        path = self.scratch / name
        path.write_text(f"#!{BASH}\nset -euo pipefail\n{textwrap.dedent(content)}\n")
        path.chmod(0o700)

    def invoke(self, *args, **env):
        result = subprocess.run(
            [BASH, str(HELPER), *args],
            cwd=ROOT,
            env=self.env | env,
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertNotIn("fixture_token", result.stdout + result.stderr)
        self.assertNotIn("private response", result.stdout + result.stderr)
        self.assertNotIn("unbound variable", result.stderr)
        self.assertFalse(any(self.scratch.glob("tmp.*")))
        return result

    def test_verifies_matching_credential_and_authenticated_quota(self):
        result = self.invoke("verify")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("quota=5000, remaining=4998, reset=1900000000", result.stderr)
        self.assertNotEqual(self.invoke("verify", MOCK_LIMIT="60").returncode, 0)

    def test_rejects_missing_or_overridden_credential_before_request(self):
        for env in (
            {"NIX_GITHUB_TOKEN": ""},
            {"MOCK_NIX_TOKENS": "github.com=other_token"},
            {"MOCK_NIX_TOKENS": "github.com=fixture_token github.com/owner=other_token"},
        ):
            with self.subTest(env=env):
                self.assertNotEqual(self.invoke("verify", **env).returncode, 0)
                self.assertFalse((self.scratch / "requests").exists())

    def test_rest_retry_after_and_primary_quota_reset(self):
        self.mock("date", 'case "$*" in +%s) echo 1000 ;; *) echo 1009 ;; esac')
        cases = (
            ("429", "Retry-After: 7", "7"),
            ("429", "Retry-After: Thu, 01 Jan 1970 00:16:49 GMT", "9"),
            ("403", "X-RateLimit-Remaining: 0\r\nX-RateLimit-Reset: 1012", "12"),
        )
        for status, headers, delay in cases:
            with self.subTest(status=status, headers=headers):
                (self.scratch / "requests").unlink(missing_ok=True)
                result = self.invoke("verify", MOCK_FIRST=status, MOCK_HEADERS=headers)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual((self.scratch / "sleeps").read_text().splitlines()[-1], delay)

    def test_rest_secondary_throttle_from_body_only(self):
        result = self.invoke(
            "verify", MOCK_FIRST="403", MOCK_HEADERS="", MOCK_BODY="secondary rate limit fixture_token"
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.scratch / "sleeps").read_text(), "60\n")

    def test_rest_does_not_retry_rejection_or_excessive_wait(self):
        for status, headers, expected in (("401", "", 1), ("403", "", 1), ("429", "Retry-After: 121", 75)):
            with self.subTest(status=status):
                (self.scratch / "requests").unlink(missing_ok=True)
                result = self.invoke("verify", MOCK_FIRST=status, MOCK_HEADERS=headers)
                self.assertEqual(result.returncode, expected, result.stderr)
                self.assertFalse((self.scratch / "sleeps").exists())
                self.assertEqual((self.scratch / "requests").read_text(), "1\n")

    def test_nix_transfer_retry_does_not_restart_the_build(self):
        transfer = "unable to download 'https://api.github.com/repos/owner/repo/tarball/rev': HTTP error 429"
        result = self.invoke(
            "run", "build", MOCK_NIX_STDERR=f"warning: {transfer}\n\nresponse body:\n\n"
            "private response fixture_token; retrying in 9500 ms (attempt 1/3)"
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "/example.drv")
        self.assertIn("retry in 9500ms", result.stderr)
        self.assertEqual(
            (self.scratch / "nix_calls").read_text().splitlines(),
            ["--log-format raw --option filetransfer-retry-attempts 3 "
             "--option filetransfer-retry-delay-rate-limited 30000 build"],
        )

    def test_nix_transfer_stops_on_excessive_wait(self):
        result = self.invoke(
            "run", "eval", MOCK_NIX_WAIT="yes",
            MOCK_NIX_STDERR="warning: unable to download 'https://api.github.com/repos/owner/repo/tarball/rev': "
            "HTTP error 429; retrying in 120001 ms (attempt 1/3)",
        )
        self.assertEqual(result.returncode, 75, result.stderr)
        self.assertIn("exceeding the 120s rate-limit budget", result.stderr)

    def test_selection_baseline_throttle_is_fatal_but_missing_host_falls_back(self):
        current = "a" * 40
        baseline = "b" * 40
        self.mock("git", 'if [[ "$1" == rev-parse ]]; then\n'
                  '  if [[ "$2" == HEAD ]]; then echo "$CURRENT_SHA"; else echo "$BEFORE_SHA"; fi\nfi')
        self.mock("jq", """case "$1" in
            -c) cat "$3" ;;
            -er) echo hermes ;;
            esac""")
        self.mock("nix", """
            if [[ "$*" == *"$BEFORE_SHA"* ]]; then
              printf '%s\\n' "$BASELINE_ERROR" >&2
              exit 1
            fi
            echo /current.drv
            """)
        step = WORKFLOW.split("      - name: Select affected machines\n")[1].split("      - name: Check flake")[0]
        script = textwrap.dedent(re.split(r"^        run: \|\n", step, flags=re.MULTILINE)[1])
        matrix = self.scratch / "matrix"
        matrix.write_text('{"include":[{"host":"hermes"}]}')
        for diagnostic, status in (
            ("error: unable to download 'https://api.github.com/repos/owner/repo/tarball/rev': HTTP error 429"
             "\n\nresponse body:\n\nprivate response fixture_token", 1),
            ("error: unable to download 'https://api.github.com/repos/owner/repo/tarball/rev': HTTP error 403"
             "\n\nresponse body:\n\nsecondary rate limit fixture_token", 1),
            ("error: flake does not provide nixosConfigurations.hermes", 0),
        ):
            with self.subTest(status=status):
                output = self.scratch / "output"
                output.write_text("")
                result = subprocess.run(
                    [BASH, "-c", script],
                    cwd=ROOT,
                    env=self.env | {
                        "CURRENT_SHA": current, "BEFORE_SHA": baseline, "EVENT_NAME": "push",
                        "MATRIX_PATH": str(matrix), "GITHUB_OUTPUT": str(output), "BASELINE_ERROR": diagnostic,
                        "GITHUB_STEP_SUMMARY": str(self.scratch / "summary"),
                    },
                    text=True, capture_output=True, timeout=10,
                )
                self.assertEqual(result.returncode, status, result.stderr)
                self.assertNotIn("private response", result.stderr)
                self.assertNotIn("fixture_token", result.stderr)
                self.assertEqual("has_affected_hosts=true" in output.read_text(), status == 0)


if __name__ == "__main__":
    unittest.main()
