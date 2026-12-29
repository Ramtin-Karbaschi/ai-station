function Read-StationGgufUInt64([IO.BinaryReader]$Reader) { return [uint64]$Reader.ReadUInt64() }
function Skip-StationGgufBytes([IO.BinaryReader]$Reader, [uint64]$Count) {
    if ($Count -gt [uint64]($Reader.BaseStream.Length - $Reader.BaseStream.Position)) { throw 'GGUF metadata value extends past the file.' }
    [void]$Reader.BaseStream.Seek([int64]$Count, [IO.SeekOrigin]::Current)
}
function Read-StationGgufKey([IO.BinaryReader]$Reader) {
    $length = Read-StationGgufUInt64 $Reader
    if ($length -gt 4096 -or $length -gt [uint64]($Reader.BaseStream.Length - $Reader.BaseStream.Position)) { throw 'GGUF metadata key is unreasonably large or truncated.' }
    if ($length -eq 0) { return '' }
    $bytes = $Reader.ReadBytes([int]$length)
    if ($bytes.Length -ne [int]$length) { throw 'GGUF metadata key is truncated.' }
    return [Text.Encoding]::UTF8.GetString($bytes)
}
function Skip-StationGgufValue([IO.BinaryReader]$Reader, [uint32]$Type, [int]$Depth = 0) {
    if ($Depth -gt 8) { throw 'GGUF metadata array nesting is too deep.' }
    switch ($Type) {
        0 { Skip-StationGgufBytes $Reader 1 }; 1 { Skip-StationGgufBytes $Reader 1 }
        2 { Skip-StationGgufBytes $Reader 2 }; 3 { Skip-StationGgufBytes $Reader 2 }
        4 { Skip-StationGgufBytes $Reader 4 }; 5 { Skip-StationGgufBytes $Reader 4 }
        6 { Skip-StationGgufBytes $Reader 4 }; 7 { Skip-StationGgufBytes $Reader 1 }
        8 { Skip-StationGgufBytes $Reader (Read-StationGgufUInt64 $Reader) }
        9 {
            $elementType = [uint32]$Reader.ReadUInt32(); $count = Read-StationGgufUInt64 $Reader
            if ($count -gt 10000000) { throw 'GGUF metadata array is unreasonably large.' }
            $width = switch ($elementType) {
                { $_ -in 0,1,7 } { 1 }
                { $_ -in 2,3 } { 2 }
                { $_ -in 4,5,6 } { 4 }
                { $_ -in 10,11,12 } { 8 }
                default { 0 }
            }
            if ($width) { Skip-StationGgufBytes $Reader ($count*$width) }
            elseif ($elementType -eq 8) {
                $stream = $Reader.BaseStream
                for ($i = [uint64]0; $i -lt $count; $i++) {
                    $length = $Reader.ReadUInt64()
                    if ($length -gt [uint64]($stream.Length-$stream.Position)) { throw 'GGUF string array is truncated.' }
                    [void]$stream.Seek([long]$length,[IO.SeekOrigin]::Current)
                }
            } else {
                for ($i = [uint64]0; $i -lt $count; $i++) { Skip-StationGgufValue $Reader $elementType ($Depth + 1) }
            }
        }
        10 { Skip-StationGgufBytes $Reader 8 }; 11 { Skip-StationGgufBytes $Reader 8 }; 12 { Skip-StationGgufBytes $Reader 8 }
        default { throw "Unsupported GGUF metadata type $Type." }
    }
}
function Read-StationGgufScalar([IO.BinaryReader]$Reader, [uint32]$Type) {
    switch ($Type) {
        0 { return [double]$Reader.ReadByte() }; 1 { return [double]$Reader.ReadSByte() }
        2 { return [double]$Reader.ReadUInt16() }; 3 { return [double]$Reader.ReadInt16() }
        4 { return [double]$Reader.ReadUInt32() }; 5 { return [double]$Reader.ReadInt32() }
        6 { return [double]$Reader.ReadSingle() }; 10 { return [double]$Reader.ReadUInt64() }
        11 { return [double]$Reader.ReadInt64() }; 12 { return [double]$Reader.ReadDouble() }
        default { throw "GGUF metadata type $Type is not a numeric scalar." }
    }
}
function Read-StationGgufHeader([string]$Path, [switch]$ReadMetadata) {
    $file = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($file.PSIsContainer -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $file.Length -lt 24) {
        throw "GGUF must be a regular model file: $Path"
    }
    $stream = [IO.File]::Open($file.FullName, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
        $reader = New-Object IO.BinaryReader($stream, [Text.Encoding]::UTF8, $true)
        if ([Text.Encoding]::ASCII.GetString($reader.ReadBytes(4)) -cne 'GGUF') { throw "File does not have a GGUF header: $Path" }
        $version = [uint32]$reader.ReadUInt32()
        if ($version -lt 1 -or $version -gt 3) { throw "Unsupported GGUF version ${version}: $Path" }
        $tensorCount = Read-StationGgufUInt64 $reader; $metadataCount = Read-StationGgufUInt64 $reader
        if ($tensorCount -gt 10000000 -or $metadataCount -gt 1000000) { throw "GGUF header counts are not sane: $Path" }
        $values = @{}
        if ($ReadMetadata) {
            for ($i = [uint64]0; $i -lt $metadataCount; $i++) {
                if ($stream.Position -gt 256MB) { throw 'The GGUF metadata exceeds the supported inspection size.' }
                $key = Read-StationGgufKey $reader; $type = [uint32]$reader.ReadUInt32()
                if ($type -eq 8 -and $key -eq 'general.architecture') {
                    $length = Read-StationGgufUInt64 $reader
                    if ($length -gt 256 -or $length -gt [uint64]($reader.BaseStream.Length - $reader.BaseStream.Position)) { throw 'GGUF architecture value is invalid.' }
                    $bytes = $reader.ReadBytes([int]$length); $values[$key] = [Text.Encoding]::UTF8.GetString($bytes)
                } elseif ($type -in @(0,1,2,3,4,5,6,10,11,12)) { $values[$key] = Read-StationGgufScalar $reader $type }
                else { Skip-StationGgufValue $reader $type }
            }
        }
        return [pscustomobject]@{ Path=$file.FullName; Bytes=[long]$file.Length; Values=$values }
    } finally { $stream.Dispose() }
}

function Get-StationGgufProfile {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][ValidateNotNullOrEmpty()][string]$ModelPath)
    $path = [IO.Path]::GetFullPath($ModelPath)
    if ([IO.Path]::GetExtension($path) -ine '.gguf') { throw 'ModelPath must point to an existing .gguf file.' }
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw "GGUF model does not exist: $ModelPath" }
    $leaf = [IO.Path]::GetFileName($path)
    $match = [Text.RegularExpressions.Regex]::Match($leaf, '^(?<base>.+?)(?<sep>[.-])(?<part>\d{5})-of-(?<total>\d{5})\.gguf$', [Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $parts = @()
    if ($match.Success) {
        $partNumber = [int]$match.Groups['part'].Value; $total = [int]$match.Groups['total'].Value
        if ($total -le 1 -or $partNumber -ne 1) { throw 'A split GGUF model must be opened through its first (00001) shard.' }
        $base = $match.Groups['base'].Value; $sep = $match.Groups['sep'].Value
        for ($i = 1; $i -le $total; $i++) {
            $name = '{0}{1}{2:D5}-of-{3:D5}.gguf' -f $base,$sep,$i,$total; $candidate = Join-Path ([IO.Path]::GetDirectoryName($path)) $name
            if (!(Test-Path -LiteralPath $candidate -PathType Leaf)) { throw "Incomplete GGUF shard set: missing $name" }
            $parts += Read-StationGgufHeader $candidate
        }
    } else { $parts = @(Read-StationGgufHeader $path) }
    $modelBytes = [int64]0
    foreach ($part in $parts) {
        if ([int64]$part.Bytes -gt ([int64]::MaxValue - $modelBytes)) { throw 'Aggregate GGUF model size overflows Int64.' }
        $modelBytes += [int64]$part.Bytes
    }
    $header = Read-StationGgufHeader $path -ReadMetadata; $v = $header.Values
    $architecture = if ($v.ContainsKey('general.architecture')) { [string]$v['general.architecture'] } else { $null }
    $prefix = if ($architecture) { $architecture + '.' } else { '' }
    function Find-GgufNumber([string]$Suffix) {
        $preferred = if ($prefix) { $prefix + $Suffix } else { $null }
        if ($preferred -and $v.ContainsKey($preferred)) { return [double]$v[$preferred] }
        foreach ($key in $v.Keys) { if ($key -match ('\.' + [Text.RegularExpressions.Regex]::Escape($Suffix) + '$')) { return [double]$v[$key] } }
        return $null
    }
    $layers = Find-GgufNumber 'block_count'; $context = Find-GgufNumber 'context_length'; $heads = Find-GgufNumber 'attention.head_count'; $kvHeads = Find-GgufNumber 'attention.head_count_kv'
    $keyLength = Find-GgufNumber 'attention.key_length'; $valueLength = Find-GgufNumber 'attention.value_length'; $embedding = Find-GgufNumber 'embedding_length'
    if ($null -eq $keyLength -and $embedding -and $heads -gt 0) { $keyLength = $embedding / $heads }
    if ($null -eq $valueLength -and $embedding -and $heads -gt 0) { $valueLength = $embedding / $heads }
    if ($null -eq $kvHeads -and $heads) { $kvHeads = $heads }
    $kv = $null
    if ($layers -gt 0 -and $kvHeads -gt 0 -and $keyLength -gt 0 -and $valueLength -gt 0) { $kv = [long][Math]::Ceiling($layers * $kvHeads * ($keyLength + $valueLength) * 2) }
    [pscustomobject]@{ ModelBytes=$modelBytes; Architecture=$architecture; LayerCount=if ($layers -gt 0) {[int]$layers} else {$null}; KvBytesPerToken=$kv; ContextLength=if ($context -gt 0) {[int64]$context} else {$null} }
}
