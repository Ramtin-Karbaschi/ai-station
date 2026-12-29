<# Static contract tests for the Windows-native ComfyUI launcher. #>
$ErrorActionPreference = 'Stop'
$script = Join-Path $PSScriptRoot '../install/windows/Start-AIStationNativeComfy.ps1'
$text = Get-Content -LiteralPath $script -Raw
function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw "FAIL: $Message" }
    Write-Output "PASS: $Message"
}

Assert-True ($text -match "python_embeded/python\.exe") 'uses canonical embedded Python path'
Assert-True ($text -match 'ComfyUI/main\.py') 'uses canonical ComfyUI main path'
foreach ($argument in @('--listen','127.0.0.1','--port','--input-directory','--output-directory','--user-directory','--extra-model-paths-config')) {
    Assert-True ($text.Contains($argument)) "passes documented $argument argument"
}
Assert-True ($text -match '\$Port = 8188') 'defaults to ComfyUI port 8188'
Assert-True ($text -match 'ModelRoot') 'accepts explicit external model root'
Assert-True ($text -match 'Test-Path -LiteralPath \$ModelRoot -PathType Container') 'requires existing model root'
Assert-True ($text -notmatch 'Copy-Item.*workflows|Get-ChildItem.*workflows') 'does not mass-copy API graphs into UI workflows'
Assert-True ($text -match 'UseShellExecute\s*=\s*\$false') 'does not invoke a shell for child process'
Assert-True ($text -match '--disable-auto-launch') 'disables browser auto-launch'
Assert-True ($text -match '--offline') 'uses ComfyUI offline mode for pinned built-in workflows'
Assert-True ($text -match '\.ProviderPath') 'passes the file-system path for local and UNC model roots'
Assert-True ($text -match '--cache-none') 'uses the documented cache-none fixture mode'
foreach ($variable in @('HF_HUB_OFFLINE','TRANSFORMERS_OFFLINE','HF_HUB_DISABLE_TELEMETRY')) {
    Assert-True ($text.Contains($variable)) "sets offline-safe $variable"
}
Assert-True ($text -match "state/comfyui") 'keeps per-run diagnostics in separate state folder'
Assert-True ($text.Contains("`$input = Join-Path `$state 'input'")) 'keeps input under state folder'
Assert-True ($text.Contains("`$output = Join-Path `$state 'output'")) 'keeps output under state folder'
Assert-True ($text.Contains("`$user = Join-Path `$state 'user'")) 'keeps user state under state folder'
Assert-True ($text -match 'comfyui-\$stamp\.stdout\.log') 'captures stdout diagnostics per run'
Assert-True ($text -match 'comfyui-\$stamp\.stderr\.log') 'captures stderr diagnostics per run'
Assert-True ($text -match 'AIStationComfyRuntime') 'uses an owned per-install mutex'
Assert-True ($text -match 'AIStationComfyStop') 'supports stop signal lifecycle'
Assert-True ($text -notmatch '--listen\s+0\.0\.0\.0') 'does not bind all interfaces'
Assert-True ($text -notmatch 'Remove-Item.*ModelRoot|Remove-Item.*modelPath') 'does not remove model files'
Write-Output 'Windows-native ComfyUI launcher contract passed.'
