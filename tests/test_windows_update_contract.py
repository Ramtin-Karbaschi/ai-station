from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1]


class WindowsUpdateContractTests(unittest.TestCase):
    def test_updater_verifies_hash_and_product_version_before_apply(self):
        text = (ROOT / "install/windows/Update-AIStationWindows.ps1").read_text(encoding="utf-8")
        self.assertIn("[Security.Cryptography.SHA256]::Create()", text)
        self.assertIn("$hasher.ComputeHash($inputFile)", text)
        self.assertIn("Installer ProductVersion '$product' does not match", text)
        self.assertIn("New-RollbackSnapshot", text)
        self.assertIn("Restore-RollbackSnapshot", text)
        self.assertIn("Test-InstalledStartup", text)

    def test_rollback_does_not_include_user_state_or_model_bytes(self):
        text = (ROOT / "install/windows/Update-AIStationWindows.ps1").read_text(encoding="utf-8")
        roots = text.split("function Get-ManagedRollbackRoots", 1)[1].split("function New-RollbackSnapshot", 1)[0]
        self.assertNotIn("'state/", roots)
        self.assertNotIn("'downloads", roots)
        self.assertNotIn("'models", roots)
        self.assertIn("DesktopDirectory", text)
        self.assertIn("GetFolderPath('Programs')", text)

    def test_setup_phases_do_not_reacquire_legacy_updater_lock(self):
        text = (ROOT / "install/windows/Update-AIStationWindows.ps1").read_text(encoding="utf-8")
        begin = text.index("if ($Action -in @('BeginSetup','CompleteSetup','RollbackSetup'))")
        phases = text[begin:text.index("if (!$CurrentVersion)", begin)]
        self.assertIn("[IO.File]::Open($transactionLockPath,", phases)
        self.assertNotIn("[IO.File]::Open($lockPath,", phases)
        self.assertIn("$transactionLock = [IO.File]::Open($transactionLockPath,", text)

    def test_setup_upgrades_an_in_progress_legacy_service_receipt(self):
        updater = (ROOT / "install/windows/Update-AIStationWindows.ps1").read_text(encoding="utf-8")
        setup = (ROOT / "install/windows/AIStationSetup.iss").read_text(encoding="utf-8")
        start = updater.index("if ($Action -eq 'PrepareManagedSetup')")
        compatibility = updater[start:updater.index("# Older desktop updaters", start)]
        self.assertIn("RunUpdatePhase('PrepareManagedSetup')", setup)
        self.assertIn("Read-UpgradeSnapshot", compatibility)
        self.assertIn("Copy-Item -LiteralPath (Get-UpgradeServiceHelper)", compatibility)
        self.assertNotIn("[IO.File]::Open", compatibility)

    def test_control_center_has_noninteractive_startup_contract(self):
        text = (ROOT / "install/windows/AIStationControlCenter.ps1").read_text(encoding="utf-8")
        self.assertIn("[switch]$StartupCheck", text)
        self.assertIn("if ($StartupCheck)", text)
        self.assertIn("Get-InstalledManifest", text)

    def test_startup_check_quotes_spaced_paths_and_has_timeout(self):
        text = (ROOT / "install/windows/Update-AIStationWindows.ps1").read_text(encoding="utf-8")
        self.assertIn("-File \"' + $control + '\"", text)
        self.assertIn("WaitForExit(30000)", text)
        self.assertIn("Rollback path escaped the install root", text)

    def test_release_workflow_requires_tracked_sources_and_attestation(self):
        text = (ROOT / ".github/workflows/windows-release.yml").read_text(encoding="utf-8")
        self.assertIn("git ls-files --error-unmatch", text)
        self.assertIn("actions/attest@", text)
        self.assertIn("Build-AIStationSetup.ps1", text)


if __name__ == "__main__":
    unittest.main(verbosity=2)
