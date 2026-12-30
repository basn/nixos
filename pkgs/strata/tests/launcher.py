#!/usr/bin/env python3
"""Offline tests. Put the pinned upstream terminal/ on PYTHONPATH."""

import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import launch
from serve import server
from strata_control import drafting, offline, qwen4_family, transfer


MANIFEST = json.loads(launch.MANIFEST_FILE.read_text())


class LauncherTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.engine = self.root / "strata"
        self.engine.write_bytes(b"\0".join((
            drafting._MARK_FILE, drafting._MARK_QWEN4_GEOM,
            drafting._MARK_DRAFT_TAP, drafting._MARK_SELQ4,
        )))
        self.engine.chmod(0o700)
        self.cache = self.root / "cache"
        self.cache.mkdir()
        self.config = {
            "engine": str(self.engine),
            "stateDir": str(self.root / "state"),
            "cacheDir": str(self.cache),
            "host": "100.86.31.113",
            "port": 8080,
            "model": "compact",
            "context": 32768,
            "parallel": 1,
            "draft": "mtp",
        }

    def write_config(self):
        path = self.root / "config.json"
        path.write_text(json.dumps(self.config))
        return path

    def test_strict_config(self):
        self.assertEqual(launch.load_config(self.write_config()), self.config)
        for key, invalid in (("engine", "strata"), ("model", "balanced"), ("context", True),
                             ("context", 524288), ("parallel", 2), ("draft", "auto"),
                             ("port", False), ("host", "example.net"), ("cacheDir", "/nix/store/cache")):
            with self.subTest(key=key), patch.dict(self.config, {key: invalid}), self.assertRaises(ValueError):
                launch.load_config(self.write_config())

    def test_pins_match_upstream(self):
        self.assertEqual(MANIFEST["compact"][launch.MODEL], list(qwen4_family.FILES_V2[launch.MODEL]))
        self.assertEqual(MANIFEST["compact"][launch.PLE], list(qwen4_family.FILES[launch.PLE]))
        for name, pin in qwen4_family.TOKENIZER_FILES.items():
            self.assertEqual(MANIFEST["compact"][f"tokenizer/{name}"], list(pin))
        self.assertEqual(MANIFEST["mtp"][launch.MTP], list(qwen4_family.FILES["Qwen4-35B-A3B-MTP.strata"]))
        self.assertEqual(MANIFEST["dflash2Revision"], drafting.QWEN4_REVISION)
        self.assertEqual(MANIFEST["dflash2"], {name: [size, sha] for name, size, sha in drafting.QWEN4_FILES})
        self.assertEqual(launch.file_pin(drafting.shipped_vocab("cjk")), MANIFEST["draftVocab"])

    def test_publish_rejects_failed_and_changed_outputs(self):
        destination = self.cache / "prepared"
        with self.assertRaises(FileNotFoundError):
            launch.publish_prepared(destination, ("dense.bin",), lambda stage: None)
        self.assertEqual(list(self.cache.iterdir()), [])
        launch.publish_prepared(destination, ("dense.bin",), lambda stage: (stage / "dense.bin").write_bytes(b"012"))
        launch.verify_prepared(destination, ("dense.bin",))
        launch.publish_prepared(destination, ("dense.bin",), self.fail)
        (destination / "dense.bin").write_bytes(b"321")
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            launch.verify_prepared(destination, ("dense.bin",))

    def test_download_is_pinned_resumable_and_atomic(self):
        target = self.cache / "tokenizer" / "tokenizer.json"
        partial = target.with_name("tokenizer.json.part")
        target.parent.mkdir()
        target.write_bytes(b"old")
        partial.write_bytes(b"n")
        pin = [3, hashlib.sha256(b"new").hexdigest()]

        def finish(url, where, *, size, sha256, **kwargs):
            self.assertEqual(url, "https://huggingface.co/org/repo/resolve/pin/tokenizer/tokenizer.json")
            self.assertEqual([size, sha256], pin)
            self.assertEqual(where, partial)
            self.assertEqual(partial.read_bytes(), b"n")
            self.assertEqual(target.read_bytes(), b"old")
            where.write_bytes(b"new")

        with patch.object(transfer, "download", side_effect=finish) as download:
            launch.fetch(target, pin, "org/repo", "pin", "tokenizer/tokenizer.json")
            self.assertEqual(target.read_bytes(), b"new")
            self.assertFalse(partial.exists())
            launch.fetch(target, pin, "org/repo", "pin", "tokenizer/tokenizer.json")
            download.assert_called_once()

    def test_missing_model_fails_before_network_or_gpu(self):
        config_path = self.write_config()
        with patch.dict(os.environ), patch.object(transfer, "download", side_effect=self.fail), \
             patch.object(launch, "probe_engine", side_effect=self.fail), \
             patch.object(launch, "gpu_for", side_effect=self.fail), \
             patch("sys.stderr") as stderr:
            self.assertEqual(launch.main([str(config_path)]), 1)
            self.assertIn("--prepare", stderr.write.call_args_list[0].args[0])

    def test_preparation_does_not_probe_engine_or_start_server(self):
        config_path = self.write_config()
        with patch.dict(os.environ), patch.object(launch, "prepare") as prepare, \
             patch.object(launch, "serve", side_effect=self.fail), \
             patch.object(launch, "probe_engine", side_effect=self.fail):
            self.assertEqual(launch.main([str(config_path), "--prepare"]), 0)
        self.assertEqual(prepare.call_args.args[0], self.config)

    def test_gpu_preflight_rejects_unsupported_cards_and_low_vram(self):
        for output in ("0, NVIDIA GeForce GTX 1660, 7.5, 8192, 8192",
                       "0, NVIDIA GeForce RTX 3080, 8.6, 10240, 10240",
                       "0, NVIDIA GeForce RTX 2080 Ti, 7.5, 11264, 4096"):
            with self.subTest(output=output), patch.object(subprocess, "run") as run:
                run.return_value.stdout = output
                with self.assertRaises(ValueError):
                    launch.gpu_for(self.config)
        with patch.object(subprocess, "run") as run:
            run.return_value.stdout = "0, NVIDIA GeForce RTX 2080 Ti, 7.5, 11264, 10000"
            self.assertEqual(launch.gpu_for(self.config), 11264)

    def test_upstream_run_config_and_engine_args(self):
        for draft in ("mtp", "dflash2"):
            with self.subTest(draft=draft), patch.dict(self.config, {"draft": draft}), \
                 patch.object(launch, "require_pin") as verify, \
                 patch.object(server, "drafting_vram_mib", return_value=11264), \
                 patch.object(drafting, "hardware_of_config", return_value=("cuda", ["sm_75"])):
                native = launch.native_config(self.config, MANIFEST, self.cache, 11264)
                config = server.parse_config_text(json.dumps(native), "run.json")
                self.assertEqual(offline.ensure_strictly_offline(config), [])
                self.assertEqual(config["arch"], qwen4_family.ARCH)
                self.assertEqual(config["parallel"], 1)
                self.assertIn(self.config["host"], server.host_names_for(config["host"],
                              ["bandit.netbird.basn.se"]))
                self.assertIn("bandit.netbird.basn.se", server.host_names_for(config["host"],
                              ["bandit.netbird.basn.se"]))
                argv = server.engine_args(config, str(self.engine), announce=False)
                for flag, value in (("--max-context", "32768"), ("--kv", "fp16"),
                                    ("--pcie-frac", "1"), ("--cpu-experts", "0")):
                    self.assertEqual(argv[argv.index(flag) + 1], value)
                self.assertIn("--deterministic", argv)
                self.assertNotIn("--batch", argv)
                self.assertEqual(argv.count("--spec"), 1)
                if draft == "mtp":
                    self.assertEqual(argv[argv.index("--mtp") + 1], str(self.cache / "mtp"))
                    self.assertNotIn("--draft", argv)
                else:
                    pack = self.cache / "dflash2" / launch.DFLASH_SMALL
                    verify.assert_called_with(pack, MANIFEST["dflash2Packs"][launch.DFLASH_SMALL])
                    self.assertEqual(argv[argv.index("--draft-model") + 1], str(pack))
                    self.assertEqual(argv[argv.index("--draft-fallback") + 1], "none")
                    self.assertEqual(argv[argv.index("--draft-tap") + 1], "block-input")
                    self.assertNotIn("--mtp", argv)

    def test_launch_execs_upstream_with_offline_guards(self):
        config_path = self.write_config()
        with patch.dict(os.environ), patch.object(launch, "verify_prepared"), \
             patch.object(launch, "require_pin"), patch.object(launch, "probe_engine"), \
             patch.object(launch, "gpu_for", return_value=11264), \
             patch.object(os, "chdir"), patch.object(os, "execv") as execv:
            self.assertEqual(launch.main([str(config_path)]), 0)
            self.assertEqual(os.environ["STRATA_NO_ACQUIRE"], "1")
            self.assertEqual(os.environ["HF_HUB_OFFLINE"], "1")
        exe, argv = execv.call_args.args
        self.assertEqual(exe, sys.executable)
        self.assertEqual(argv[2:6], ["-m", "serve.server", "--engine", "strata"])
        self.assertIn("--offline", argv)
        self.assertEqual(argv[argv.index("--port") + 1], "8080")


if __name__ == "__main__":
    unittest.main()
