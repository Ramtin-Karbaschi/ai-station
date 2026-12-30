#!/usr/bin/env python3
"""Install and configure pinned Linux desktop clients within an AI Station root."""

import hashlib
import json
import os
import platform
from pathlib import Path
import re
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile

PRODUCTS = {
    "berd": (
        "block/berd", "v0.6.5", "Berd_0.6.5_linux-x86_64.deb",
        "251fbeb28daed528be1a04079780ead56baf0f55e101a2842ef48ea9f339f10d",
        "usr/bin/Berd",
    ),
    "tether": (
        "open-webui/tether", "v0.2.3", "tether_amd64.deb",
        "1b653c3fe17f56d3296cc528c14a9776822901d1a1351650828248482acd5b08",
        "opt/Open WebUI Tether/tether",
    ),
}
PROVIDER_ID = "custom_ai_station_local"
MODEL_ALIAS = "ai-station-chat"
TETHER_ID = "b9e8d478-f981-43a6-ab59-6c38907f2e55"
SYSTEM_TETHER = Path("/opt") / "Open WebUI Tether" / "tether"


def apparmor_restricts_user_namespaces():
    policy = Path("/proc/sys/kernel/apparmor_restrict_unprivileged_userns")
    return policy.is_file() and policy.read_text(encoding="ascii").strip() == "1"


def tether_sandbox_help(root):
    archive = root / "desktop" / "downloads" / PRODUCTS["tether"][2]
    return ("The official system package configures Chromium and AppArmor. Install as administrator:\n"
            f"  sudo apt install {shlex.quote(str(archive))}\n"
            f"  {tether_permissions_command()}")


def tether_permissions_command():
    return f"sudo chmod -R go-w -- {shlex.quote(str(SYSTEM_TETHER.parent))}"


def system_tether_available():
    if not SYSTEM_TETHER.is_file():
        return False
    if SYSTEM_TETHER.parent.is_symlink() or SYSTEM_TETHER.is_symlink():
        raise ValueError(f"Tether's system directory must be installed by the package manager: {SYSTEM_TETHER.parent}")
    for directory, _, files in os.walk(SYSTEM_TETHER.parent):
        for path in (Path(directory), *(Path(directory) / file for file in files)):
            mode = path.lstat().st_mode
            if (stat.S_ISDIR(mode) or stat.S_ISREG(mode)) and mode & 0o022:
                raise ValueError(
                    "The Tether system package contains files writable by other users. "
                    f"Repair package permissions: {tether_permissions_command()}"
                )
    return True


def json_write(path, data):
    text = json.dumps(data, indent=2) + "\n"
    if path.is_file() and path.read_text(encoding="utf-8") == text:
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent, delete=False) as handle:
        handle.write(text)
        temporary = Path(handle.name)
    temporary.replace(path)


def settings_port(root, key, default):
    settings = json.loads((root / "settings.json").read_text(encoding="utf-8"))
    return settings.get("ports", {}).get(key, default)


def package_directory(root, product):
    return root / "desktop" / (product + "-" + PRODUCTS[product][1])


def matches_digest(path, expected):
    if not path.is_file():
        return False
    with path.open("rb") as handle:
        return hashlib.file_digest(handle, "sha256").hexdigest() == expected


def gateway_key(root):
    path = root / "credentials.json"
    if os.name == "posix" and stat.S_IMODE(path.stat().st_mode) & 0o077:
        raise ValueError("AI Station gateway credentials must be private.")
    key = json.loads(path.read_text(encoding="utf-8")).get("key")
    if not isinstance(key, str) or not re.fullmatch(r"sk-[A-Za-z0-9_-]+", key):
        raise ValueError("AI Station gateway credential is invalid.")
    return key


def supports_berd():
    # The pinned upstream Linux build contains AVX2 instructions.
    cpuinfo = Path("/proc/cpuinfo").read_text(encoding="ascii")
    return any(line.startswith("flags") and "avx2" in line.split() for line in cpuinfo.splitlines())


def unsupported_reason(product):
    if platform.machine() != "x86_64":
        return f"{product} requires an x86-64 Linux host."
    if product == "berd" and not supports_berd():
        return f"Berd {PRODUCTS[product][1]} for Linux requires AVX2. This CPU does not support AVX2."
    return None


def configure_berd(root, package):
    gateway_key(root)
    port = settings_port(root, "api", 4000)
    goose_root = root / "desktop" / "berd-goose"
    provider = {
        "name": PROVIDER_ID,
        "engine": "openai",
        "display_name": "AI Station Local",
        "description": "AI Station managed local gateway",
        "base_url": f"http://127.0.0.1:{port}/v1",
        "models": [{"name": MODEL_ALIAS, "context_limit": 2048}],
        "supports_streaming": True,
        "requires_auth": True,
        "auth": {
            "command": sys.executable,
            "args": [str(root / "desktop.py"), "credential", str(root)],
            "refresh_interval": 3600,
            "timeout_seconds": 15,
        },
    }
    config = goose_root / "config" / "config.yaml"
    json_write(config.parent / "custom_providers" / f"{PROVIDER_ID}.json", provider)
    current = config.read_text(encoding="utf-8") if config.is_file() else ""
    lines = [line for line in current.splitlines()
             if not re.match(r"^(GOOSE_PROVIDER|GOOSE_MODEL|active_provider)\s*:", line)]
    lines.extend((f"GOOSE_PROVIDER: {PROVIDER_ID}", f"GOOSE_MODEL: {MODEL_ALIAS}",
                  f"active_provider: {PROVIDER_ID}"))
    updated = "\n".join(lines) + "\n"
    if updated != current:
        config.write_text(updated, encoding="utf-8")

    runtime = package / "usr" / "lib" / "Berd" / "runtime-config.json"
    data = json.loads(runtime.read_text(encoding="utf-8"))
    if data.get("schemaVersion") != 1:
        raise ValueError("Unsupported Berd runtime configuration format.")
    goose = data.setdefault("goose", {})
    models = [{"id": MODEL_ALIAS, "name": MODEL_ALIAS, "recommended": True, "contextLimit": 2048}]
    entry = {
        "id": PROVIDER_ID, "displayName": "AI Station Local",
        "description": provider["description"], "setupMethod": "local", "group": "default",
        "modelInventoryMode": "refreshable", "models": models,
    }
    others = [item for item in goose.get("modelProviders", []) if item["id"] != PROVIDER_ID]
    goose.update(defaultModelProviderId=PROVIDER_ID, defaultModelId=MODEL_ALIAS,
                 modelProviders=[entry, *others])
    json_write(runtime, data)


def configure_tether(root):
    port = settings_port(root, "webui", 3000)
    config_home = root / "desktop" / "tether-config"
    profile = config_home / "Tether"
    path = profile / "data" / "config.json"
    data = json.loads(path.read_text(encoding="utf-8")) if path.is_file() else {}
    connections = data.setdefault("connections", [])
    entry = next((item for item in connections if item["id"] == TETHER_ID), None)
    if entry is None:
        entry = {"id": TETHER_ID, "name": "AI Station Local", "signInMethod": "auto"}
        connections.append(entry)
    entry["url"] = f"http://127.0.0.1:{port}"
    if not any(item["id"] == data.get("selected") for item in connections):
        data["selected"] = TETHER_ID
    json_write(path, data)
    return config_home, profile


def install(root, product):
    reason = unsupported_reason(product)
    if reason:
        print(f"Skipping {product}: {reason}")
        return False
    if product == "tether" and system_tether_available():
        configure_tether(root)
        print("Configured the installed Open WebUI Tether system package.")
        return True
    repo, tag, filename, digest, binary = PRODUCTS[product]
    package = package_directory(root, product)
    if not (package / binary).is_file():
        if shutil.which("dpkg-deb") is None:
            raise ValueError(f"{product} requires dpkg-deb to unpack its Linux x64 package.")
        archive = package.parent / "downloads" / filename
        archive.parent.mkdir(parents=True, exist_ok=True)
        if not matches_digest(archive, digest):
            partial = archive.with_suffix(".deb.part")
            subprocess.run(
                ["curl", "--fail", "--show-error", "--location", "--proto", "=https",
                 "--proto-redir", "=https", "--retry", "3",
                 "--retry-delay", "2", "--connect-timeout", "20", "--output", str(partial),
                 f"https://github.com/{repo}/releases/download/{tag}/{filename}"], check=True,
            )
            if not matches_digest(partial, digest):
                partial.unlink()
                raise ValueError(f"SHA-256 verification failed for {filename}.")
            partial.replace(archive)
        with tempfile.TemporaryDirectory(dir=package.parent) as stage:
            unpacked = Path(stage) / "package"
            subprocess.run(["dpkg-deb", "-x", str(archive), str(unpacked)], check=True)
            if not (unpacked / binary).is_file():
                raise ValueError(f"Expected executable is missing from {filename}.")
            unpacked.rename(package)
    package.chmod(0o700)
    if product == "berd":
        configure_berd(root, package)
    else:
        configure_tether(root)
        if apparmor_restricts_user_namespaces():
            print(f"Tether needs system setup on this host. {tether_sandbox_help(root)}")
    print(f"Installed and configured {product} {tag}.")
    return True


def launch(root, product):
    reason = unsupported_reason(product)
    if reason:
        raise ValueError(reason)
    if not (os.environ.get("DISPLAY") or os.environ.get("WAYLAND_DISPLAY")):
        raise ValueError(f"Launch {product} from a Linux desktop session.")
    package = package_directory(root, product)
    executable = package / PRODUCTS[product][-1]
    if product == "tether" and system_tether_available():
        executable = SYSTEM_TETHER
    if not executable.is_file():
        raise ValueError(f"Install {product} before launching it.")
    env = os.environ.copy()
    arguments = []
    if product == "berd":
        configure_berd(root, package)
        env.update(GOOSE_PATH_ROOT=str(root / "desktop" / "berd-goose"),
                   XDG_CONFIG_HOME=str(root / "desktop" / "berd-config"),
                   XDG_DATA_HOME=str(root / "desktop" / "berd-data"))
    else:
        config_home, profile = configure_tether(root)
        env["XDG_CONFIG_HOME"] = str(config_home)
        arguments = [f"--user-data-dir={profile}"]
    log_dir = root / "desktop" / "logs"
    log_dir.mkdir(mode=0o700, exist_ok=True)
    log = log_dir / f"{product}.log"
    with log.open("ab") as output:
        log.chmod(0o600)
        process = subprocess.Popen([str(executable), *arguments], cwd=executable.parent,
                                   env=env, stdin=subprocess.DEVNULL, stdout=output,
                                   stderr=subprocess.STDOUT, start_new_session=True)
    try:
        if process.wait(timeout=8):
            hint = f" {tether_sandbox_help(root)}" if product == "tether" and executable != SYSTEM_TETHER else ""
            raise ValueError(f"{product} could not start. See {log}.{hint}")
    except subprocess.TimeoutExpired:
        pass


if __name__ == "__main__":
    if len(sys.argv) != 3 or sys.argv[1] != "credential":
        raise SystemExit("Use ai-station to install and launch desktop tools.")
    print(gateway_key(Path(sys.argv[2])), end="")
