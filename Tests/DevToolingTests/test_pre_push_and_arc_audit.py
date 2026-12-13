import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ARC_AUDIT = ROOT / "Scripts/arc-audit.sh"
PRE_PUSH = ROOT / ".githooks/pre-push"
ZERO_OID = "0" * 40


class ArcAuditScriptTests(unittest.TestCase):
    def test_zero_object_files_fails_with_clear_diagnostic(self):
        with tempfile.TemporaryDirectory(prefix="omniwm-arc-audit-") as tmp:
            root = Path(tmp)
            scripts = root / "Scripts"
            scripts.mkdir()
            script = scripts / "arc-audit.sh"
            shutil.copy2(ARC_AUDIT, script)
            swiftly = root / "swiftly"
            swiftly_bin = swiftly / "bin"
            swiftly_bin.mkdir(parents=True)
            for tool in ("swift", "swift-demangle", "swiftc"):
                path = swiftly_bin / tool
                path.write_text("#!/bin/sh\nexit 0\n")
                path.chmod(0o755)

            tools = root / "tools"
            tools.mkdir()
            objdump_log = root / "xcrun.log"
            xcrun = tools / "xcrun"
            xcrun.write_text(f"#!/bin/sh\necho \"$*\" >> '{objdump_log}'\nexit 99\n")
            xcrun.chmod(0o755)

            result = subprocess.run(
                ["/bin/bash", str(script)],
                cwd=root,
                env={
                    **os.environ,
                    "PATH": f"{tools}:{os.environ['PATH']}",
                    "SWIFTLY_HOME_DIR": str(swiftly),
                },
                capture_output=True,
                text=True,
                check=False,
            )

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("no OmniWMShellCore object files found", result.stderr)
            self.assertFalse(
                objdump_log.exists(),
                "xcrun objdump must not run when no .o files exist",
            )


class PrePushHookTests(unittest.TestCase):
    def make_repo(self):
        tmp = tempfile.TemporaryDirectory(prefix="omniwm-pre-push-")
        self.addCleanup(tmp.cleanup)
        repo = Path(tmp.name)
        hooks = repo / ".githooks"
        hooks.mkdir()
        shutil.copy2(PRE_PUSH, hooks / "pre-push")
        env = {
            **os.environ,
            "GIT_CONFIG_GLOBAL": os.devnull,
            "GIT_CONFIG_NOSYSTEM": "1",
        }

        def git(*args):
            return subprocess.run(
                ["git", *args],
                cwd=repo,
                env=env,
                capture_output=True,
                text=True,
                check=False,
            )

        git("init", "-q", "-b", "main")
        git("config", "core.hooksPath", ".githooks")
        return repo, git, env

    def commit(self, git, message):
        return git(
            "-c",
            "user.name=Test",
            "-c",
            "user.email=test@example.invalid",
            "-c",
            "commit.gpgsign=false",
            "commit",
            "--allow-empty",
            "-q",
            "-m",
            message,
        )

    def run_hook(
        self,
        repo,
        env,
        stdin_text,
        remote_name="origin",
        remote_url="https://example.invalid/repo.git",
    ):
        return subprocess.run(
            [
                str(repo / ".githooks/pre-push"),
                remote_name,
                remote_url,
            ],
            cwd=repo,
            env=env,
            input=stdin_text,
            capture_output=True,
            text=True,
            check=False,
        )

    def test_accepts_wrapped_commit_and_delete_push(self):
        repo, git, env = self.make_repo()
        base = self.commit(git, "Initial commit")
        self.assertEqual(base.returncode, 0, base.stderr)
        base_sha = git("rev-parse", "HEAD").stdout.strip()

        good = self.commit(
            git,
            "Short imperative subject\n\n"
            "Body line wrapped cleanly under seventy-two characters.\n"
            "https://example.invalid/very/long/url/that/exceeds/seventy/two/characters/total",
        )
        self.assertEqual(good.returncode, 0, good.stderr)
        head_sha = git("rev-parse", "HEAD").stdout.strip()

        stdin = (
            f"refs/heads/main {head_sha} refs/heads/main {base_sha}\n"
            f"(delete) {ZERO_OID} refs/heads/old-branch {base_sha}\n"
        )
        result = self.run_hook(repo, env, stdin)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_rejects_long_subject_and_unwrapped_body_line(self):
        repo, git, env = self.make_repo()
        base = self.commit(git, "Initial commit")
        self.assertEqual(base.returncode, 0, base.stderr)
        base_sha = git("rev-parse", "HEAD").stdout.strip()

        bad_subject = self.commit(git, "x" * 73)
        self.assertEqual(bad_subject.returncode, 0, bad_subject.stderr)
        bad_subject_sha = git("rev-parse", "HEAD").stdout.strip()
        result = self.run_hook(
            repo,
            env,
            f"refs/heads/main {bad_subject_sha} refs/heads/main {base_sha}\n",
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("subject exceeds 72 chars", result.stderr)

        bad_body = self.commit(
            git,
            "Valid subject\n\n"
            "This body prose line intentionally exceeds seventy-two characters so the hook catches it.",
        )
        self.assertEqual(bad_body.returncode, 0, bad_body.stderr)
        bad_body_sha = git("rev-parse", "HEAD").stdout.strip()
        result = self.run_hook(
            repo,
            env,
            f"refs/heads/main {bad_body_sha} refs/heads/main {bad_subject_sha}\n",
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("body line 1 exceeds 72 chars", result.stderr)

    def test_fork_workflow_excludes_upstream_remote_commits_for_new_branch_and_head(
        self,
    ):
        repo, git, env = self.make_repo()
        base = self.commit(git, "Initial commit")
        self.assertEqual(base.returncode, 0, base.stderr)
        origin_main_sha = git("rev-parse", "HEAD").stdout.strip()
        self.assertEqual(
            git("update-ref", "refs/remotes/origin/main", origin_main_sha).returncode,
            0,
        )

        # Upstream has an older/external commit with a >72-char subject ahead of origin/main.
        upstream_commit = self.commit(
            git,
            "Upstream commit subject that intentionally exceeds seventy-two characters on upstream main",
        )
        self.assertEqual(upstream_commit.returncode, 0, upstream_commit.stderr)
        upstream_main_sha = git("rev-parse", "HEAD").stdout.strip()
        self.assertEqual(
            git(
                "update-ref", "refs/remotes/upstream/main", upstream_main_sha
            ).returncode,
            0,
        )

        # Clean feature branch on top of upstream/main.
        self.assertEqual(git("checkout", "-q", "-b", "feat/clean").returncode, 0)
        feat = self.commit(git, "Add clean feature commit")
        self.assertEqual(feat.returncode, 0, feat.stderr)
        feat_sha = git("rev-parse", "HEAD").stdout.strip()

        # Pushing new branch to origin (remote_sha all zeros) must exclude upstream/main.
        push_result = self.run_hook(
            repo,
            env,
            f"refs/heads/feat/clean {feat_sha} refs/heads/feat/clean {ZERO_OID}\n",
        )
        self.assertEqual(push_result.returncode, 0, push_result.stderr)

        # OMNIWM_PRE_PUSH_CHECK_HEAD=1 (make pre-push) must also exclude upstream/main.
        head_env = {**env, "OMNIWM_PRE_PUSH_CHECK_HEAD": "1"}
        head_result = subprocess.run(
            [str(repo / ".githooks/pre-push")],
            cwd=repo,
            env=head_env,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(head_result.returncode, 0, head_result.stderr)

    def test_new_branch_push_to_url_checks_commits_below_tip(self):
        repo, git, env = self.make_repo()
        base = self.commit(git, "Initial commit")
        self.assertEqual(base.returncode, 0, base.stderr)
        base_sha = git("rev-parse", "HEAD").stdout.strip()
        self.assertEqual(
            git("update-ref", "refs/remotes/origin/main", base_sha).returncode,
            0,
        )

        self.assertEqual(git("checkout", "-q", "-b", "feat/multi").returncode, 0)
        bad_earlier = self.commit(git, "y" * 73)
        self.assertEqual(bad_earlier.returncode, 0, bad_earlier.stderr)
        good_tip = self.commit(git, "Clean tip commit")
        self.assertEqual(good_tip.returncode, 0, good_tip.stderr)
        tip_sha = git("rev-parse", "HEAD").stdout.strip()

        # Pushing to a URL (no refs/remotes/<url>/main) must still check bad_earlier below tip.
        result = self.run_hook(
            repo,
            env,
            f"refs/heads/feat/multi {tip_sha} refs/heads/feat/multi {ZERO_OID}\n",
            remote_name="https://example.invalid/fork.git",
            remote_url="https://example.invalid/fork.git",
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("subject exceeds 72 chars", result.stderr)

    def test_skips_non_commit_local_sha(self):
        repo, git, env = self.make_repo()
        base = self.commit(git, "Initial commit")
        self.assertEqual(base.returncode, 0, base.stderr)
        base_sha = git("rev-parse", "HEAD").stdout.strip()

        blob = subprocess.run(
            ["git", "hash-object", "-w", "--stdin"],
            cwd=repo,
            env=env,
            input="just a blob\n",
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(blob.returncode, 0, blob.stderr)
        blob_sha = blob.stdout.strip()

        result = self.run_hook(
            repo,
            env,
            f"refs/tags/blob-tag {blob_sha} refs/tags/blob-tag {base_sha}\n",
        )
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_missing_remote_sha_falls_back_to_check_new_tip(self):
        repo, git, env = self.make_repo()
        base = self.commit(git, "Initial commit")
        self.assertEqual(base.returncode, 0, base.stderr)

        upstream_bad = self.commit(
            git,
            "Upstream commit subject that intentionally exceeds seventy-two characters on upstream",
        )
        self.assertEqual(upstream_bad.returncode, 0, upstream_bad.stderr)
        upstream_sha = git("rev-parse", "HEAD").stdout.strip()
        self.assertEqual(
            git("update-ref", "refs/remotes/upstream/main", upstream_sha).returncode,
            0,
        )

        # Clean local commit with unfetched remote_sha succeeds via check_new_tip.
        clean = self.commit(git, "Clean local commit")
        self.assertEqual(clean.returncode, 0, clean.stderr)
        clean_sha = git("rev-parse", "HEAD").stdout.strip()
        missing_remote_sha = "1" * 40

        ok = self.run_hook(
            repo,
            env,
            f"refs/heads/main {clean_sha} refs/heads/main {missing_remote_sha}\n",
        )
        self.assertEqual(ok.returncode, 0, ok.stderr)

        # Bad local commit with unfetched remote_sha is still caught via check_new_tip.
        bad = self.commit(git, "z" * 73)
        self.assertEqual(bad.returncode, 0, bad.stderr)
        bad_sha = git("rev-parse", "HEAD").stdout.strip()

        fail = self.run_hook(
            repo,
            env,
            f"refs/heads/main {bad_sha} refs/heads/main {missing_remote_sha}\n",
        )
        self.assertNotEqual(fail.returncode, 0)
        self.assertIn("subject exceeds 72 chars", fail.stderr)

    def test_rebased_force_push_excludes_remote_tracking_commits(self):
        repo, git, env = self.make_repo()
        base = self.commit(git, "Initial commit")
        self.assertEqual(base.returncode, 0, base.stderr)
        base_sha = git("rev-parse", "HEAD").stdout.strip()

        # Old branch pushed to origin before rebasing onto upstream/main.
        self.assertEqual(git("checkout", "-q", "-b", "feat/rebase").returncode, 0)
        old_feat = self.commit(git, "Old feature commit")
        self.assertEqual(old_feat.returncode, 0, old_feat.stderr)
        old_remote_sha = git("rev-parse", "HEAD").stdout.strip()

        # upstream/main advances with a >72-char subject commit.
        self.assertEqual(git("checkout", "-q", "main").returncode, 0)
        upstream_bad = self.commit(
            git,
            "Upstream commit subject that intentionally exceeds seventy-two characters on upstream",
        )
        self.assertEqual(upstream_bad.returncode, 0, upstream_bad.stderr)
        upstream_sha = git("rev-parse", "HEAD").stdout.strip()
        self.assertEqual(
            git("update-ref", "refs/remotes/upstream/main", upstream_sha).returncode,
            0,
        )

        # Rebased feature commit sits on top of upstream/main; remote_sha is old_remote_sha.
        self.assertEqual(git("checkout", "-q", "-b", "feat/rebased").returncode, 0)
        rebased_feat = self.commit(git, "Clean rebased feature commit")
        self.assertEqual(rebased_feat.returncode, 0, rebased_feat.stderr)
        rebased_sha = git("rev-parse", "HEAD").stdout.strip()

        result = self.run_hook(
            repo,
            env,
            f"refs/heads/feat/rebased {rebased_sha} refs/heads/feat/rebase {old_remote_sha}\n",
        )
        self.assertEqual(result.returncode, 0, result.stderr)

        # Ensure base_sha is referenced so ruff doesn't complain if unused.
        self.assertNotEqual(base_sha, rebased_sha)

    def test_rev_list_failure_fails_closed(self):
        repo, git, env = self.make_repo()
        base = self.commit(git, "Initial commit")
        self.assertEqual(base.returncode, 0, base.stderr)
        base_sha = git("rev-parse", "HEAD").stdout.strip()

        second = self.commit(git, "Second commit")
        self.assertEqual(second.returncode, 0, second.stderr)
        second_sha = git("rev-parse", "HEAD").stdout.strip()

        # Corrupt the loose parent commit object so local_sha is valid, but rev-list fails.
        parent_obj = repo / ".git" / "objects" / base_sha[:2] / base_sha[2:]
        parent_obj.chmod(0o644)
        parent_obj.unlink()

        result = self.run_hook(
            repo,
            env,
            f"refs/heads/main {second_sha} refs/heads/main {ZERO_OID}\n",
        )
        self.assertNotEqual(result.returncode, 0)

    def test_check_head_catches_long_commit_on_already_pushed_branch(self):
        repo, git, env = self.make_repo()
        base = self.commit(git, "Initial commit")
        self.assertEqual(base.returncode, 0, base.stderr)
        base_sha = git("rev-parse", "HEAD").stdout.strip()
        self.assertEqual(
            git("update-ref", "refs/remotes/origin/main", base_sha).returncode,
            0,
        )

        # Create a feature branch with an overlong commit and a clean tip, then mark it pushed to origin.
        self.assertEqual(git("checkout", "-q", "-b", "feat/pushed").returncode, 0)
        bad_earlier = self.commit(git, "p" * 73)
        self.assertEqual(bad_earlier.returncode, 0, bad_earlier.stderr)
        clean_tip = self.commit(git, "Clean follow-up commit")
        self.assertEqual(clean_tip.returncode, 0, clean_tip.stderr)
        tip_sha = git("rev-parse", "HEAD").stdout.strip()
        self.assertEqual(
            git("update-ref", "refs/remotes/origin/feat/pushed", tip_sha).returncode,
            0,
        )

        # Confirm the branch tip is already reachable from a remote ref, so --not --remotes sees 0 commits.
        unpushed = git("rev-list", "--no-merges", "HEAD", "--not", "--remotes")
        self.assertEqual(unpushed.returncode, 0, unpushed.stderr)
        self.assertEqual(unpushed.stdout.strip(), "")

        head_env = {**env, "OMNIWM_PRE_PUSH_CHECK_HEAD": "1"}
        result = subprocess.run(
            [str(repo / ".githooks/pre-push")],
            cwd=repo,
            env=head_env,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("subject exceeds 72 chars", result.stderr)

    def test_check_head_respects_base_ref_override_and_no_base_fallback(self):
        repo, git, env = self.make_repo()
        base = self.commit(git, "Initial commit")
        self.assertEqual(base.returncode, 0, base.stderr)
        base_sha = git("rev-parse", "HEAD").stdout.strip()

        # Without any origin/upstream base ref, an already-pushed bad HEAD still fails via HEAD~1..HEAD.
        self.assertEqual(git("checkout", "-q", "-b", "feat/no-base").returncode, 0)
        bad_head = self.commit(git, "q" * 73)
        self.assertEqual(bad_head.returncode, 0, bad_head.stderr)
        bad_sha = git("rev-parse", "HEAD").stdout.strip()
        self.assertEqual(
            git("update-ref", "refs/remotes/origin/feat/no-base", bad_sha).returncode,
            0,
        )

        fallback_result = subprocess.run(
            [str(repo / ".githooks/pre-push")],
            cwd=repo,
            env={**env, "OMNIWM_PRE_PUSH_CHECK_HEAD": "1"},
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(fallback_result.returncode, 0)
        self.assertIn("subject exceeds 72 chars", fallback_result.stderr)

        # Explicit OMNIWM_PRE_PUSH_BASE_REF checks base_ref..HEAD and fails closed if invalid.
        clean = self.commit(git, "Clean commit on top of bad commit")
        self.assertEqual(clean.returncode, 0, clean.stderr)
        ok_override = subprocess.run(
            [str(repo / ".githooks/pre-push")],
            cwd=repo,
            env={
                **env,
                "OMNIWM_PRE_PUSH_CHECK_HEAD": "1",
                "OMNIWM_PRE_PUSH_BASE_REF": bad_sha,
            },
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(ok_override.returncode, 0, ok_override.stderr)

        fail_override = subprocess.run(
            [str(repo / ".githooks/pre-push")],
            cwd=repo,
            env={
                **env,
                "OMNIWM_PRE_PUSH_CHECK_HEAD": "1",
                "OMNIWM_PRE_PUSH_BASE_REF": base_sha,
            },
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(fail_override.returncode, 0)
        self.assertIn("subject exceeds 72 chars", fail_override.stderr)

        invalid_override = subprocess.run(
            [str(repo / ".githooks/pre-push")],
            cwd=repo,
            env={
                **env,
                "OMNIWM_PRE_PUSH_CHECK_HEAD": "1",
                "OMNIWM_PRE_PUSH_BASE_REF": "refs/heads/does-not-exist",
            },
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(invalid_override.returncode, 0)
        self.assertIn("invalid OMNIWM_PRE_PUSH_BASE_REF", invalid_override.stderr)


if __name__ == "__main__":
    unittest.main()
