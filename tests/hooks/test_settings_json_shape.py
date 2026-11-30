"""Verify .claude/settings.json Clean Minimal security shape."""
import json
from pathlib import Path

from tests.hooks.conftest import REPO_ROOT


SETTINGS = REPO_ROOT / ".claude/settings.json"


def load():
    return json.loads(SETTINGS.read_text())


class TestBasicPermissions:
    def test_write_edit_read_in_allow(self):
        allow = load()["permissions"]["allow"]
        for n in ("Write", "Edit", "Read"):
            assert n in allow, f"{n} (bare) should be in allow"

    def test_legacy_attest_and_override_retired_from_allow(self):
        allow = load()["permissions"]["allow"]
        for retired in ("codex-attest", "kimi-attest", "codex-companion", "attest-override"):
            assert not any(retired in p for p in allow), f"{retired} must not be in allow"

    def test_state_and_self_tamper_denies_retained(self):
        deny = set(load()["permissions"]["deny"])
        for rule in [
            "Bash(*.claude/state*)",
            "Edit(AGENTS.md)",
            "Write(AGENTS.md)",
            "Edit(CLAUDE.md)",
            "Write(CLAUDE.md)",
            "Write(~/.claude/plugins/cache/openai-codex/**)",
            "Edit(~/.claude/plugins/cache/openai-codex/**)",
        ]:
            assert rule in deny, f"Missing security deny rule: {rule}"


class TestSecretDeny:
    def test_env_files_denied(self):
        deny = set(load()["permissions"]["deny"])
        for p in ["Read(**/.env)", "Edit(**/.env)", "Write(**/.env)"]:
            assert p in deny

    def test_ios_credentials_denied(self):
        deny = set(load()["permissions"]["deny"])
        for p in [
            "Read(**/GoogleService-Info.plist)",
            "Read(**/*.mobileprovision)",
            "Read(**/*.p12)",
        ]:
            assert p in deny

    def test_npm_style_denied(self):
        deny = set(load()["permissions"]["deny"])
        for p in ["Read(**/.npmrc)", "Read(**/.netrc)", "Read(**/.pypirc)"]:
            assert p in deny


class TestGitContentBypassDenyR6F2:
    def test_git_show_secret_paths_denied(self):
        deny = set(load()["permissions"]["deny"])
        assert "Bash(git show *.env*)" in deny
        assert "Bash(git show *secrets/*)" in deny
        assert "Bash(git show *.p12*)" in deny
        assert "Bash(git show *mobileprovision*)" in deny
        assert "Bash(git show *GoogleService-Info.plist*)" in deny

    def test_git_diff_secret_paths_denied(self):
        deny = set(load()["permissions"]["deny"])
        assert "Bash(git diff *.env*)" in deny
        assert "Bash(git diff *secrets/*)" in deny

    def test_git_grep_secret_paths_denied(self):
        deny = set(load()["permissions"]["deny"])
        assert "Bash(git grep *secrets/*)" in deny


class TestBlobShaExfilDenyP1F4:
    """P1-F4: two-step blob-SHA exfil (ls-files -s -> show <sha>) must fail."""

    def test_broad_git_show_allow_removed(self):
        allow = set(load()["permissions"]["allow"])
        assert "Bash(git show:*)" not in allow, \
            "broad Bash(git show:*) allow enables show <blob-sha> bypass"

    def test_git_cat_file_p_denied(self):
        deny = set(load()["permissions"]["deny"])
        assert "Bash(git cat-file -p:*)" in deny

    def test_git_ls_files_s_secret_paths_denied(self):
        deny = set(load()["permissions"]["deny"])
        for p in [
            "Bash(git ls-files -s *.env*)",
            "Bash(git ls-files -s *secrets/*)",
            "Bash(git ls-files -s *.p12*)",
            "Bash(git ls-files -s *mobileprovision*)",
            "Bash(git ls-files -s *GoogleService-Info.plist*)",
            "Bash(git ls-files -s *.pem)",
            "Bash(git ls-files -s *id_rsa*)",
        ]:
            assert p in deny, f"missing deny: {p}"

    def test_narrow_git_show_allow_still_usable(self):
        allow = set(load()["permissions"]["allow"])
        assert any(p.startswith("Bash(git show HEAD") for p in allow)


class TestCleanMinimalHooks:
    def test_retired_hooks_and_lifecycles_absent(self):
        hooks = load()["hooks"]
        for retired_lifecycle in ("SessionStart", "UserPromptSubmit", "Stop"):
            assert retired_lifecycle not in hooks, f"{retired_lifecycle} must be retired"

        pre = hooks["PreToolUse"]
        all_cmds = [h.get("command", "") for g in pre for h in g.get("hooks", [])]
        for retired_hook in (
            "guard-attest-ledger.sh",
            "guard-git-push.sh",
            "pre-merge-warn.sh",
            "pre-commit-diff-scan.sh",
            "pre-edit-trust-boundary-hint.sh",
            "stop-response-check.sh",
            "skill-invoke-check.sh",
        ):
            assert not any(retired_hook in c for c in all_cmds), f"{retired_hook} must not be mounted"

    def test_guard_env_read_mounted_on_file_tools(self):
        pre = load()["hooks"]["PreToolUse"]
        mounted_matchers = set()
        for group in pre:
            m = group.get("matcher", "")
            for h in group.get("hooks", []):
                if "guard-env-read.sh" in h.get("command", ""):
                    mounted_matchers.add(m)
        assert mounted_matchers == {"Read", "Edit", "Write"}


class TestEnvExampleExemptionH25:
    def test_env_example_sample_template_dist_not_denied(self):
        deny = set(load()["permissions"]["deny"])
        for suffix in ("example", "sample", "template", "dist"):
            for action in ("Read", "Edit", "Write"):
                assert f"{action}(**/.env.{suffix})" not in deny

    def test_env_blanket_pattern_gone(self):
        deny = set(load()["permissions"]["deny"])
        for p in ["Read(**/.env.*)", "Edit(**/.env.*)", "Write(**/.env.*)"]:
            assert p not in deny

    def test_base_env_still_denied(self):
        deny = set(load()["permissions"]["deny"])
        for action in ("Read", "Edit", "Write"):
            assert f"{action}(**/.env)" in deny

    def test_env_enumeration_removed(self):
        deny = set(load()["permissions"]["deny"])
        for v in ("local", "production", "staging", "ci", "qa", "uat", "backup", "bak", "nas", "heroku"):
            for action in ("Read", "Edit", "Write"):
                assert f"{action}(**/.env.{v})" not in deny
