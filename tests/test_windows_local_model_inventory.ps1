$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../install/windows/native/LocalModelInventory.ps1')

$root = Join-Path ([IO.Path]::GetTempPath()) ('ai-station-inventory-' + [guid]::NewGuid().ToString('N'))
$models = Join-Path $root 'models'
try {
    [void][IO.Directory]::CreateDirectory($models)
    # A valid GGUF magic is enough for inventory classification; profile parsing
    # is intentionally not exercised by this inventory-only fixture.
    foreach ($part in @('demo.00001-of-00002.gguf','demo.00002-of-00002.gguf')) {
        [IO.File]::WriteAllBytes((Join-Path $models $part), [byte[]](0x47,0x47,0x55,0x46,0,0,0,0))
    }
    $inventory = Get-StationLocalModels $root
    $chat = @($inventory.models | Where-Object category -eq 'Chat models')
    if ($chat.Count -ne 1 -or !$chat[0].complete -or $chat[0].partCount -ne 2 -or
        $chat[0].expectedParts -ne 2 -or $chat[0].canActivate -ne $true) {
        throw 'Dot-separated split GGUF files must be represented as one complete chat model set.'
    }
    foreach ($part in @('mixed-00001-of-00002.gguf','mixed.00002-of-00002.gguf')) {
        [IO.File]::WriteAllBytes((Join-Path $models $part), [byte[]](0x47,0x47,0x55,0x46,0,0,0,0))
    }
    $mixed = @((Get-StationLocalModels $root).models | Where-Object filename -eq 'mixed')
    if ($mixed.Count -ne 2 -or ($mixed | Where-Object canActivate)) {
        throw 'Parts using different separator conventions cannot form a loadable model.'
    }
} finally {
    if ([IO.Directory]::Exists($root)) { [IO.Directory]::Delete($root, $true) }
}
'Windows local model inventory fixture passed.'
