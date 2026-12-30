"""Focused contract checks for the native Continue configuration helper."""

from pathlib import Path


SCRIPT = (
    Path(__file__).resolve().parents[1]
    / "install"
    / "windows"
    / "Configure-AIStationNativeContinue.ps1"
).read_text(encoding="utf-8")


def test_continue_helper_supports_isolated_session_config():
    assert "[Alias('ConfigRoot')][string]$ContinueRoot" in SCRIPT
    assert "[string]$ModelAlias" in SCRIPT
    assert "[string]$RoleBrief" in SCRIPT
    assert "chat-servers.json" in SCRIPT
    assert "gatewayPort" in SCRIPT


def test_continue_helper_uses_verified_chat_routes_and_managed_secrets():
    assert 'Invoke-RestMethod -Uri "$apiBase/models"' in SCRIPT
    assert 'AI_STATION_CONTINUE_MODELS_JSON' in SCRIPT
    assert 'AI_STATION_CONTINUE_IMPORT_KEY' in SCRIPT
    assert 'entry.get("apiKey") == "$" + "{{ secrets.AI_STATION_LOCAL_KEY }}"' in SCRIPT
    assert 'replacement["chatOptions"] = {"baseSystemMessage": role_brief}' in SCRIPT
    assert "systemMessage" not in SCRIPT


def test_continue_helper_does_not_hardcode_context_or_block_alias_substrings():
    assert '"contextLength": 16384' not in SCRIPT
    assert "blocked" not in SCRIPT
