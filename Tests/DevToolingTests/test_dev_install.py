import os
import shutil
import subprocess
import tempfile
import unicodedata
import unittest
from pathlib import Path


class DevInstallTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="omniwm-dev-tests-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        scripts = self.root / "Scripts"
        scripts.mkdir()
        source = Path(__file__).resolve().parents[2] / "Scripts" / "omniwm-dev.sh"
        self.script = scripts / source.name
        shutil.copy2(source, self.script)
        self.write_command(
            scripts / "package-app.sh",
            'mkdir -p "$OMNIWM_TEST_ROOT/dist/$OMNIWM_APP_NAME.app"\n'
            'printf built > "$OMNIWM_TEST_ROOT/dist/$OMNIWM_APP_NAME.app/new-build"\n',
        )
        tools = self.root / "tools"
        tools.mkdir()
        self.write_command(tools / "osascript", "printf '0\\n'\n")
        self.write_command(tools / "pgrep", "exit 1\n")
        self.write_command(tools / "sleep", "exit 0\n")
        self.write_command(tools / "open", 'touch "$OMNIWM_TEST_ROOT/opened"\n')
        self.config = self.root / "config"
        self.release_config = self.config / "omniwm"
        self.release_config.mkdir(parents=True)
        self.dev_config = self.config / "omniwm-dev"
        self.dev_app = self.root / "Applications" / "OmniWM Dev.app"
        self.environment = {
            **os.environ,
            "PATH": f"{tools}:{os.environ['PATH']}",
            "OMNIWM_TEST_ROOT": str(self.root),
            "OMNIWM_DEV_INSTALL_DIR": str(self.dev_app.parent),
            "OMNIWM_RELEASE_APP": str(self.root / "Release.app"),
            "XDG_CONFIG_HOME": str(self.config),
        }
        self.environment.pop("OMNIWM_DEV_APP_NAME", None)

    @staticmethod
    def write_command(path, body):
        path.write_text("#!/bin/bash\nset -eu\n" + body)
        path.chmod(0o755)

    def install(self):
        return subprocess.run(
            ["/bin/bash", str(self.script), "install"],
            env=self.environment,
            text=True,
            capture_output=True,
            check=False,
        )

    def test_shutdown_timeout_preserves_installation_and_settings(self):
        self.dev_app.mkdir(parents=True)
        previous_build = self.dev_app / "previous-build"
        previous_build.write_text("installed")
        self.write_command(self.root / "tools" / "pgrep", "printf '123\\n'\n")

        result = self.install()

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("still running", result.stderr)
        self.assertEqual(previous_build.read_text(), "installed")
        self.assertFalse(self.dev_config.exists())
        self.assertFalse((self.root / "opened").exists())

    def test_settings_are_copied_once_as_an_independent_file(self):
        original = self.root / "original-settings.luau"
        original.write_text("return { gaps = { size = 8 } }\n")
        (self.release_config / "settings.luau").symlink_to(original)

        result = self.install()

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.dev_app / "new-build").read_text(), "built")
        self.assertFalse((self.root / "dist" / self.dev_app.name).exists())
        dev_settings = self.dev_config / "settings.luau"
        self.assertFalse(dev_settings.is_symlink())
        self.assertEqual(dev_settings.read_text(), original.read_text())
        dev_settings.write_text("return { gaps = { size = 4 } }\n")
        previous_build = self.dev_app / "previous-build"
        previous_build.write_text("obsolete")
        result = self.install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.dev_app / "new-build").read_text(), "built")
        self.assertFalse((self.root / "dist" / self.dev_app.name).exists())
        self.assertFalse(previous_build.exists())
        self.assertEqual(dev_settings.read_text(), "return { gaps = { size = 4 } }\n")
        self.assertEqual(original.read_text(), "return { gaps = { size = 8 } }\n")

    def test_move_failure_stops_before_success_message_and_launch(self):
        self.write_command(self.root / "tools" / "mv", "exit 1\n")

        result = self.install()

        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("omniwm-dev: installed", result.stdout)
        self.assertFalse((self.root / "opened").exists())
        self.assertEqual(
            (self.root / "dist" / self.dev_app.name / "new-build").read_text(), "built"
        )

    def test_only_old_release_settings_leaves_dev_to_use_defaults(self):
        (self.release_config / "settings.toml").write_text("[gaps]\nsize = 21\n")
        result = self.install()

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(self.dev_config.is_dir())
        self.assertFalse((self.dev_config / "settings.luau").exists())
        self.assertTrue((self.root / "opened").exists())

    def test_quit_passes_discovered_release_bundle_id_and_scopes_pgrep_to_current_user(
        self,
    ):
        import plistlib

        release_app = self.root / "Release.app"
        plist_path = release_app / "Contents" / "Info.plist"
        plist_path.parent.mkdir(parents=True)
        with plist_path.open("wb") as handle:
            plistlib.dump({"CFBundleIdentifier": "dev.w0wl0lxd.OmniWM"}, handle)

        self.write_command(
            self.root / "tools" / "osascript",
            'printf "%s\\n" "$@" > "$OMNIWM_TEST_ROOT/osascript-args.log"\n'
            'cat > "$OMNIWM_TEST_ROOT/osascript-stdin.js"\n'
            "printf '0\\n'\n",
        )
        self.write_command(
            self.root / "tools" / "pgrep",
            'printf "%s\\n" "$@" > "$OMNIWM_TEST_ROOT/pgrep-args.log"\nexit 1\n',
        )

        result = self.install()
        self.assertEqual(result.returncode, 0, result.stderr)

        osascript_args = (self.root / "osascript-args.log").read_text().splitlines()
        self.assertIn("com.barut.OmniWM", osascript_args)
        self.assertIn("com.barut.OmniWM.dev", osascript_args)
        self.assertIn("dev.w0wl0lxd.OmniWM", osascript_args)
        jxa = (self.root / "osascript-stdin.js").read_text()
        self.assertIn("const bundleURL = app.bundleURL;", jxa)
        self.assertIn(
            "bundleURL ? ObjC.unwrap(bundleURL.path.stringByResolvingSymlinksInPath) : null",
            jxa,
        )

        pgrep_args = (self.root / "pgrep-args.log").read_text().splitlines()
        self.assertEqual(pgrep_args, ["-u", str(os.getuid()), "-x", "OmniWM"])

    def test_overlapping_dev_and_release_paths_are_rejected(self):
        cases = [
            (self.root / "Apps" / "OmniWM.app", self.root / "Apps" / "OmniWM.app"),
            (
                self.root / "Apps" / "OmniWM.app" / "Nested" / "Dev.app",
                self.root / "Apps" / "OmniWM.app",
            ),
            (
                self.root / "Apps" / "OmniWM.app",
                self.root / "Apps" / "OmniWM.app" / "Contents" / "Rel.app",
            ),
        ]
        for dev_app, release_app in cases:
            with self.subTest(dev=str(dev_app), release=str(release_app)):
                env = {
                    **self.environment,
                    "OMNIWM_DEV_INSTALL_DIR": str(dev_app.parent),
                    "OMNIWM_DEV_APP_NAME": dev_app.name.removesuffix(".app"),
                    "OMNIWM_RELEASE_APP": str(release_app),
                }
                result = subprocess.run(
                    ["/bin/bash", str(self.script), "install"],
                    env=env,
                    text=True,
                    capture_output=True,
                    check=False,
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("must not overlap", result.stderr)

    def test_case_variant_overlap_on_case_insensitive_filesystem(self):
        probe_upper = self.root / "CaseProbe"
        probe_upper.mkdir()
        probe_lower = self.root / "caseprobe"
        is_case_insensitive = probe_lower.exists() and os.path.samefile(
            probe_upper, probe_lower
        )
        if not is_case_insensitive:
            self.skipTest("filesystem is case-sensitive")

        apps_dir = self.root / "MixedApps"
        apps_dir.mkdir()
        release_existing = apps_dir / "OmniWM.app"
        release_existing.mkdir()

        cases = [
            # Release exists with mixed case; Dev does not exist yet with different case in parent and leaf.
            (self.root / "mixedapps" / "omniwm.app", release_existing),
            # Neither app exists yet, shared existing ancestor has different casing.
            (
                self.root / "mixedapps" / "Sub" / "Target.app",
                self.root / "MixedApps" / "sub" / "target.app",
            ),
            # Parent/child overlap across case variants.
            (self.root / "mixedapps" / "omniwm.app" / "Nested.app", release_existing),
        ]
        for dev_app, release_app in cases:
            with self.subTest(dev=str(dev_app), release=str(release_app)):
                env = {
                    **self.environment,
                    "OMNIWM_DEV_INSTALL_DIR": str(dev_app.parent),
                    "OMNIWM_DEV_APP_NAME": dev_app.name.removesuffix(".app"),
                    "OMNIWM_RELEASE_APP": str(release_app),
                }
                result = subprocess.run(
                    ["/bin/bash", str(self.script), "install"],
                    env=env,
                    text=True,
                    capture_output=True,
                    check=False,
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("must not overlap", result.stderr)
                self.assertTrue(release_existing.exists())

    def test_symlink_leaf_overlap_is_rejected_both_directions(self):
        external_release_target = self.root / "NixStore" / "OmniWM.app"
        external_release_target.mkdir(parents=True)
        external_dev_target = self.root / "ExternalDev" / "OmniWM Dev.app"
        external_dev_target.mkdir(parents=True)

        # Case 1: RELEASE_APP is a symlink inside DEV_APP pointing elsewhere.
        dev_dir_1 = self.root / "Case1" / "OmniWM Dev.app"
        dev_dir_1.mkdir(parents=True)
        release_link_inside_dev = dev_dir_1 / "Release.app"
        release_link_inside_dev.symlink_to(external_release_target)

        # Case 2: DEV_APP is a symlink inside RELEASE_APP pointing elsewhere.
        release_dir_2 = self.root / "Case2" / "OmniWM.app"
        release_dir_2.mkdir(parents=True)
        dev_link_inside_release = release_dir_2 / "OmniWM Dev.app"
        dev_link_inside_release.symlink_to(external_dev_target)

        # Case 3: DEV_APP is a broken symlink inside RELEASE_APP pointing elsewhere.
        release_dir_3 = self.root / "Case3" / "OmniWM.app"
        release_dir_3.mkdir(parents=True)
        broken_dev_link = release_dir_3 / "OmniWM Dev.app"
        broken_dev_link.symlink_to(self.root / "DoesNotExist" / "OmniWM Dev.app")

        cases = [
            (dev_dir_1, release_link_inside_dev),
            (dev_link_inside_release, release_dir_2),
            (broken_dev_link, release_dir_3),
        ]
        for dev_app, release_app in cases:
            with self.subTest(dev=str(dev_app), release=str(release_app)):
                env = {
                    **self.environment,
                    "OMNIWM_DEV_INSTALL_DIR": str(dev_app.parent),
                    "OMNIWM_DEV_APP_NAME": dev_app.name.removesuffix(".app"),
                    "OMNIWM_RELEASE_APP": str(release_app),
                }
                result = subprocess.run(
                    ["/bin/bash", str(self.script), "install"],
                    env=env,
                    text=True,
                    capture_output=True,
                    check=False,
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("must not overlap", result.stderr)
        self.assertTrue(release_link_inside_dev.is_symlink())
        self.assertTrue(dev_link_inside_release.is_symlink())
        self.assertTrue(broken_dev_link.is_symlink())

    def test_unicode_nfc_nfd_nonexistent_overlap_on_case_insensitive_fs(self):
        probe_nfc = self.root / unicodedata.normalize("NFC", "CaféProbe")
        probe_nfc.mkdir()
        probe_nfd = self.root / unicodedata.normalize("NFD", "CaféProbe")
        is_norm_insensitive = probe_nfd.exists() and os.path.samefile(
            probe_nfc, probe_nfd
        )
        if not is_norm_insensitive:
            self.skipTest("filesystem is normalization-sensitive")

        dev_app = self.root / unicodedata.normalize("NFC", "CaféDir") / "OmniWM.app"
        release_app = self.root / unicodedata.normalize("NFD", "cafédir") / "omniwm.app"
        env = {
            **self.environment,
            "OMNIWM_DEV_INSTALL_DIR": str(dev_app.parent),
            "OMNIWM_DEV_APP_NAME": dev_app.name.removesuffix(".app"),
            "OMNIWM_RELEASE_APP": str(release_app),
        }
        result = subprocess.run(
            ["/bin/bash", str(self.script), "install"],
            env=env,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("must not overlap", result.stderr)

    def test_intermediate_symlink_inside_dev_app_is_rejected(self):
        external_dir = self.root / "ExternalReleaseDir"
        external_dir.mkdir(parents=True)

        dev_app = self.root / "IntermediateCase" / "OmniWM Dev.app"
        dev_app.mkdir(parents=True)
        sub_link = dev_app / "SubLink"
        sub_link.symlink_to(external_dir)

        release_app = sub_link / "OmniWM.app"
        env = {
            **self.environment,
            "OMNIWM_DEV_INSTALL_DIR": str(dev_app.parent),
            "OMNIWM_DEV_APP_NAME": dev_app.name.removesuffix(".app"),
            "OMNIWM_RELEASE_APP": str(release_app),
        }
        result = subprocess.run(
            ["/bin/bash", str(self.script), "install"],
            env=env,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("must not overlap", result.stderr)
        self.assertTrue(sub_link.is_symlink())

    def test_staging_path_overlap_is_rejected_before_rm(self):
        dist_dir = self.root / "dist"
        dist_dir.mkdir(parents=True)
        existing_staged = dist_dir / "OmniWM Dev.app"
        existing_staged.mkdir()
        sentinel = existing_staged / "keep"
        sentinel.write_text("staged")

        dist_link = self.root / "dist-link"
        dist_link.symlink_to(dist_dir)

        cases = [
            (dist_dir, "OmniWM Dev"),
            (dist_link, "OmniWM Dev"),
            (existing_staged, "OmniWM Dev"),
        ]
        for install_dir, app_name in cases:
            with self.subTest(install_dir=str(install_dir), app_name=app_name):
                env = {
                    **self.environment,
                    "OMNIWM_DEV_INSTALL_DIR": str(install_dir),
                    "OMNIWM_DEV_APP_NAME": app_name,
                }
                result = subprocess.run(
                    ["/bin/bash", str(self.script), "install"],
                    env=env,
                    text=True,
                    capture_output=True,
                    check=False,
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("must not overlap", result.stderr)
                self.assertEqual(sentinel.read_text(), "staged")
