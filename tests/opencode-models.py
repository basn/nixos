"""Offline model declaration checks; no Nix evaluation or provider requests."""

import json
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parent.parent
ASTRA = "gpt-6.3-astra"
SOL = "gpt-6.2-sol"


class ModelTests(unittest.TestCase):
    def test_opencode_roles_and_custom_models(self):
        config = json.loads((ROOT / "hjem/configs/opencode.json").read_text())
        self.assertEqual(config["default_agent"], "astra-orchestrator")
        self.assertEqual(config["agent"]["astra-orchestrator"]["model"], f"openai/{ASTRA}")
        self.assertEqual(config["agents"]["sol-coder"]["model"], f"openai/{SOL}")
        self.assertEqual(config["agents"]["hermes"]["model"], "hermes/hermes-agent")
        for model in (ASTRA, SOL):
            self.assertEqual(config["providers"]["openai"]["models"][model]["modelID"], model)
        self.assertEqual(config["model"], "openai/gpt-6.1-terra")
        self.assertEqual(config["small_model"], "openai/gpt-6-luna")

    def test_hermes_codex_routes(self):
        text = (ROOT / "machines/hermes/configuration.nix").read_text()
        self.assertRegex(
            text,
            rf'model = \{{\s*provider = "openai-codex";\s*default = "{ASTRA}";\s*\}};',
        )
        self.assertRegex(
            text,
            rf'fallback_providers = \[\s*\{{\s*provider = "openai-codex";'
            rf'\s*model = "{SOL}";\s*\}}\s*\];',
        )

    def test_no_stale_astra_sol_declarations(self):
        for path in (
            "README.md",
            "hjem/configs/opencode.json",
            "machines/hermes/README.md",
            "machines/hermes/configuration.nix",
            "machines/hermes/test-team-plugin.py",
        ):
            with self.subTest(path=path):
                text = (ROOT / path).read_text()
                for model in ("gpt-6-astra", "gpt-6.2-astra", "gpt-6.1-sol"):
                    self.assertNotIn(model, text)


if __name__ == "__main__":
    unittest.main()
