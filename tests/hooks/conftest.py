"""Shared fixtures for hooks unit tests."""
import json
import subprocess
from pathlib import Path

import pytest


REPO_ROOT = Path(__file__).resolve().parents[2]


@pytest.fixture
def temp_git_repo(tmp_path: Path) -> Path:
    """Create a temp git repo with retained secret guard hook."""
    subprocess.run(["git", "init", "-q"], cwd=tmp_path, check=True)
    subprocess.run(["git", "config", "user.email", "test@local"], cwd=tmp_path, check=True)
    subprocess.run(["git", "config", "user.name", "Test"], cwd=tmp_path, check=True)
    src = REPO_ROOT / ".claude" / "hooks" / "guard-env-read.sh"
    if src.exists():
        dst = tmp_path / ".claude" / "hooks" / "guard-env-read.sh"
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_bytes(src.read_bytes())
        dst.chmod(0o755)
    return tmp_path


def run_hook(hook_path: Path, stdin_json: dict, cwd: Path) -> subprocess.CompletedProcess:
    """Invoke a hook script with stdin JSON; return CompletedProcess."""
    return subprocess.run(
        ["bash", str(hook_path)],
        input=json.dumps(stdin_json),
        capture_output=True,
        text=True,
        cwd=cwd,
    )
