from __future__ import annotations

import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


@unittest.skipUnless(os.name == "posix", "WSL bridge requires POSIX")
class VSCodeBridgeTests(unittest.TestCase):
    def test_resolves_current_version_and_preserves_arguments(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            windows = directory / "VS Code"
            (windows / "bin").mkdir(parents=True)
            launcher = windows / "bin/code"
            init = directory / "init"
            init.write_text('#!/bin/sh\nprintf "%s\\n" "$@"\n')
            init.chmod(0o755)
            converter = directory / "wslpath"
            converter.write_text('#!/bin/sh\nprintf "%s\\n" "$2"\n')
            converter.chmod(0o755)
            env = {**os.environ, "AI_STATION_WINDOWS_CODE": str(launcher),
                   "AI_STATION_WSL_INIT": str(init),
                   "PATH": str(directory) + os.pathsep + os.environ["PATH"]}
            for version in ("old123", "new456"):
                launcher.write_text(f'VERSIONFOLDER="{version}"\n')
                cli = windows / version / "resources/app/out/cli.js"
                cli.parent.mkdir(parents=True)
                cli.touch()
                result = subprocess.run(
                    ["sh", str(ROOT / "scripts/lib/vscode-bridge.sh"), "--version", "a path"],
                    env=env, capture_output=True, text=True, check=True,
                )
                self.assertEqual(result.stdout.splitlines(),
                                 [str(windows / "Code.exe"), str(windows / "Code.exe"),
                                  str(cli), "--version", "a path"])
            for version in (".", "..", "../../outside"):
                with self.subTest(version=version):
                    launcher.write_text(f'VERSIONFOLDER="{version}"\n')
                    result = subprocess.run(["sh", str(ROOT / "scripts/lib/vscode-bridge.sh")],
                                            env=env, capture_output=True, text=True)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("invalid", result.stderr)
            launcher.write_text('VERSIONFOLDER="missing"\n')
            result = subprocess.run(["sh", str(ROOT / "scripts/lib/vscode-bridge.sh")],
                                    env=env, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("missing", result.stderr)
