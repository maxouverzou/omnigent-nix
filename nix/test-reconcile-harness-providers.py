import json
import os
import pathlib
import subprocess
import tempfile
import unittest

import yaml

SCRIPT = pathlib.Path(__file__).with_name("reconcile-harness-providers.py")


class ReconciliationTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.home = pathlib.Path(self.tmp.name)
        self.config_home = self.home / "config"
        self.config = self.config_home / "config.yaml"
        self.state = self.config_home / ".nix-managed-harness-providers.json"

    def run_reconcile(self, enabled="[]", **extra):
        env = os.environ | {"HOME": str(self.home), "OMNIGENT_CONFIG_HOME": str(self.config_home), "OMNIGENT_ENABLED_HARNESSES": enabled} | extra
        return subprocess.run(["python", str(SCRIPT)], env=env, text=True, capture_output=True)

    def test_first_run_repeat_and_file_modes(self):
        self.assertEqual(self.run_reconcile('["pi","codex","claude"]').returncode, 0)
        initial = self.config.read_text()
        self.assertEqual(yaml.safe_load(initial)["providers"], {
            "claude-subscription": {"kind": "subscription", "cli": "claude", "default": True},
            "codex-subscription": {"kind": "subscription", "cli": "codex", "default": True},
            "pi-subscription": {"kind": "subscription", "cli": "pi", "default": "pi"},
        })
        self.assertEqual(self.run_reconcile('["pi","codex","claude"]').returncode, 0)
        self.assertEqual(self.config.read_text(), initial)
        self.assertEqual(self.config.stat().st_mode & 0o777, 0o600)
        self.assertEqual(self.state.stat().st_mode & 0o777, 0o600)

    def test_preserves_unrelated_config_and_env_override(self):
        self.config_home.mkdir(parents=True)
        self.config.write_text("theme: dark\nproviders:\n  local:\n    endpoint: http://localhost\n")
        self.assertEqual(self.run_reconcile('["pi"]').returncode, 0)
        text = self.config.read_text()
        self.assertIn("theme: dark", text)
        self.assertIn("local:", text)
        self.assertTrue(self.state.exists())

    def test_overwrite_drift_disable_and_all_disabled(self):
        self.assertEqual(self.run_reconcile('["codex"]').returncode, 0)
        self.config.write_text("providers:\n  codex-subscription:\n    endpoint: drift\n")
        self.assertEqual(self.run_reconcile('["codex"]').returncode, 0)
        self.assertIn("cli: codex", self.config.read_text())
        self.assertEqual(self.run_reconcile("[]").returncode, 0)
        self.assertNotIn("codex-subscription", self.config.read_text())

    def test_competing_defaults_and_partial_overlap(self):
        self.config_home.mkdir(parents=True)
        self.config.write_text("providers:\n  other:\n    default: [anthropic, google, openai]\n")
        self.assertEqual(self.run_reconcile('["claude","codex"]').returncode, 0)
        text = self.config.read_text()
        self.assertIn("default: google", text)
        self.assertIn("claude-subscription:", text)
        self.assertIn("codex-subscription:", text)

    def test_true_defaults_use_provider_kind_not_name(self):
        cases = [
            ({"kind": "key", "anthropic": {}, "openai": {}, "gemini": {}, "default": True}, "claude", ["gemini", "openai"]),
            ({"kind": "gateway", "anthropic": {}, "openai": {}, "gemini": {}, "default": "true"}, "claude", "openai"),
            ({"kind": "local", "anthropic": {}, "gemini": {}, "default": True}, "claude", None),
            ({"kind": "subscription", "cli": "claude", "default": True}, "claude", None),
            ({"kind": "cli-config", "cli": "codex", "model_provider": "custom", "default": True}, "codex", None),
            ({"kind": "databricks", "profile": "custom", "default": True}, "claude", "openai"),
            ({"kind": "databricks", "profile": "custom", "native_gemini": True, "default": True}, "claude", True),
            ({"kind": "subscription", "cli": "pi", "default": True}, "pi", True),
        ]
        self.config_home.mkdir(parents=True)
        for entry, harness, expected in cases:
            with self.subTest(entry=entry, harness=harness):
                # This reserved-looking name is NOT managed while only another
                # harness is enabled. Its actual kind, not its name, must win.
                name = "codex-subscription" if harness == "claude" else "custom"
                self.config.write_text(yaml.safe_dump({"providers": {name: entry}}))
                self.state.unlink(missing_ok=True)
                result = self.run_reconcile(json.dumps([harness]))
                self.assertEqual(result.returncode, 0, result.stderr)
                provider = yaml.safe_load(self.config.read_text())["providers"][name]
                self.assertEqual(provider.get("default"), expected)
                self.assertEqual({k: v for k, v in provider.items() if k != "default"}, {k: v for k, v in entry.items() if k != "default"})

    def test_disabling_does_not_restore_old_defaults(self):
        self.config_home.mkdir(parents=True)
        self.config.write_text(yaml.safe_dump({"providers": {"custom": {"kind": "key", "anthropic": {}, "openai": {}, "default": True}}}))
        for enabled in ('["claude"]', '[]'):
            result = self.run_reconcile(enabled)
            self.assertEqual(result.returncode, 0, result.stderr)
        providers = yaml.safe_load(self.config.read_text())["providers"]
        self.assertEqual(providers["custom"]["default"], "openai")
        self.assertNotIn("claude-subscription", providers)

    def test_non_mapping_yaml_does_not_clobber(self):
        self.config_home.mkdir(parents=True)
        for raw in ("false\\n", "0\\n", "[]\\n", "providers: []\\n"):
            with self.subTest(raw=raw):
                self.config.write_text(raw)
                result = self.run_reconcile('["pi"]')
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(self.config.read_text(), raw)
                self.assertFalse(self.state.exists())

    def test_malformed_yaml_does_not_clobber(self):
        self.config_home.mkdir(parents=True)
        malformed = "providers: [\n"
        self.config.write_text(malformed)
        result = self.run_reconcile('["pi"]')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.config.read_text(), malformed)
        self.assertFalse(self.state.exists())

    def test_no_harness_keeps_absent_config_absent(self):
        self.assertEqual(self.run_reconcile("[]").returncode, 0)
        self.assertFalse(self.config.exists())


if __name__ == "__main__":
    unittest.main()
