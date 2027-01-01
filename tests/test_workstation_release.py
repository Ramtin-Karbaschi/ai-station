import contextlib
import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "workstation_release", ROOT / "scripts/publish-workstation-release.py"
)
release = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(release)


class WorkstationReleaseTests(unittest.TestCase):
    def setUp(self):
        temporary = self.enterContext(tempfile.TemporaryDirectory())
        self.root = Path(temporary)
        self.local = self.root / "local"
        self.remote = str(self.root / "remote.git")
        release.git("init", "--bare", self.remote)
        release.git("init", "--initial-branch=development", str(self.local))
        self.enterContext(contextlib.chdir(self.local))
        self.version = self.local / "VERSION"
        self.base = self.commit("0.1.7")
        release.git("push", self.remote, *(f"{self.base}:refs/heads/{name}" for name in release.BRANCHES))
        self.candidate = self.commit("0.1.8")
        release.git("push", self.remote, "HEAD:refs/heads/development")

    def commit(self, version):
        self.version.write_text(version + "\n", encoding="utf-8")
        release.git("add", "VERSION")
        release.git(
            "-c", "user.name=Release Fixture", "-c", "user.email=fixture@example.invalid",
            "-c", "commit.gpgsign=false", "commit", "-m", f"Prepare {version}",
        )
        return release.git("rev-parse", "HEAD")

    def stage(self):
        release.advance(self.remote, release.branch_heads(self.remote), self.candidate, "stage")
        return release.branch_heads(self.remote)

    def test_publish_moves_main_and_tags_the_exact_accepted_stage_commit(self):
        heads = self.stage()
        digests = {"fixture.bin": "sha256:abc"}
        assets = [{"name": "fixture.bin", "digest": "sha256:abc", "state": "uploaded"}]
        draft = {"draft": True, "assets": assets}
        notes = self.local / "notes.md"
        notes.write_text("Public notes\n", encoding="utf-8")
        published = False

        def call_github(*args):
            nonlocal published
            if args[:2] == ("release", "edit"):
                self.assertEqual(release.branch_heads(self.remote), dict.fromkeys(release.BRANCHES, self.candidate))
                self.assertTrue(release.git("ls-remote", self.remote, "refs/tags/v0.1.8").startswith(self.candidate))
                published = True
            if args == ("api", f"repos/{release.REPOSITORY}/releases/latest"):
                return json.dumps({"tag_name": "v0.1.8", "draft": not published, "prerelease": False,
                                   "html_url": "https://example.invalid/release", "assets": assets})
            return ""

        with (
            patch.object(release, "validate_run") as validate_run,
            patch.object(release, "download_assets", return_value=([self.local / "fixture.bin"], digests)),
            patch.object(release, "find_release", side_effect=[None, draft]),
            patch.object(release, "github", side_effect=call_github),
        ):
            release.publish(self.remote, heads, 123, notes)
        validate_run.assert_called_once_with(123, self.candidate)
        self.assertTrue(published)

    def test_branch_move_after_acceptance_prevents_promotion_and_tag(self):
        heads = self.stage()
        self.commit("0.1.9")
        release.git("push", self.remote, "HEAD:refs/heads/development")
        with self.assertRaisesRegex(ValueError, "A branch moved"):
            release.advance(self.remote, heads, self.candidate, "main", "v0.1.8")
        self.assertEqual(release.branch_heads(self.remote)["main"], self.base)
        self.assertEqual(release.git("ls-remote", self.remote, "refs/tags/v0.1.8"), "")

    def test_divergent_main_is_rejected(self):
        self.stage()
        release.git("switch", "--detach", self.base)
        other = self.commit("0.1.7.1")
        release.git("push", self.remote, "HEAD:refs/heads/main")
        with self.assertRaises(subprocess.CalledProcessError):
            release.advance(self.remote, release.branch_heads(self.remote), self.candidate, "main", "v0.1.8")
        self.assertEqual(release.branch_heads(self.remote)["main"], other)

    def test_wrong_workflow_source_is_rejected(self):
        run = {"head_sha": self.base, "head_branch": "stage",
               "path": ".github/workflows/windows-release.yml", "event": "workflow_dispatch", "conclusion": "success"}
        with patch.object(release, "github", return_value=json.dumps(run)):
            with self.assertRaisesRegex(ValueError, "current Stage commit"):
                release.validate_run(123, self.candidate)


if __name__ == "__main__":
    unittest.main()
