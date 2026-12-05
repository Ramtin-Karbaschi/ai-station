from __future__ import annotations

import subprocess
import stat
import sys
import tempfile
import unittest
from pathlib import Path
from urllib.parse import quote_plus


ROOT = Path(__file__).resolve().parents[1]
INITIALIZER = ROOT / "scripts/lib/initialize_install_env.py"


class InstallEnvInitializationTests(unittest.TestCase):
    def test_required_litellm_values_and_database_urls_are_initialized_offline(self) -> None:
        with tempfile.TemporaryDirectory() as temp_dir:
            env_path = Path(temp_dir) / ".env"
            env_path.write_text(
                "COMPOSE_FILE=old.yml\n"
                "POSTGRES_USER=ai\n"
                "POSTGRES_PASSWORD=\n"
                "POSTGRES_DB=ai_station\n"
                "LITELLM_MASTER_KEY=\n"
                "LITELLM_SALT_KEY=\n"
                "LITELLM_DATABASE_URL=\n"
                "OPENWEBUI_DATABASE_URL=\n"
                "PGVECTOR_DB_URL=\n"
                "WEBUI_SECRET_KEY=existing-webui-secret\n"
                "UI_PASSWORD=existing-ui-password\n"
                "OAUTH_CLIENT_SECRET=\n"
                "N8N_ENCRYPTION_KEY=\n"
                "N8N_SANDBOX_SERVICE_API_KEY=\n",
                encoding="utf-8",
            )

            result = subprocess.run(
                [
                    sys.executable,
                    str(INITIALIZER),
                    "--env-file",
                    str(env_path),
                    "--compose-file",
                    "compose.yml:compose.models.yml",
                ],
                check=False,
                capture_output=True,
                text=True,
            )

            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout, "")
            values = {}
            for line in env_path.read_text(encoding="utf-8").splitlines():
                if line and not line.startswith("#") and "=" in line:
                    key, value = line.split("=", 1)
                    values[key] = value

            for key in (
                "POSTGRES_PASSWORD",
                "LITELLM_MASTER_KEY",
                "LITELLM_SALT_KEY",
            ):
                self.assertTrue(values[key])
            self.assertTrue(values["LITELLM_MASTER_KEY"].startswith("sk-"))
            self.assertTrue(values["LITELLM_SALT_KEY"].startswith("sk-"))
            for filename, key in (
                ("postgres_password.txt", "POSTGRES_PASSWORD"),
                ("webui_secret_key.txt", "WEBUI_SECRET_KEY"),
            ):
                secret_path = env_path.parent / "secrets" / filename
                self.assertEqual(secret_path.read_text(encoding="utf-8").strip(), values[key])
                self.assertEqual(stat.S_IMODE(secret_path.stat().st_mode), 0o600)
            self.assertEqual(values["WEBUI_SECRET_KEY"], "existing-webui-secret")
            self.assertEqual(values["UI_PASSWORD"], "existing-ui-password")
            encoded = quote_plus(values["POSTGRES_PASSWORD"])
            self.assertEqual(
                values["LITELLM_DATABASE_URL"],
                f"postgresql://ai:{encoded}@postgres:5432/litellm",
            )
            for key in ("OPENWEBUI_DATABASE_URL", "PGVECTOR_DB_URL"):
                self.assertEqual(
                    values[key],
                    f"postgresql://ai:{encoded}@postgres:5432/ai_station",
                )
            self.assertEqual(values["OAUTH_CLIENT_SECRET"], "")
            self.assertEqual(values["N8N_ENCRYPTION_KEY"], "")
            self.assertEqual(values["N8N_SANDBOX_SERVICE_API_KEY"], "")
            self.assertEqual(
                values["COMPOSE_FILE"], "compose.yml:compose.models.yml"
            )

    def test_nonblank_database_urls_and_litellm_keys_are_preserved(self) -> None:
        with tempfile.TemporaryDirectory() as temp_dir:
            env_path = Path(temp_dir) / ".env"
            secret_dir = env_path.parent / "secrets"
            secret_dir.mkdir()
            existing_file = secret_dir / "postgres_password.txt"
            existing_file.write_text("existing-mounted-file\n", encoding="utf-8")
            env_path.write_text(
                "POSTGRES_USER=ai\nPOSTGRES_PASSWORD=chosen-password\n"
                "POSTGRES_DB=ai_station\nLITELLM_MASTER_KEY=chosen-master\n"
                "LITELLM_SALT_KEY=chosen-salt\n"
                "LITELLM_DATABASE_URL=postgresql://custom/litellm\n"
                "OPENWEBUI_DATABASE_URL=postgresql://custom/webui\n"
                "PGVECTOR_DB_URL=postgresql://custom/vector\n",
                encoding="utf-8",
            )
            result = subprocess.run(
                [
                    sys.executable,
                    str(INITIALIZER),
                    "--env-file",
                    str(env_path),
                    "--compose-file",
                    "compose.yml",
                ],
                check=False,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(existing_file.read_text(encoding="utf-8"), "existing-mounted-file\n")
            text = env_path.read_text(encoding="utf-8")
            for expected in (
                "LITELLM_MASTER_KEY=chosen-master",
                "LITELLM_SALT_KEY=chosen-salt",
                "LITELLM_DATABASE_URL=postgresql://custom/litellm",
                "OPENWEBUI_DATABASE_URL=postgresql://custom/webui",
                "PGVECTOR_DB_URL=postgresql://custom/vector",
            ):
                self.assertIn(expected, text)


if __name__ == "__main__":
    unittest.main()
