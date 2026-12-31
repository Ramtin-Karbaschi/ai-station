#!/usr/bin/env python3
"""Optional, isolated VS Code + Continue client for an AI Station CPU install."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import platform
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.request


MODEL_ALIAS = "ai-station-chat"
EXTENSION_ID = "Continue.continue"
EXTENSION_VERSION = "2.1.0"
DEFAULT_API_PORT = 4000
VSCODE_VERSION = "1.151.1"
VSCODE_SHA256 = "c1deb877948ed2fc6245ed022871e965c75111387ca7a379006008d5386e8255"
VSCODE_URL = f"https://update.code.visualstudio.com/{VSCODE_VERSION}/linux-x64/stable"
VSCODE_LINUX_SETUP_URL = "https://code.visualstudio.com/docs/setup/linux"
SYSTEM_CODE = Path("/usr/share/code/bin/code")


def system_code_path() -> Path | None:
    if SYSTEM_CODE.is_file():
        return SYSTEM_CODE
    code = shutil.which("code")
    return Path(code) if code else None


def run(args: list[str], *, capture: bool = False, env: dict[str, str] | None = None) -> str:
    result = subprocess.run(
        args,
        check=True,
        text=True,
        stdout=subprocess.PIPE if capture else None,
        env=dict(os.environ, DEBIAN_FRONTEND="noninteractive", **(env or {})),
    )
    return result.stdout or ""


def paths(prefix: Path) -> dict[str, Path]:
    scoped = prefix / "vscode-home" / ".continue"
    return {
        "continue": scoped,
        "config": scoped / "config.yaml",
        "home": prefix / "vscode-home",
        "user_data": prefix / "vscode-data",
        "extensions": prefix / "vscode-extensions",
        "vscode": prefix / "vscode" / "VSCode-linux-x64",
        "archive": prefix / "vscode" / f"code-{VSCODE_VERSION}.tar.gz",
    }


def station_config(prefix: Path) -> tuple[dict, dict, int]:
    settings_path = prefix / "settings.json"
    credentials_path = prefix / "credentials.json"
    if not settings_path.is_file():
        raise ValueError(f"No AI Station installation at {prefix}. Run AI Station Setup first.")
    if not credentials_path.is_file():
        raise ValueError(f"Missing gateway credentials at {credentials_path}.")
    settings = json.loads(settings_path.read_text(encoding="utf-8"))
    credentials = json.loads(credentials_path.read_text(encoding="utf-8"))
    key = credentials.get("key")
    if not isinstance(key, str) or not key:
        raise ValueError("Gateway credentials do not contain a key.")
    port = int(settings.get("ports", {}).get("api", DEFAULT_API_PORT))
    if not 1024 <= port <= 65535:
        raise ValueError("AI Station API port is invalid.")
    return settings, credentials, port


def yaml_config(*, api_port: int, api_key: str) -> str:
    # Continue documents apiBase for OpenAI-compatible providers. Keep this
    # generated file simple and local so it works without a YAML dependency.
    return (
        "name: AI Station\n"
        "version: 0.0.1\n"
        "schema: v1\n\n"
        "models:\n"
        f"  - name: {MODEL_ALIAS}\n"
        "    provider: openai\n"
        f"    model: {MODEL_ALIAS}\n"
        f"    apiBase: http://127.0.0.1:{api_port}/v1\n"
        f"    apiKey: {json.dumps(api_key)}\n"
        "    roles:\n"
        "      - chat\n"
        "      - edit\n"
        "      - apply\n"
    )


def secure_write(path: Path, contents: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent, delete=False) as handle:
        handle.write(contents)
        temporary = Path(handle.name)
    temporary.replace(path)


def configure(prefix: Path) -> dict[str, str | int]:
    settings, credentials, api_port = station_config(prefix)
    # The gateway secret is sensitive even if an older installer created it
    # with a permissive mode. Tighten only this installation-scoped file.
    (prefix / "credentials.json").chmod(0o600)
    target = paths(prefix)
    secure_write(target["config"], yaml_config(api_port=api_port, api_key=credentials["key"]))
    return {"config": str(target["config"]), "api_port": api_port, "model": settings.get("model", MODEL_ALIAS)}


def extension_spec() -> str:
    return f"{EXTENSION_ID}@{EXTENSION_VERSION}"


def vscode_path(prefix: Path) -> Path:
    return paths(prefix)["vscode"] / "bin" / "code"


def digest(path: Path) -> str:
    with path.open("rb") as handle:
        return hashlib.file_digest(handle, "sha256").hexdigest()


def install_vscode_binary(prefix: Path) -> Path:
    if platform.machine() != "x86_64":
        raise ValueError("This VS Code package requires an x86-64 Linux host.")
    target = paths(prefix)
    executable = vscode_path(prefix)
    product = target["vscode"] / "resources" / "app" / "package.json"
    if executable.is_file() and product.is_file():
        try:
            if json.loads(product.read_text(encoding="utf-8")).get("version") == VSCODE_VERSION:
                return executable
        except (OSError, json.JSONDecodeError):
            pass
    target["archive"].parent.mkdir(parents=True, exist_ok=True)
    if not target["archive"].is_file() or digest(target["archive"]) != VSCODE_SHA256:
        temporary = target["archive"].with_suffix(".part")
        with urllib.request.urlopen(VSCODE_URL, timeout=60) as response, temporary.open("wb") as output:
            shutil.copyfileobj(response, output)
        if digest(temporary) != VSCODE_SHA256:
            temporary.unlink(missing_ok=True)
            raise ValueError("VS Code archive SHA-256 failed verification.")
        temporary.replace(target["archive"])
    with tempfile.TemporaryDirectory(dir=target["archive"].parent) as directory:
        extracted = Path(directory)
        with tarfile.open(target["archive"], "r:gz") as archive:
            archive.extractall(extracted, filter="data")
        unpacked = extracted / "VSCode-linux-x64"
        if not (unpacked / "bin" / "code").is_file() or not (unpacked / "code").is_file():
            raise ValueError("VS Code archive did not contain the expected Linux x64 build.")
        if target["vscode"].exists():
            target["vscode"].rename(extracted / "previous")
        try:
            unpacked.rename(target["vscode"])
        except OSError:
            if (extracted / "previous").exists():
                (extracted / "previous").rename(target["vscode"])
            raise
    return executable


def client_env(prefix: Path) -> dict[str, str]:
    target = paths(prefix)
    target["home"].mkdir(parents=True, exist_ok=True)
    return {"HOME": str(target["home"]), "CONTINUE_GLOBAL_DIR": str(target["continue"])}


def install(prefix: Path, *, install_vscode: bool) -> dict[str, str | int]:
    target = paths(prefix)
    target["continue"].mkdir(parents=True, exist_ok=True)
    result = configure(prefix)
    system_code = system_code_path()
    code = system_code or vscode_path(prefix)
    if install_vscode and system_code is None:
        code = install_vscode_binary(prefix)
    if not code.is_file():
        raise ValueError("VS Code is not installed in this prefix. Re-run with --install-vscode.")
    target["extensions"].mkdir(parents=True, exist_ok=True)
    run([str(code), "--extensions-dir", str(target["extensions"]), "--user-data-dir", str(target["user_data"]), "--install-extension", extension_spec(), "--force"], env=client_env(prefix))
    package_json = code.resolve().parent.parent / "resources" / "app" / "package.json"
    version = json.loads(package_json.read_text(encoding="utf-8"))["version"] if package_json.is_file() else VSCODE_VERSION
    return {**result, "extension": extension_spec(), "vscode": version,
            "user_data": str(target["user_data"]), "extensions": str(target["extensions"])}


def launch(prefix: Path, *, folder: Path | None) -> None:
    target = paths(prefix)
    if not (os.environ.get("DISPLAY") or os.environ.get("WAYLAND_DISPLAY")):
        raise ValueError("Launch VS Code from a Linux desktop session.")
    configure(prefix)
    code = system_code_path() or vscode_path(prefix)
    if not code.is_file():
        raise ValueError("VS Code is not installed in this prefix. Run install --install-vscode first.")
    target["user_data"].mkdir(parents=True, exist_ok=True)
    target["extensions"].mkdir(parents=True, exist_ok=True)
    command = [str(code), "--user-data-dir", str(target["user_data"]),
               "--extensions-dir", str(target["extensions"]), "--new-window"]
    if folder is not None:
        workspace = folder.expanduser().resolve(strict=True)
        if not workspace.is_dir() or workspace == prefix or workspace in prefix.parents:
            raise ValueError("Select a workspace folder that does not contain the AI Station installation.")
        command.append(str(workspace))
    log_dir = prefix / "desktop" / "logs"
    log_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
    log = log_dir / "vscode-continue.log"
    # The Electron binary starts the UI. The bin/code shim is for the extension CLI.
    actual_binary = code.resolve().parent.parent / "code"
    if actual_binary.is_file():
        command[0] = str(actual_binary)
    with log.open("ab") as output:
        log.chmod(0o600)
        process = subprocess.Popen(command, env=dict(os.environ, **client_env(prefix)),
                                   stdin=subprocess.DEVNULL, stdout=output,
                                   stderr=subprocess.STDOUT, start_new_session=True)
    try:
        if process.wait(timeout=8):
            raise ValueError(f"VS Code failed to start. See {log}. Linux system setup: {VSCODE_LINUX_SETUP_URL}")
    except subprocess.TimeoutExpired:
        pass


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("plan", "configure", "install", "launch"))
    parser.add_argument("--prefix", type=Path, required=True, help="AI Station CPU installation directory")
    parser.add_argument("--install-vscode", action="store_true", help="Download and verify the official VS Code Linux x64 build")
    parser.add_argument("--folder", type=Path, help="Optional workspace folder")
    args = parser.parse_args(argv)
    prefix = args.prefix.expanduser().resolve()
    try:
        if args.action == "plan":
            settings, _, port = station_config(prefix)
            print(json.dumps({"prefix": str(prefix), "model": settings.get("model", MODEL_ALIAS), "api_port": port,
                              "extension": extension_spec(), "scoped": {k: str(v) for k, v in paths(prefix).items()}}, indent=2))
        elif args.action == "configure":
            print(json.dumps(configure(prefix), indent=2))
        elif args.action == "install":
            print(json.dumps(install(prefix, install_vscode=args.install_vscode), indent=2))
        else:
            launch(prefix, folder=args.folder)
    except (OSError, ValueError, json.JSONDecodeError, subprocess.CalledProcessError) as error:
        print(f"AI Station Continue: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
