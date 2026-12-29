$ErrorActionPreference = 'Stop'
$script = Get-Content -Raw (Join-Path $PSScriptRoot '../install/windows/Configure-AIStationNativeBerd.ps1')

function Assert-True([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw "FAIL: $Message" }
}

# Keep this contract test focused on the failure mode seen on installed
# machines: Berd must point at the OpenAI API root, refresh its model list from
# /v1/models, and select the managed provider even when config.yaml exists.
Assert-True ($script -match '\$apiBase = "http://127\.0\.0\.1:\$port/v1"') 'Berd uses the gateway OpenAI API root'
Assert-True ($script -match '\$apiBase/models') 'Berd discovers models from the live gateway'
Assert-True ($script -match 'active_provider: \$providerId') 'Existing Goose profiles select the managed provider'
Assert-True ($script -match 'defaultModelProviderId.*\$providerId') 'Berd Desktop selects the managed provider'
Assert-True ($script -match 'runtime-config\.json') 'Berd Desktop reads its managed bundled configuration'
Assert-True ($script -match "--berd-credential") 'The desktop authentication command uses the GUI subsystem launcher'
Assert-True ($script -match 'Select-Object -Unique') 'Discovered model aliases are de-duplicated'
Assert-True ($script -match '\$SkipLiveDiscovery') 'Configuration has a deterministic startup fallback'
Assert-True ($script -notmatch 'base_url = "http://127\.0\.0\.1:\$port/v1/chat/completions"') 'The old double-appended endpoint is absent'
Write-Output 'Windows Berd configuration contract passed.'
