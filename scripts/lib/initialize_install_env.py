#!/usr/bin/env python3
"""Initialize required install-time environment values without overwriting choices."""

from __future__ import annotations

import argparse
import os
import secrets
from pathlib import Path
from urllib.parse import quote_plus


GENERATED_REQUIRED_SECRETS = frozenset(
    {
        "POSTGRES_PASSWORD",
        "LITELLM_MASTER_KEY",
        "LITELLM_SALT_KEY",
        "WEBUI_SECRET_KEY",
        "UI_PASSWORD",
        "SEARXNG_SECRET",
    }
)
DATABASE_URL_KEYS = frozenset(
    {"LITELLM_DATABASE_URL", "OPENWEBUI_DATABASE_URL", "PGVECTOR_DB_URL"}
)
COMPOSE_SECRET_FILES = {
    "postgres_password.txt": "POSTGRES_PASSWORD",
    "webui_secret_key.txt": "WEBUI_SECRET_KEY",
}


def initialize_env(path: Path, compose_file: str) -> None:
    lines = path.read_text(encoding="utf-8").splitlines()
    values: dict[str, str] = {}
    for line in lines:
        stripped = line.strip()
        if not stripped or stripped.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        values[key.strip()] = value.strip().strip("\"'")

    effective_values = dict(values)
    for key in GENERATED_REQUIRED_SECRETS:
        if not effective_values.get(key):
            prefix = "sk-" if key in {"LITELLM_MASTER_KEY", "LITELLM_SALT_KEY"} else ""
            effective_values[key] = prefix + secrets.token_urlsafe(36)

    postgres_user = effective_values.get("POSTGRES_USER") or "openwebui"
    postgres_password = effective_values["POSTGRES_PASSWORD"]
    postgres_db = effective_values.get("POSTGRES_DB") or "openwebui"
    encoded_password = quote_plus(postgres_password)
    database_urls = {
        "LITELLM_DATABASE_URL": f"postgresql://{postgres_user}:{encoded_password}@postgres:5432/litellm",
        "OPENWEBUI_DATABASE_URL": f"postgresql://{postgres_user}:{encoded_password}@postgres:5432/{postgres_db}",
        "PGVECTOR_DB_URL": f"postgresql://{postgres_user}:{encoded_password}@postgres:5432/{postgres_db}",
    }

    updated: list[str] = []
    compose_written = False
    seen_keys: set[str] = set()
    for line in lines:
        stripped = line.strip()
        if not stripped or stripped.startswith("#") or "=" not in line:
            updated.append(line)
            continue

        key, value = line.split("=", 1)
        key = key.strip()
        value = value.strip()
        seen_keys.add(key)

        if key == "COMPOSE_FILE":
            if not compose_written:
                updated.append(f"COMPOSE_FILE={compose_file}")
                compose_written = True
            continue

        if key in GENERATED_REQUIRED_SECRETS and not value.strip("\"'"):
            value = effective_values[key]

        if key in DATABASE_URL_KEYS and not value.strip("\"'"):
            value = database_urls[key]

        updated.append(f"{key}={value}")

    if not compose_written:
        updated.extend(("", f"COMPOSE_FILE={compose_file}"))
    for key in sorted(GENERATED_REQUIRED_SECRETS - seen_keys):
        updated.append(f"{key}={effective_values[key]}")
    for key in sorted(DATABASE_URL_KEYS - seen_keys):
        updated.append(f"{key}={database_urls[key]}")

    path.write_text("\n".join(updated).rstrip() + "\n", encoding="utf-8")

    secret_dir = path.parent / "secrets"
    secret_dir.mkdir(mode=0o700, exist_ok=True)
    for filename, key in COMPOSE_SECRET_FILES.items():
        secret_path = secret_dir / filename
        try:
            descriptor = os.open(secret_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        except FileExistsError:
            if not secret_path.is_file():
                raise ValueError(f"Compose secret path is not a file: {filename}") from None
            continue
        with os.fdopen(descriptor, "w", encoding="utf-8") as handle:
            handle.write(effective_values[key] + "\n")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--env-file", required=True, type=Path)
    parser.add_argument("--compose-file", required=True)
    args = parser.parse_args()
    initialize_env(args.env_file, args.compose_file)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
