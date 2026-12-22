#!/usr/bin/env python3
"""Standalone regression tests for active-profile selection and strict validation."""

from __future__ import annotations

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


REPO_ROOT = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = REPO_ROOT / "skills" / "cross-harness" / "adapters" / "orca" / "scripts"
CONFIG_SH = SCRIPTS_DIR / "_config.sh"
CREATE_WORKERS_SH = SCRIPTS_DIR / "create-workers.sh"
VALIDATE_STAGE_SH = SCRIPTS_DIR / "validate-stage.sh"
BASH_BIN = "/bin/bash" if Path("/bin/bash").exists() else "bash"


def write_text(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")


def full_profile(
    *,
    implementer_provider: str = "antigravity",
    reviewer_provider: str = "claude",
    spec_provider: str = "antigravity",
    design_reviewer_provider: str = "claude",
    extra_lines: str = "",
) -> str:
    return (
        f"CROSS_HARNESS_PROVIDER_IMPLEMENTER={implementer_provider}\n"
        f"CROSS_HARNESS_PROVIDER_REVIEWER={reviewer_provider}\n"
        f"CROSS_HARNESS_PROVIDER_SPEC={spec_provider}\n"
        f"CROSS_HARNESS_PROVIDER_DESIGN_REVIEWER={design_reviewer_provider}\n"
        "CROSS_HARNESS_PROVIDER_DIAGNOSIS=claude\n"
        "CROSS_HARNESS_PROVIDER_VALIDATOR=antigravity\n"
        "\n"
        "CROSS_HARNESS_ANTIGRAVITY_MODEL_REQUIREMENTS=gemini-4-neon-xhigh\n"
        "CROSS_HARNESS_ANTIGRAVITY_FALLBACK_MODEL_REQUIREMENTS=gemini-4-hydrogen-high\n"
        "CROSS_HARNESS_ANTIGRAVITY_ESCALATION_MODEL_REQUIREMENTS=gemini-4-pro-max\n"
        "CROSS_HARNESS_ANTIGRAVITY_EFFORT_REQUIREMENTS=high\n"
        "CROSS_HARNESS_ANTIGRAVITY_ESCALATION_EFFORT_REQUIREMENTS=xhigh\n"
        "\n"
        "CROSS_HARNESS_ANTIGRAVITY_MODEL_STANDARD=gemini-4-hydrogen-high\n"
        "CROSS_HARNESS_ANTIGRAVITY_FALLBACK_MODEL_STANDARD=gemini-4-hydrogen-low\n"
        "CROSS_HARNESS_ANTIGRAVITY_ESCALATION_MODEL_STANDARD=gemini-4-neon-xhigh\n"
        "CROSS_HARNESS_ANTIGRAVITY_EFFORT_STANDARD=high\n"
        "CROSS_HARNESS_ANTIGRAVITY_ESCALATION_EFFORT_STANDARD=xhigh\n"
        "\n"
        "CROSS_HARNESS_ANTIGRAVITY_MODEL_RECORDS=gemini-4-hydrogen-low\n"
        "CROSS_HARNESS_ANTIGRAVITY_EFFORT_RECORDS=low\n"
        "\n"
        "CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=claude-req-primary\n"
        "CROSS_HARNESS_CLAUDE_FALLBACK_MODEL_REQUIREMENTS=claude-req-fallback\n"
        "CROSS_HARNESS_CLAUDE_ESCALATION_MODEL_REQUIREMENTS=claude-req-esc\n"
        "CROSS_HARNESS_CLAUDE_EFFORT_REQUIREMENTS=high\n"
        "CROSS_HARNESS_CLAUDE_ESCALATION_EFFORT_REQUIREMENTS=xhigh\n"
        "\n"
        "CROSS_HARNESS_CLAUDE_MODEL_STANDARD=claude-std-primary\n"
        "CROSS_HARNESS_CLAUDE_FALLBACK_MODEL_STANDARD=claude-std-fallback\n"
        "CROSS_HARNESS_CLAUDE_ESCALATION_MODEL_STANDARD=claude-std-esc\n"
        "CROSS_HARNESS_CLAUDE_EFFORT_STANDARD=medium\n"
        "CROSS_HARNESS_CLAUDE_ESCALATION_EFFORT_STANDARD=high\n"
        "\n"
        "CROSS_HARNESS_CLAUDE_MODEL_DIAGNOSIS=claude-diag-primary\n"
        "CROSS_HARNESS_CLAUDE_EFFORT_DIAGNOSIS=high\n"
        "\n"
        "CROSS_HARNESS_CLAUDE_MODEL_RECORDS=claude-rec-primary\n"
        "CROSS_HARNESS_CLAUDE_EFFORT_RECORDS=low\n"
        "\n"
        "CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=codex-req-primary\n"
        "CROSS_HARNESS_CODEX_FALLBACK_MODEL_REQUIREMENTS=codex-req-fallback\n"
        "CROSS_HARNESS_CODEX_ESCALATION_MODEL_REQUIREMENTS=codex-req-esc\n"
        "CROSS_HARNESS_CODEX_EFFORT_REQUIREMENTS=high\n"
        "CROSS_HARNESS_CODEX_ESCALATION_EFFORT_REQUIREMENTS=xhigh\n"
        "\n"
        "CROSS_HARNESS_CODEX_MODEL_STANDARD=codex-std-primary\n"
        "CROSS_HARNESS_CODEX_FALLBACK_MODEL_STANDARD=codex-std-fallback\n"
        "CROSS_HARNESS_CODEX_ESCALATION_MODEL_STANDARD=codex-std-esc\n"
        "CROSS_HARNESS_CODEX_EFFORT_STANDARD=medium\n"
        "CROSS_HARNESS_CODEX_ESCALATION_EFFORT_STANDARD=xhigh\n"
        "\n"
        "CROSS_HARNESS_CODEX_MODEL_RECORDS=codex-rec-primary\n"
        "CROSS_HARNESS_CODEX_EFFORT_RECORDS=low\n"
        + extra_lines
    )


class ActiveProfileTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="ch-active-profile-"))
        self.home = self.tmp / "home"
        self.repo = self.tmp / "repo"
        self.guard_dir = self.tmp / "guard"
        self.home.mkdir()
        self.repo.mkdir()
        self.guard_dir.mkdir()
        self.profiles_dir = self.home / ".cross-harness" / "profiles"
        self.profiles_dir.mkdir(parents=True)
        self.pointer = self.home / ".cross-harness" / "active-profile"

    def tearDown(self) -> None:
        shutil.rmtree(self.tmp, ignore_errors=True)

    def base_env(self, extra: dict | None = None) -> dict[str, str]:
        env = {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "HOME": str(self.home),
            "CROSS_HARNESS_CONFIG_REPO_ROOT": str(self.repo),
            "ORCA_WORKER_GUARD_DIR": str(self.guard_dir),
        }
        if extra:
            env.update(extra)
        return env

    def run_create_workers(self, args: list[str], extra_env: dict | None = None) -> subprocess.CompletedProcess:
        return subprocess.run(
            [BASH_BIN, str(CREATE_WORKERS_SH), *args],
            env=self.base_env(extra_env),
            capture_output=True,
            text=True,
            cwd=str(self.repo),
        )

    def run_validate_stage(self, task_dir: Path, target_stage: str, extra_env: dict | None = None) -> subprocess.CompletedProcess:
        return subprocess.run(
            [BASH_BIN, str(VALIDATE_STAGE_SH), str(task_dir), target_stage],
            env=self.base_env(extra_env),
            capture_output=True,
            text=True,
            cwd=str(self.repo),
        )

    def test_switch_profiles_and_audit_sources(self) -> None:
        agy_profile = self.profiles_dir / "agy-main.env"
        codex_profile = self.profiles_dir / "codex-main.env"
        write_text(agy_profile, full_profile(implementer_provider="antigravity", reviewer_provider="claude"))
        write_text(codex_profile, full_profile(implementer_provider="codex", reviewer_provider="claude"))

        # Test without trailing newline first, then with trailing newline on switch.
        write_text(self.pointer, "agy-main")
        res = self.run_create_workers(["--profile", "standard", "--roles", "both", "--dry-run"])
        self.assertEqual(res.returncode, 0, res.stderr)
        data = json.loads(res.stdout)
        self.assertEqual(data["workers"][0]["provider"], "antigravity")
        self.assertEqual(data["workers"][0]["model"], "gemini-4-hydrogen-high")
        self.assertEqual(data["workers"][0]["effort"], "high")
        self.assertEqual(data["workers"][1]["provider"], "claude")
        self.assertEqual(data["workers"][1]["model"], "claude-std-primary")
        self.assertEqual(data["workers"][1]["effort"], "medium")
        self.assertIn(f"source=config:{agy_profile}", res.stderr)
        self.assertIn(f"effort-source=config:{agy_profile}", res.stderr)
        self.assertIn(f"provider-source=config:{agy_profile}", res.stderr)

        # Downgrade and escalation come strictly from active profile file.
        res_fb = self.run_create_workers([
            "--profile", "requirements", "--roles", "spec", "--dry-run",
            "--allow-downgrade", "--downgrade-reason", "quota",
        ])
        self.assertEqual(res_fb.returncode, 0, res_fb.stderr)
        self.assertIn("gemini-4-hydrogen-high", res_fb.stdout)
        self.assertIn(f"source=fallback:config:{agy_profile}", res_fb.stderr)

        res_esc = self.run_create_workers([
            "--profile", "standard", "--roles", "implementer", "--dry-run",
            "--escalate", "--escalation-reason", "retry",
        ])
        self.assertEqual(res_esc.returncode, 0, res_esc.stderr)
        self.assertIn("gemini-4-neon-xhigh", res_esc.stdout)
        self.assertIn(f"source=escalation:config:{agy_profile}", res_esc.stderr)
        self.assertIn(f"effort-source=escalation:config:{agy_profile}", res_esc.stderr)

        # Switch active-profile to codex-main.
        write_text(self.pointer, "codex-main\n")
        res2 = self.run_create_workers(["--profile", "standard", "--roles", "both", "--dry-run"])
        self.assertEqual(res2.returncode, 0, res2.stderr)
        data2 = json.loads(res2.stdout)
        self.assertEqual(data2["workers"][0]["provider"], "codex")
        self.assertEqual(data2["workers"][0]["model"], "codex-std-primary")
        self.assertEqual(data2["workers"][0]["effort"], "medium")
        self.assertIn(f"source=config:{codex_profile}", res2.stderr)
        self.assertNotIn(str(agy_profile), res2.stderr)

    def test_isolation_from_home_repo_and_ambient_pollution(self) -> None:
        agy_profile = self.profiles_dir / "agy-main.env"
        write_text(
            agy_profile,
            full_profile(
                implementer_provider="antigravity",
                reviewer_provider="claude",
                extra_lines="CROSS_HARNESS_FAMILY_ANTIGRAVITY=google\n",
            ),
        )
        write_text(self.pointer, "agy-main\n")

        # Pollute ~/.cross-harness/config.env, ./.cross-harness.env, and ambient env.
        write_text(
            self.home / ".cross-harness" / "config.env",
            "CROSS_HARNESS_PROVIDER_IMPLEMENTER=codex\n"
            "CROSS_HARNESS_ANTIGRAVITY_MODEL_STANDARD=polluted-home-model\n"
            "CROSS_HARNESS_CLAUDE_EFFORT_STANDARD=low\n",
        )
        write_text(
            self.repo / ".cross-harness.env",
            "CROSS_HARNESS_PROVIDER_IMPLEMENTER_STANDARD=codex\n"
            "CROSS_HARNESS_ANTIGRAVITY_MODEL_STANDARD=polluted-repo-model\n"
            "CROSS_HARNESS_CLAUDE_MODEL_STANDARD=polluted-repo-claude\n",
        )
        ambient = {
            "CROSS_HARNESS_PROVIDER_IMPLEMENTER": "codex",
            "CROSS_HARNESS_PROVIDER_IMPLEMENTER_STANDARD": "codex",
            "CROSS_HARNESS_ANTIGRAVITY_MODEL_STANDARD": "polluted-env-model",
            "CROSS_HARNESS_CLAUDE_MODEL_STANDARD": "polluted-env-claude",
            "CROSS_HARNESS_CLAUDE_EFFORT_STANDARD": "xhigh",
            "CROSS_HARNESS_FAMILY_ANTIGRAVITY": "anthropic",
        }
        res = self.run_create_workers(["--profile", "standard", "--roles", "both", "--dry-run"], extra_env=ambient)
        self.assertEqual(res.returncode, 0, res.stderr)
        data = json.loads(res.stdout)
        self.assertEqual(data["workers"][0]["provider"], "antigravity")
        self.assertEqual(data["workers"][0]["model"], "gemini-4-hydrogen-high")
        self.assertEqual(data["workers"][0]["family"], "google")
        self.assertEqual(data["workers"][1]["model"], "claude-std-primary")
        self.assertEqual(data["workers"][1]["effort"], "medium")
        self.assertNotIn("polluted", res.stdout + res.stderr)
        self.assertNotIn("config.env", res.stderr)
        self.assertNotIn(".cross-harness.env", res.stderr)
        self.assertNotIn("source=env", res.stderr)

        # Missing key in active profile MUST NOT fall back to config.env / repo / ambient.
        incomplete_profile = self.profiles_dir / "incomplete.env"
        write_text(
            incomplete_profile,
            "CROSS_HARNESS_PROVIDER_IMPLEMENTER=antigravity\n"
            "CROSS_HARNESS_ANTIGRAVITY_MODEL_STANDARD=gemini-4-hydrogen-high\n",
            # Missing CROSS_HARNESS_ANTIGRAVITY_EFFORT_STANDARD!
        )
        write_text(self.pointer, "incomplete\n")
        res_missing = self.run_create_workers(
            ["--profile", "standard", "--roles", "implementer", "--dry-run"],
            extra_env={"CROSS_HARNESS_ANTIGRAVITY_EFFORT_STANDARD": "high"},
        )
        self.assertEqual(res_missing.returncode, 2, res_missing.stdout + res_missing.stderr)
        self.assertIn("CROSS_HARNESS_ANTIGRAVITY_EFFORT_STANDARD", res_missing.stderr)

    def test_same_shell_reload_has_no_residual_keys(self) -> None:
        agy_profile = self.profiles_dir / "agy-main.env"
        codex_only = self.profiles_dir / "codex-only.env"
        write_text(
            agy_profile,
            full_profile(
                implementer_provider="antigravity",
                extra_lines=(
                    "CROSS_HARNESS_PROVIDER_IMPLEMENTER_STANDARD=antigravity\n"
                    "CROSS_HARNESS_FAMILY_ANTIGRAVITY=google\n"
                ),
            ),
        )
        write_text(
            codex_only,
            "CROSS_HARNESS_PROVIDER_IMPLEMENTER=codex\n"
            "CROSS_HARNESS_PROVIDER_REVIEWER=claude\n"
            "CROSS_HARNESS_CODEX_MODEL_STANDARD=codex-only-model\n"
            "CROSS_HARNESS_CODEX_EFFORT_STANDARD=high\n"
            "CROSS_HARNESS_CLAUDE_MODEL_STANDARD=claude-only-model\n"
            "CROSS_HARNESS_CLAUDE_EFFORT_STANDARD=medium\n",
        )
        write_text(self.pointer, "agy-main\n")

        script = (
            f"set -euo pipefail\n"
            f"source '{CONFIG_SH}'\n"
            f"cross_harness_load_config\n"
            f"first_file=\"$CROSS_HARNESS_CONFIG_FILE\"\n"
            f"first_prov=\"$(cross_harness_effective_role_provider implementer standard)\"\n"
            f"printf 'codex-only\\n' > '{self.pointer}'\n"
            f"cross_harness_load_config\n"
            f"second_file=\"$CROSS_HARNESS_CONFIG_FILE\"\n"
            f"second_prov=\"$(cross_harness_effective_role_provider implementer standard)\"\n"
            f"printf 'first_file=%s\\nfirst_prov=%s\\nsecond_file=%s\\nsecond_prov=%s\\n' "
            f"\"$first_file\" \"$first_prov\" \"$second_file\" \"$second_prov\"\n"
            f"printf 'stale_impl_std=%s\\nstale_agy_model=%s\\nstale_agy_family=%s\\nstale_agy_esc=%s\\n' "
            f"\"${{CROSS_HARNESS_PROVIDER_IMPLEMENTER_STANDARD:-UNSET}}\" "
            f"\"${{CROSS_HARNESS_ANTIGRAVITY_MODEL_STANDARD:-UNSET}}\" "
            f"\"${{CROSS_HARNESS_FAMILY_ANTIGRAVITY:-UNSET}}\" "
            f"\"${{CROSS_HARNESS_ANTIGRAVITY_ESCALATION_EFFORT_STANDARD:-UNSET}}\"\n"
        )
        res = subprocess.run(
            [BASH_BIN, "-c", script],
            env=self.base_env({"CROSS_HARNESS_CODEX_MODEL_STANDARD": "ambient-should-clear"}),
            capture_output=True,
            text=True,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn(f"first_file={agy_profile}", res.stdout)
        self.assertIn("first_prov=antigravity", res.stdout)
        self.assertIn(f"second_file={codex_only}", res.stdout)
        self.assertIn("second_prov=codex", res.stdout)
        self.assertIn("stale_impl_std=UNSET", res.stdout)
        self.assertIn("stale_agy_model=UNSET", res.stdout)
        self.assertIn("stale_agy_family=UNSET", res.stdout)
        self.assertIn("stale_agy_esc=UNSET", res.stdout)

    def test_explicit_cross_harness_config_temporary_override_without_mutating_pointer(self) -> None:
        agy_profile = self.profiles_dir / "agy-main.env"
        alt_profile = self.tmp / "alt-complete.env"
        write_text(agy_profile, full_profile(implementer_provider="antigravity"))
        write_text(alt_profile, full_profile(implementer_provider="codex"))
        write_text(self.pointer, "agy-main\n")
        write_text(
            self.home / ".cross-harness" / "config.env",
            "CROSS_HARNESS_CODEX_MODEL_STANDARD=polluted-home\n",
        )
        write_text(
            self.repo / ".cross-harness.env",
            "CROSS_HARNESS_CODEX_MODEL_STANDARD=polluted-repo\n",
        )

        res = self.run_create_workers(
            ["--profile", "standard", "--roles", "both", "--dry-run"],
            extra_env={
                "CROSS_HARNESS_CONFIG": str(alt_profile),
                "CROSS_HARNESS_CODEX_MODEL_STANDARD": "polluted-env",
            },
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        data = json.loads(res.stdout)
        self.assertEqual(data["workers"][0]["provider"], "codex")
        self.assertEqual(data["workers"][0]["model"], "codex-std-primary")
        self.assertIn(f"source=config:{alt_profile}", res.stderr)
        self.assertEqual(self.pointer.read_text(encoding="utf-8"), "agy-main\n")

        # In active mode, an incomplete CROSS_HARNESS_CONFIG still fails closed (does not stack).
        partial = self.tmp / "partial.env"
        write_text(partial, "CROSS_HARNESS_PROVIDER_IMPLEMENTER=codex\nCROSS_HARNESS_CODEX_MODEL_STANDARD=m1\n")
        res_bad = self.run_create_workers(
            ["--profile", "standard", "--roles", "implementer", "--dry-run"],
            extra_env={"CROSS_HARNESS_CONFIG": str(partial)},
        )
        self.assertEqual(res_bad.returncode, 2)
        self.assertIn("CROSS_HARNESS_CODEX_EFFORT_STANDARD", res_bad.stderr)

    def test_cli_overrides_preserved_in_active_mode(self) -> None:
        agy_profile = self.profiles_dir / "agy-main.env"
        write_text(agy_profile, full_profile(implementer_provider="antigravity", reviewer_provider="claude"))
        write_text(self.pointer, "agy-main\n")

        res = self.run_create_workers([
            "--profile", "standard", "--roles", "both", "--dry-run",
            "--provider", "implementer=codex",
            "--codex-model", "cli-codex-model",
            "--codex-effort", "low",
        ])
        self.assertEqual(res.returncode, 0, res.stderr)
        data = json.loads(res.stdout)
        self.assertEqual(data["workers"][0]["provider"], "codex")
        self.assertEqual(data["workers"][0]["model"], "cli-codex-model")
        self.assertEqual(data["workers"][0]["effort"], "low")
        self.assertIn("source=CLI", res.stderr)
        self.assertIn("effort-source=CLI", res.stderr)
        self.assertIn("provider-source=CLI", res.stderr)

    def test_active_mode_forbids_implicit_defaults_and_supports_spec_alias_and_profile_specificity(self) -> None:
        # 1. Missing role provider fails (no default implementer=codex).
        no_role = self.profiles_dir / "no-role.env"
        write_text(
            no_role,
            "CROSS_HARNESS_CODEX_MODEL_STANDARD=codex-std\n"
            "CROSS_HARNESS_CODEX_EFFORT_STANDARD=high\n",
        )
        write_text(self.pointer, "no-role\n")
        res_no_role = self.run_create_workers(["--profile", "standard", "--roles", "implementer", "--dry-run"])
        self.assertEqual(res_no_role.returncode, 2, res_no_role.stdout + res_no_role.stderr)
        self.assertIn("CROSS_HARNESS_PROVIDER_IMPLEMENTER", res_no_role.stderr)

        # 2. Missing effort fails (no default effort=high/low/xhigh).
        no_effort = self.profiles_dir / "no-effort.env"
        write_text(
            no_effort,
            "CROSS_HARNESS_PROVIDER_DIAGNOSIS=claude\n"
            "CROSS_HARNESS_CLAUDE_MODEL_DIAGNOSIS=claude-diag\n",
        )
        write_text(self.pointer, "no-effort\n")
        res_no_effort = self.run_create_workers(["--profile", "diagnosis", "--roles", "diagnosis", "--dry-run"])
        self.assertEqual(res_no_effort.returncode, 2, res_no_effort.stdout + res_no_effort.stderr)
        self.assertIn("CROSS_HARNESS_CLAUDE_EFFORT_DIAGNOSIS", res_no_effort.stderr)

        # 3. Missing model fails with active-profile error (not config.env copy hint).
        no_model = self.profiles_dir / "no-model.env"
        write_text(
            no_model,
            "CROSS_HARNESS_PROVIDER_DIAGNOSIS=claude\n"
            "CROSS_HARNESS_CLAUDE_EFFORT_DIAGNOSIS=high\n",
        )
        write_text(self.pointer, "no-model\n")
        res_no_model = self.run_create_workers(["--profile", "diagnosis", "--roles", "diagnosis", "--dry-run"])
        self.assertEqual(res_no_model.returncode, 2, res_no_model.stdout + res_no_model.stderr)
        self.assertIn("CROSS_HARNESS_CLAUDE_MODEL_DIAGNOSIS", res_no_model.stderr)
        self.assertNotIn("~/.cross-harness/config.env", res_no_model.stderr)

        # Missing fallback model on --allow-downgrade fails clearly.
        no_fb = self.profiles_dir / "no-fb.env"
        write_text(
            no_fb,
            "CROSS_HARNESS_PROVIDER_DIAGNOSIS=claude\n"
            "CROSS_HARNESS_CLAUDE_MODEL_DIAGNOSIS=claude-diag\n"
            "CROSS_HARNESS_CLAUDE_EFFORT_DIAGNOSIS=high\n",
        )
        write_text(self.pointer, "no-fb\n")
        res_no_fb = self.run_create_workers([
            "--profile", "diagnosis", "--roles", "diagnosis", "--dry-run",
            "--allow-downgrade", "--downgrade-reason", "quota",
        ])
        self.assertEqual(res_no_fb.returncode, 2, res_no_fb.stdout + res_no_fb.stderr)
        self.assertIn("CROSS_HARNESS_CLAUDE_FALLBACK_MODEL_DIAGNOSIS", res_no_fb.stderr)

        # 4. requirements/designer reuse spec; profile-specific role overrides general role in same file.
        specific_profile = self.profiles_dir / "specific.env"
        write_text(
            specific_profile,
            full_profile(
                implementer_provider="codex",
                reviewer_provider="claude",
                spec_provider="antigravity",
                design_reviewer_provider="codex",
                extra_lines=(
                    "CROSS_HARNESS_PROVIDER_REVIEWER_RECORDS=codex\n"
                    "CROSS_HARNESS_PROVIDER_SPEC_REQUIREMENTS=claude\n"
                    "CROSS_HARNESS_PROVIDER_DESIGNER_REQUIREMENTS=antigravity\n"
                ),
            ),
        )
        write_text(self.pointer, "specific\n")

        res_req = self.run_create_workers(["--profile", "requirements", "--roles", "requirements", "--dry-run"])
        self.assertEqual(res_req.returncode, 0, res_req.stderr)
        self.assertEqual(json.loads(res_req.stdout)["workers"][0]["provider"], "claude")
        self.assertIn(f"provider-source=config:{specific_profile}", res_req.stderr)

        res_des = self.run_create_workers(["--profile", "requirements", "--roles", "designer", "--dry-run"])
        self.assertEqual(res_des.returncode, 0, res_des.stderr)
        self.assertEqual(json.loads(res_des.stdout)["workers"][0]["provider"], "antigravity")

        res_rec = self.run_create_workers(["--profile", "records", "--roles", "reviewer", "--dry-run"])
        self.assertEqual(res_rec.returncode, 0, res_rec.stderr)
        self.assertEqual(json.loads(res_rec.stdout)["workers"][0]["provider"], "codex")

    def test_invalid_pointer_and_profile_files_fail_closed(self) -> None:
        valid_file = self.profiles_dir / "valid.env"
        write_text(valid_file, full_profile())

        bad_pointers = [
            ("empty", ""),
            ("blank-line", "\n"),
            ("spaces-only", "   \n"),
            ("multiline", "valid\nother\n"),
            ("trailing-blank-line", "valid\n\n"),
            ("leading-blank-line", "\nvalid\n"),
            ("traversal-dotdot", "../config.env\n"),
            ("traversal-slash", "sub/valid\n"),
            ("absolute-path", f"{valid_file}\n"),
            ("dot", ".\n"),
            ("dotdot", "..\n"),
            ("hidden", ".valid\n"),
            ("internal-dotdot", "a..b\n"),
            ("missing-target", "does-not-exist\n"),
        ]
        for label, content in bad_pointers:
            with self.subTest(case=label):
                if self.pointer.is_symlink() or self.pointer.exists():
                    self.pointer.unlink()
                write_text(self.pointer, content)
                res = self.run_create_workers(["--profile", "standard", "--roles", "both", "--dry-run"])
                self.assertEqual(res.returncode, 2, f"{label}: stdout={res.stdout} stderr={res.stderr}")
                self.assertTrue(
                    "active-profile" in res.stderr or "active profile" in res.stderr,
                    f"{label}: expected active-profile error, got: {res.stderr}",
                )

        # Broken symlink on active-profile pointer.
        if self.pointer.exists() or self.pointer.is_symlink():
            self.pointer.unlink()
        self.pointer.symlink_to(self.tmp / "nonexistent-pointer-target")
        res_broken_ptr = self.run_create_workers(["--profile", "standard", "--roles", "both", "--dry-run"])
        self.assertEqual(res_broken_ptr.returncode, 2, res_broken_ptr.stderr)
        self.assertIn("broken symlink", res_broken_ptr.stderr)

        # Broken symlink on target profile file.
        self.pointer.unlink()
        broken_target = self.profiles_dir / "broken.env"
        broken_target.symlink_to(self.tmp / "nonexistent-profile.env")
        write_text(self.pointer, "broken\n")
        res_broken_target = self.run_create_workers(["--profile", "standard", "--roles", "both", "--dry-run"])
        self.assertEqual(res_broken_target.returncode, 2, res_broken_target.stderr)
        self.assertIn("broken symlink", res_broken_target.stderr)

        # Directory instead of file for active-profile pointer.
        self.pointer.unlink()
        self.pointer.mkdir()
        try:
            res_dir = self.run_create_workers(["--profile", "standard", "--roles", "both", "--dry-run"])
            self.assertEqual(res_dir.returncode, 2, res_dir.stderr)
            self.assertIn("active-profile", res_dir.stderr)
        finally:
            self.pointer.rmdir()

    def test_cross_family_constraint_preserved_in_active_mode(self) -> None:
        same_fam = self.profiles_dir / "same-fam.env"
        write_text(
            same_fam,
            full_profile(implementer_provider="claude", reviewer_provider="claude"),
        )
        write_text(self.pointer, "same-fam\n")

        res_block = self.run_create_workers(["--profile", "standard", "--roles", "both", "--dry-run"])
        self.assertEqual(res_block.returncode, 2, res_block.stderr)
        self.assertIn("same model family 'anthropic'", res_block.stderr)

        res_allow = self.run_create_workers([
            "--profile", "standard", "--roles", "both", "--dry-run",
            "--allow-same-family", "--same-family-reason", "testing-exception",
        ])
        self.assertEqual(res_allow.returncode, 0, res_allow.stderr)
        self.assertIn("SAME-FAMILY implementer=claude reviewer=claude family=anthropic", res_allow.stderr)

        # Family override in active profile file still applies.
        agy_claude_model = self.profiles_dir / "agy-claude.env"
        write_text(
            agy_claude_model,
            full_profile(implementer_provider="antigravity", reviewer_provider="claude").replace(
                "CROSS_HARNESS_ANTIGRAVITY_MODEL_STANDARD=gemini-4-hydrogen-high",
                "CROSS_HARNESS_ANTIGRAVITY_MODEL_STANDARD=claude-opus-4-6-high",
            ),
        )
        write_text(self.pointer, "agy-claude\n")
        res_agy_claude = self.run_create_workers(["--profile", "standard", "--roles", "both", "--dry-run"])
        self.assertEqual(res_agy_claude.returncode, 2, res_agy_claude.stderr)
        self.assertIn("same model family 'anthropic'", res_agy_claude.stderr)

        write_text(
            agy_claude_model,
            agy_claude_model.read_text(encoding="utf-8") + "CROSS_HARNESS_FAMILY_ANTIGRAVITY=google\n",
        )
        res_override = self.run_create_workers(["--profile", "standard", "--roles", "both", "--dry-run"])
        self.assertEqual(res_override.returncode, 0, res_override.stderr)

    def test_active_structured_review_requires_current_pass(self) -> None:
        task_dir = self.tmp / "active-structured-review"
        write_text(self.pointer, "review\n")
        write_text(self.profiles_dir / "review.env", full_profile(spec_provider="claude", design_reviewer_provider="codex"))
        plan = task_dir / "task_plan.md"
        record = task_dir / "06-过程记录.md"
        gates = task_dir / "evidence" / "gates.json"
        pass_line = (
            "- 第1轮 | 设计评审 | 评审人 Codex/codex-req-primary | "
            "作者 Claude/claude-req-primary | PASS | verified\n"
        )
        for tier in ("LIGHT", "STANDARD", "FULL"):
            with self.subTest(tier=tier):
                write_text(plan, f"workflow_tier: {tier}\ncurrent_stage: REVIEW\n")
                for invalid in (
                    "- 用户确认设计后直接进入实施\n",
                    pass_line.replace("| PASS |", "| PASSED |"),
                    pass_line + pass_line.replace("第1轮", "第2轮").replace("| PASS |", "| FAIL |"),
                    pass_line + "- 第2轮 | 设计评审 | 待复评\n",
                ):
                    write_text(record, invalid)
                    self.assertEqual(self.run_validate_stage(task_dir, "PLAN").returncode, 2, invalid)
                write_text(record, pass_line.replace("verified", "verified with 作者 Claude/note-only"))
                self.assertEqual(self.run_validate_stage(task_dir, "PLAN").returncode, 0)
                for invalid in ({"status": "skipped", "user_confirmed": True}, {"status": "fail"}, {"status": "pass"}):
                    write_text(gates, json.dumps({"design_review": invalid}))
                    self.assertEqual(self.run_validate_stage(task_dir, "PLAN").returncode, 2, invalid)
                gates.unlink()

        write_text(plan, "workflow_tier: STANDARD\ncurrent_stage: PLAN\n  PLAN.1: { status: completed }\n")
        write_text(task_dir / "05-实施计划.md", "Plan\n")
        write_text(record, "- 用户确认跳过设计评审\n")
        self.assertEqual(self.run_validate_stage(task_dir, "DEV").returncode, 2)
        write_text(record, pass_line)
        self.assertEqual(self.run_validate_stage(task_dir, "DEV").returncode, 0)

        write_text(plan, "workflow_tier: FULL\ncurrent_stage: TEST\n  TEST.1: { status: completed }\n")
        code_pass = {
            "status": "pass", "author_provider": "codex", "author_model": "codex-std-primary",
            "reviewer_provider": "claude", "reviewer_model": "claude-std-primary",
        }
        for invalid in (
            {}, {"status": "fail"}, {"status": "skipped"}, {"status": "pass"},
            {**code_pass, "reviewer_provider": "antigravity", "reviewer_model": "gpt-alias"},
            {**code_pass, "author_model": "group/implementation"},
        ):
            write_text(gates, json.dumps({"code_review": invalid}))
            self.assertEqual(self.run_validate_stage(task_dir, "CLOSE").returncode, 2, invalid)
        write_text(gates, json.dumps({"code_review": code_pass}))
        self.assertEqual(self.run_validate_stage(task_dir, "CLOSE").returncode, 0)

    def test_structured_design_review_uses_model_family(self) -> None:
        task_dir = self.tmp / "stage-model-family"
        write_text(self.pointer, "review\n")
        write_text(task_dir / "task_plan.md", "workflow_tier: FULL\ncurrent_stage: REVIEW\n")
        profile = self.profiles_dir / "review.env"
        gates = task_dir / "evidence" / "gates.json"
        for model, expected in (("claude-other-version", 2), ("group/author", 2), ("opaque-alias", 2),
                                ("gemini-4-neon-xhigh", 0)):
            with self.subTest(model=model):
                write_text(profile, full_profile(extra_lines=f"CROSS_HARNESS_ANTIGRAVITY_MODEL_REQUIREMENTS={model}\n"))
                write_text(gates, json.dumps({"design_review": {
                    "status": "pass", "reviewer_model": "claude-req-primary", "reviewer_provider": "claude",
                    "author_model": model, "author_provider": "antigravity",
                }}))
                result = self.run_validate_stage(task_dir, "PLAN")
                self.assertEqual(result.returncode, expected, result.stdout + result.stderr)

    def test_review_role_rejects_opaque_group_and_provider_alias(self) -> None:
        profile = self.profiles_dir / "review.env"
        write_text(self.pointer, "review\n")
        write_text(profile, full_profile(implementer_provider="codex", design_reviewer_provider="codex"))
        for args in (
            ["--profile", "standard", "--roles", "reviewer", "--codex-model", "group/implementation"],
            ["--profile", "standard", "--roles", "both", "--codex-model", "group/implementation",
             "--claude-model", "group/review"],
            ["--profile", "requirements", "--roles", "design-reviewer", "--codex-model", "group/review"],
            ["--profile", "standard", "--roles", "reviewer", "--provider", "reviewer=antigravity",
             "--antigravity-model", "opaque-alias", "--antigravity-effort", "high"],
        ):
            result = self.run_create_workers([*args, "--dry-run"])
            self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        result = self.run_create_workers([
            "--profile", "standard", "--roles", "implementer", "--codex-model", "group/implementation", "--dry-run",
        ])
        self.assertEqual(result.returncode, 0, result.stderr)
        result = self.run_create_workers([
            "--profile", "standard", "--roles", "both", "--provider", "reviewer=antigravity",
            "--antigravity-model", "gpt-alias", "--antigravity-effort", "high", "--dry-run",
        ])
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("same model family 'openai'", result.stderr)

    def test_validate_stage_uses_same_active_profile_source_and_forbids_defaults(self) -> None:
        task_dir = self.tmp / "task-stage"
        write_text(
            task_dir / "task_plan.md",
            "workspace_id: ws-test\n"
            "task_id: T-AP\n"
            "workflow_tier: FULL\n"
            "current_stage: REVIEW\n"
            "current_step: REVIEW.1\n"
            "steps:\n"
            "  REVIEW.1: { status: completed, artifacts: [], verification: null, notes: [] }\n",
        )
        write_text(
            task_dir / "06-过程记录.md",
            "- 第1轮 | 设计评审 | 评审人 Claude/claude-req-primary | 作者 Antigravity/gemini-4-neon-xhigh | PASS | ok\n",
        )

        agy_profile = self.profiles_dir / "agy-main.env"
        write_text(agy_profile, full_profile(spec_provider="antigravity", design_reviewer_provider="claude"))
        write_text(self.pointer, "agy-main\n")

        # Pollute config.env, repo config, and ambient env with legacy Claude/Codex values.
        write_text(
            self.home / ".cross-harness" / "config.env",
            "CROSS_HARNESS_PROVIDER_SPEC=claude\n"
            "CROSS_HARNESS_PROVIDER_DESIGN_REVIEWER=codex\n"
            "CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=polluted-author\n"
            "CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=polluted-reviewer\n",
        )
        ambient = {
            "CROSS_HARNESS_PROVIDER_SPEC": "claude",
            "CROSS_HARNESS_PROVIDER_DESIGN_REVIEWER": "codex",
            "CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS": "polluted-env",
            "CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS": "polluted-env",
        }
        res_ok = self.run_validate_stage(task_dir, "PLAN", extra_env=ambient)
        self.assertEqual(res_ok.returncode, 0, res_ok.stdout + res_ok.stderr)
        self.assertIn("REVIEW -> PLAN allowed", res_ok.stdout)

        # Record using polluted providers is rejected.
        write_text(
            task_dir / "06-过程记录.md",
            "- 第1轮 | 设计评审 | 评审人 Codex/polluted-env | 作者 Claude/polluted-env | PASS | bad\n",
        )
        res_wrong = self.run_validate_stage(task_dir, "PLAN", extra_env=ambient)
        self.assertEqual(res_wrong.returncode, 2, res_wrong.stderr)

        # Missing design-reviewer provider in active profile fails closed (no fallback to codex).
        missing_dr = self.profiles_dir / "missing-dr.env"
        write_text(
            missing_dr,
            "CROSS_HARNESS_PROVIDER_SPEC=antigravity\n"
            "CROSS_HARNESS_ANTIGRAVITY_MODEL_REQUIREMENTS=gemini-4-neon-xhigh\n"
            "CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=codex-req-primary\n",
        )
        write_text(self.pointer, "missing-dr\n")
        write_text(
            task_dir / "06-过程记录.md",
            "- 第1轮 | 设计评审 | 评审人 Codex/codex-req-primary | 作者 Antigravity/gemini-4-neon-xhigh | PASS | ok\n",
        )
        res_no_dr = self.run_validate_stage(task_dir, "PLAN")
        self.assertEqual(res_no_dr.returncode, 2, res_no_dr.stdout + res_no_dr.stderr)
        self.assertIn("CROSS_HARNESS_PROVIDER_DESIGN_REVIEWER", res_no_dr.stderr)

        # Invalid active-profile fails even on INIT -> REQ transition.
        write_text(
            task_dir / "task_plan.md",
            "workflow_tier: STANDARD\n"
            "current_stage: INIT\n"
            "current_step: INIT.1\n"
            "steps:\n"
            "  INIT.1: { status: completed, artifacts: [], verification: null, notes: [] }\n",
        )
        write_text(self.pointer, "../escape\n")
        res_bad_ptr = self.run_validate_stage(task_dir, "REQ")
        self.assertEqual(res_bad_ptr.returncode, 2, res_bad_ptr.stderr)

        # CROSS_HARNESS_CONFIG overrides active-profile in validate-stage without modifying pointer.
        alt_cfg = self.tmp / "alt-stage.env"
        write_text(
            alt_cfg,
            full_profile(
                spec_provider="claude",
                design_reviewer_provider="codex",
                extra_lines="CROSS_HARNESS_PROVIDER_SPEC_REQUIREMENTS=antigravity\n",
            ),
        )
        write_text(self.pointer, "missing-dr\n")
        write_text(
            task_dir / "task_plan.md",
            "workspace_id: ws-test\n"
            "task_id: T-AP2\n"
            "workflow_tier: FULL\n"
            "current_stage: REVIEW\n"
            "current_step: REVIEW.1\n"
            "steps:\n"
            "  REVIEW.1: { status: completed, artifacts: [], verification: null, notes: [] }\n",
        )
        write_text(
            task_dir / "06-过程记录.md",
            "- 第1轮 | 设计评审 | 评审人 Codex/codex-req-primary | 作者 Antigravity/gemini-4-neon-xhigh | PASS | ok\n",
        )
        res_override = self.run_validate_stage(
            task_dir, "PLAN", extra_env={"CROSS_HARNESS_CONFIG": str(alt_cfg)}
        )
        self.assertEqual(res_override.returncode, 0, res_override.stdout + res_override.stderr)
        self.assertEqual(self.pointer.read_text(encoding="utf-8"), "missing-dr\n")

    def test_legacy_mode_without_active_profile_unchanged(self) -> None:
        # Remove profiles dir / ensure no active-profile file exists.
        if self.pointer.exists():
            self.pointer.unlink()
        write_text(
            self.home / ".cross-harness" / "config.env",
            "CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=home-claude\n",
        )
        write_text(
            self.repo / ".cross-harness.env",
            "CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=repo-codex\n",
        )
        res = self.run_create_workers(["--profile", "requirements", "--roles", "both", "--dry-run"])
        self.assertEqual(res.returncode, 0, res.stderr)
        data = json.loads(res.stdout)
        # Built-in role & effort defaults remain active in legacy mode.
        self.assertEqual(data["workers"][0]["provider"], "codex")
        self.assertEqual(data["workers"][0]["model"], "repo-codex")
        self.assertEqual(data["workers"][0]["effort"], "high")
        self.assertEqual(data["workers"][1]["provider"], "claude")
        self.assertEqual(data["workers"][1]["model"], "home-claude")
        self.assertEqual(data["workers"][1]["effort"], "high")
        self.assertIn(f"source=config:{self.repo / '.cross-harness.env'}", res.stderr)
        self.assertIn(f"source=config:{self.home / '.cross-harness' / 'config.env'}", res.stderr)

    def test_validate_stage_accepts_profile_specific_design_author_and_rejects_unassigned(self) -> None:
        # P1: SPEC=claude, DESIGNER_REQUIREMENTS=antigravity, DESIGN_REVIEWER=codex.
        combo = self.profiles_dir / "combo.env"
        write_text(
            combo,
            full_profile(
                spec_provider="claude",
                design_reviewer_provider="codex",
                extra_lines="CROSS_HARNESS_PROVIDER_DESIGNER_REQUIREMENTS=antigravity\n",
            ),
        )
        write_text(self.pointer, "combo\n")

        # Designer and design-reviewer dry-run succeed and stay cross-family.
        res_des = self.run_create_workers(["--profile", "requirements", "--roles", "designer", "--dry-run"])
        self.assertEqual(res_des.returncode, 0, res_des.stderr)
        self.assertEqual(json.loads(res_des.stdout)["workers"][0]["provider"], "antigravity")
        res_rev = self.run_create_workers(["--profile", "requirements", "--roles", "design-reviewer", "--dry-run"])
        self.assertEqual(res_rev.returncode, 0, res_rev.stderr)
        self.assertEqual(json.loads(res_rev.stdout)["workers"][0]["provider"], "codex")

        task_dir = self.tmp / "task-p1"
        write_text(
            task_dir / "task_plan.md",
            "workspace_id: ws-test\n"
            "task_id: T-P1\n"
            "workflow_tier: FULL\n"
            "current_stage: REVIEW\n"
            "current_step: REVIEW.1\n"
            "steps:\n"
            "  REVIEW.1: { status: completed, artifacts: [], verification: null, notes: [] }\n",
        )

        # Text record: Antigravity author (from DESIGNER_REQUIREMENTS) and Claude author (from SPEC) pass.
        write_text(
            task_dir / "06-过程记录.md",
            "- 第1轮 | 设计评审 | 评审人 Codex/codex-req-primary | 作者 Antigravity/gemini-4-neon-xhigh | PASS | ok\n",
        )
        res_text_agy = self.run_validate_stage(task_dir, "PLAN")
        self.assertEqual(res_text_agy.returncode, 0, res_text_agy.stdout + res_text_agy.stderr)

        write_text(
            task_dir / "06-过程记录.md",
            "- 第1轮 | 设计评审 | 评审人 Codex/codex-req-primary | 作者 Claude/claude-req-primary | PASS | ok\n",
        )
        res_text_claude = self.run_validate_stage(task_dir, "PLAN")
        self.assertEqual(res_text_claude.returncode, 0, res_text_claude.stdout + res_text_claude.stderr)

        # Text record: unassigned provider (codex) or mismatched model is rejected.
        write_text(
            task_dir / "06-过程记录.md",
            "- 第1轮 | 设计评审 | 评审人 Codex/codex-req-primary | 作者 Codex/codex-req-fallback | PASS | bad\n",
        )
        res_text_unassigned = self.run_validate_stage(task_dir, "PLAN")
        self.assertEqual(res_text_unassigned.returncode, 2, res_text_unassigned.stdout + res_text_unassigned.stderr)

        write_text(
            task_dir / "06-过程记录.md",
            "- 第1轮 | 设计评审 | 评审人 Codex/codex-req-primary | 作者 Antigravity/claude-req-primary | PASS | bad\n",
        )
        res_text_mismatch = self.run_validate_stage(task_dir, "PLAN")
        self.assertEqual(res_text_mismatch.returncode, 2, res_text_mismatch.stdout + res_text_mismatch.stderr)

        # gates.json: Antigravity author_model passes; unassigned/unrelated model rejected.
        gates_path = task_dir / "evidence" / "gates.json"
        write_text(
            gates_path,
            json.dumps({
                "design_review": {
                    "status": "pass",
                    "reviewer_model": "codex-req-primary",
                    "author_model": "gemini-4-neon-xhigh",
                }
            }),
        )
        res_gates_agy = self.run_validate_stage(task_dir, "PLAN")
        self.assertEqual(res_gates_agy.returncode, 0, res_gates_agy.stdout + res_gates_agy.stderr)

        write_text(
            gates_path,
            json.dumps({
                "design_review": {
                    "status": "pass",
                    "reviewer_model": "codex-req-primary",
                    "author_model": "codex-req-fallback",
                }
            }),
        )
        res_gates_unassigned = self.run_validate_stage(task_dir, "PLAN")
        self.assertEqual(res_gates_unassigned.returncode, 2, res_gates_unassigned.stdout + res_gates_unassigned.stderr)

        # Profile-specific override beats generic role: SPEC=claude + SPEC_REQUIREMENTS=antigravity must reject Claude.
        spec_override = self.profiles_dir / "spec-override.env"
        write_text(
            spec_override,
            full_profile(
                spec_provider="claude",
                design_reviewer_provider="codex",
                extra_lines="CROSS_HARNESS_PROVIDER_SPEC_REQUIREMENTS=antigravity\n",
            ),
        )
        write_text(self.pointer, "spec-override\n")
        write_text(
            gates_path,
            json.dumps({
                "design_review": {
                    "status": "pass",
                    "reviewer_model": "codex-req-primary",
                    "author_model": "claude-req-primary",
                }
            }),
        )
        res_override_gates = self.run_validate_stage(task_dir, "PLAN")
        self.assertEqual(res_override_gates.returncode, 2, res_override_gates.stdout + res_override_gates.stderr)
        gates_path.unlink()
        write_text(
            task_dir / "06-过程记录.md",
            "- 第1轮 | 设计评审 | 评审人 Codex/codex-req-primary | 作者 Claude/claude-req-primary | PASS | bad\n",
        )
        res_override_text = self.run_validate_stage(task_dir, "PLAN")
        self.assertEqual(res_override_text.returncode, 2, res_override_text.stdout + res_override_text.stderr)

        # Cross-family guard still blocks DESIGNER_REQUIREMENTS=antigravity + DESIGN_REVIEWER=antigravity.
        same_fam = self.profiles_dir / "same-fam-des.env"
        write_text(
            same_fam,
            full_profile(
                spec_provider="claude",
                design_reviewer_provider="antigravity",
                extra_lines="CROSS_HARNESS_PROVIDER_DESIGNER_REQUIREMENTS=antigravity\n",
            ),
        )
        write_text(self.pointer, "same-fam-des\n")
        res_same_fam = self.run_create_workers(["--profile", "requirements", "--roles", "designer", "--dry-run"])
        self.assertEqual(res_same_fam.returncode, 2, res_same_fam.stderr)
        self.assertIn("same model family 'google'", res_same_fam.stderr)

        # Missing all design author providers fails closed in active mode (bash 3.2 empty-array safe).
        no_author = self.profiles_dir / "no-author.env"
        write_text(
            no_author,
            "CROSS_HARNESS_PROVIDER_DESIGN_REVIEWER=codex\n"
            "CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=codex-req-primary\n",
        )
        write_text(self.pointer, "no-author\n")
        write_text(
            task_dir / "06-过程记录.md",
            "- 第1轮 | 设计评审 | 评审人 Codex/codex-req-primary | 作者 Antigravity/gemini-4-neon-xhigh | PASS | ok\n",
        )
        res_no_author = self.run_validate_stage(task_dir, "PLAN")
        self.assertEqual(res_no_author.returncode, 2, res_no_author.stdout + res_no_author.stderr)
        self.assertIn("CROSS_HARNESS_PROVIDER_SPEC", res_no_author.stderr)

        # Active profile with SPEC=claude, DESIGNER_REQUIREMENTS=antigravity, DESIGN_REVIEWER=codex
        # only needs requirements models for the providers actually used (antigravity + codex).
        des_only_models = self.profiles_dir / "des-only-models.env"
        write_text(
            des_only_models,
            "CROSS_HARNESS_PROVIDER_SPEC=claude\n"
            "CROSS_HARNESS_PROVIDER_DESIGNER_REQUIREMENTS=antigravity\n"
            "CROSS_HARNESS_PROVIDER_DESIGN_REVIEWER=codex\n"
            "CROSS_HARNESS_ANTIGRAVITY_MODEL_REQUIREMENTS=gemini-4-neon-xhigh\n"
            "CROSS_HARNESS_ANTIGRAVITY_EFFORT_REQUIREMENTS=high\n"
            "CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=codex-req-primary\n"
            "CROSS_HARNESS_CODEX_EFFORT_REQUIREMENTS=high\n",
        )
        write_text(self.pointer, "des-only-models\n")
        res_des_only = self.run_validate_stage(task_dir, "PLAN")
        self.assertEqual(res_des_only.returncode, 0, res_des_only.stdout + res_des_only.stderr)

    def test_active_profile_spaced_assignments_report_config_source(self) -> None:
        # P2: KEY = value with spaces around '=' must still report config:<file>, never default.
        spaced = self.profiles_dir / "spaced.env"
        write_text(
            spaced,
            "CROSS_HARNESS_PROVIDER_IMPLEMENTER = antigravity\n"
            "CROSS_HARNESS_PROVIDER_REVIEWER = claude\n"
            "CROSS_HARNESS_ANTIGRAVITY_MODEL_STANDARD = gemini-4-hydrogen-high\n"
            "CROSS_HARNESS_ANTIGRAVITY_EFFORT_STANDARD = high\n"
            "CROSS_HARNESS_CLAUDE_MODEL_STANDARD = claude-std-primary\n"
            "CROSS_HARNESS_CLAUDE_EFFORT_STANDARD = medium\n",
        )
        write_text(self.pointer, "spaced\n")

        res = self.run_create_workers(["--profile", "standard", "--roles", "both", "--dry-run"])
        self.assertEqual(res.returncode, 0, res.stderr)
        data = json.loads(res.stdout)
        self.assertEqual(data["workers"][0]["provider"], "antigravity")
        self.assertEqual(data["workers"][0]["model"], "gemini-4-hydrogen-high")
        self.assertEqual(data["workers"][0]["effort"], "high")
        self.assertIn(f"source=config:{spaced}", res.stderr)
        self.assertIn(f"effort-source=config:{spaced}", res.stderr)
        self.assertIn(f"provider-source=config:{spaced}", res.stderr)
        self.assertNotIn("source=default", res.stderr)
        self.assertNotIn("effort-source=default", res.stderr)
        self.assertNotIn("provider-source=default", res.stderr)


if __name__ == "__main__":
    unittest.main()
