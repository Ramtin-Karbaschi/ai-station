[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $SignedInstaller,
    [Parameter(Mandatory)][string] $OutputDirectory,
    [Parameter(Mandatory)][version] $Version,
    [Parameter(Mandatory)][ValidatePattern('^[A-Fa-f0-9]{40}$')][string] $ExpectedThumbprint
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$signed = Get-Item -LiteralPath $SignedInstaller
$signature = Get-AuthenticodeSignature -LiteralPath $signed.FullName
if ($signature.Status -ne 'Valid' -or !$signature.TimeStamperCertificate -or
    $signature.SignerCertificate.Thumbprint -ne $ExpectedThumbprint -or
    $signature.SignerCertificate.Subject -eq $signature.SignerCertificate.Issuer) {
    throw 'The installer must have a trusted, timestamped signature by the approved release certificate.'
}

$setup = Join-Path $OutputDirectory 'AIStation-Setup.exe'
$bomPath = Join-Path $OutputDirectory 'AIStation-Setup.cdx.json'
$bom = Get-Content -LiteralPath $bomPath -Raw | ConvertFrom-Json
$component = $bom.metadata.component
$hashEntry = @($component.hashes | Where-Object alg -eq 'SHA-256')
$unsignedHash = (Get-FileHash -LiteralPath $setup -Algorithm SHA256).Hash
$info = $signed.VersionInfo
$productVersion = [version]::new($info.ProductMajorPart, $info.ProductMinorPart, $info.ProductBuildPart, $info.ProductPrivatePart)
$expectedVersion = [version]::new($Version.Major, $Version.Minor, $Version.Build, [Math]::Max(0, $Version.Revision))
if ($info.ProductName.TrimEnd() -ne 'AI Station' -or $productVersion -ne $expectedVersion -or
    [version]$component.version -ne $Version -or $hashEntry.Count -ne 1 -or $hashEntry[0].content -ne $unsignedHash) {
    throw 'The signed installer metadata or build bill of materials does not match this release.'
}

Copy-Item -LiteralPath $signed.FullName -Destination $setup -Force
$signedHash = (Get-FileHash -LiteralPath $setup -Algorithm SHA256).Hash.ToLowerInvariant()
$hashEntry[0].content = $signedHash
$setupPath = (Get-Item -LiteralPath $setup).FullName
[IO.File]::WriteAllText("$setupPath.sha256", "$signedHash  AIStation-Setup.exe`n", [Text.Encoding]::ASCII)
[IO.File]::WriteAllText((Get-Item -LiteralPath $bomPath).FullName, ($bom | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
