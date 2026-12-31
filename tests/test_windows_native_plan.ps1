$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../install/windows/native/Plan.ps1')
function Assert-True([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
}
function Assert-Fails([scriptblock]$Action) {
    $failed = $false
    try { & $Action | Out-Null } catch { $failed = $true }
    Assert-True $failed 'Expected failure'
}
$catalog = @(Get-AIStationNativeCatalog)
Assert-True ($catalog.id -contains 'comfyui-web' -and $catalog.id -contains 'comfyui-desktop') 'Both ComfyUI clients appear in the catalog'
$expectedProfiles = @{
    Daily = 'llama-cpp,litellm,comfyui,comfyui-web,berd,open-webui,tether,ffmpeg'
    Development = 'llama-cpp,litellm,comfyui,comfyui-web,berd,vscode-continue,open-webui,tether,n8n,training,ffmpeg'
}
foreach ($profile in @('Daily','Development')) {
    $plan = Get-AIStationNativePlan -Profile $profile
    Assert-True (($plan.Components.id -join ',') -eq $expectedProfiles[$profile]) 'Preset defaults'
    Assert-True ($plan.Unavailable.Count -eq 0) 'Preset must be installable'
}
Assert-True ($catalog.id -notcontains 'opencode') 'OpenCode is excluded from the Windows native package'
$empty = Get-AIStationNativePlan -Profile Daily -Components @()
Assert-True (($empty.Components.id -join ',') -eq 'llama-cpp,litellm,comfyui') 'Explicit empty'
$custom = Get-AIStationNativePlan -Profile Custom -Components @('VIDEO','music','video')
Assert-True (($custom.Components.id -join ',') -eq 'llama-cpp,litellm,comfyui,ffmpeg,video,music') 'Dependency order and deduplication'
Assert-True ($custom.Unavailable.Count -eq 0) 'Tested RTX media selection must be installable'
$media = Get-AIStationNativePlan -Profile Custom -Components @('image','video','music')
Assert-True (($media.Components.id -join ',') -eq 'llama-cpp,litellm,comfyui,image,ffmpeg,video,music') 'Tested media options and dependencies'
Assert-True (($media.Components | Where-Object id -in @('image','video','music') | ForEach-Object installId | Select-Object -Unique) -eq 'comfyui') 'Media options map to ComfyUI runtime'
$speech = Get-AIStationNativePlan -Profile Custom -Components @('berd','asr','piper')
Assert-True (($speech.Components.id -join ',') -eq 'llama-cpp,litellm,comfyui,berd,ffmpeg,asr,piper') 'Speech options install with their native dependencies'
Assert-True ($speech.Unavailable.Count -eq 0) 'Windows speech tools are available to Setup'
Assert-Fails { Get-AIStationNativePlan -Profile Custom -Components @('missing') }
$temp = [IO.Path]::GetTempFileName()
try {
    $fixture = @(
        @{ id='a'; name='A'; description='A'; category='T'; required=$false; available=$true; dependsOn=@('b'); profiles=@() }
        @{ id='b'; name='B'; description='B'; category='T'; required=$false; available=$true; dependsOn=@('a'); profiles=@() }
    )
    ConvertTo-Json -InputObject $fixture -Depth 5 | Set-Content -LiteralPath $temp
    Assert-Fails { Get-AIStationNativeCatalog -Path $temp }
    $fixture[1].dependsOn = @('unknown')
    ConvertTo-Json -InputObject $fixture -Depth 5 | Set-Content -LiteralPath $temp
    Assert-Fails { Get-AIStationNativeCatalog -Path $temp }
    $fixture[1].id = 'a'
    ConvertTo-Json -InputObject $fixture -Depth 5 | Set-Content -LiteralPath $temp
    Assert-Fails { Get-AIStationNativeCatalog -Path $temp }
} finally { Remove-Item -LiteralPath $temp -Force }
Write-Output 'Windows native plan tests passed'
