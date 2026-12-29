<#
    Small, dependency-free icon factory used by the native control centre.
    The returned bitmap is owned by the caller and must be disposed by it.
#>

if (-not ('System.Drawing.Bitmap' -as [type])) {
    Add-Type -AssemblyName System.Drawing
}

function Get-AIStationToolImage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string] $Id,
        [Parameter()] [string] $AssetPath,
        [Parameter()] [ValidateRange(12, 512)] [int] $Size = 54
    )

    # These are upstream identity assets, kept local so icon rendering never
    # depends on a network call.  llama.brand explicitly permits redistribution
    # for identifying llama.cpp; LiteLLM's repository is MIT-licensed.
    $autoAssets = @{
        llamacpp = (Join-Path $PSScriptRoot 'icons/llama-cpp-dark.png')
        llama = (Join-Path $PSScriptRoot 'icons/llama-cpp-dark.png')
        litellm = (Join-Path $PSScriptRoot 'icons/litellm-dark.png')
        training = (Join-Path $PSScriptRoot 'icons/pytorch.png')
    }
    $normalizedId = $Id.ToLowerInvariant() -replace '[^a-z0-9]', ''
    if (-not $AssetPath -and $autoAssets.ContainsKey($normalizedId) -and (Test-Path -LiteralPath $autoAssets[$normalizedId] -PathType Leaf)) {
        $AssetPath = $autoAssets[$normalizedId]
    }

    $bitmap = [Drawing.Bitmap]::new($Size, $Size, [Drawing.Imaging.PixelFormat]::Format32bppPArgb)
    $graphics = [Drawing.Graphics]::FromImage($bitmap)
    try {
        $graphics.Clear([Drawing.Color]::Transparent)
        $graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $graphics.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality

        $source = $null
        $icon = $null
        try {
            if ($AssetPath -and (Test-Path -LiteralPath $AssetPath -PathType Leaf)) {
                $extension = [IO.Path]::GetExtension($AssetPath).ToLowerInvariant()
                if ($extension -eq '.ico') {
                    # Icon(Int32,Int32) asks Windows for the best matching frame.
                    $icon = [Drawing.Icon]::new($AssetPath, $Size, $Size)
                    $source = $icon.ToBitmap()
                } elseif ($extension -eq '.exe' -or $extension -eq '.dll') {
                    $icon = [Drawing.Icon]::ExtractAssociatedIcon($AssetPath)
                    if ($icon) { $source = $icon.ToBitmap() }
                } else {
                    $source = [Drawing.Image]::FromFile($AssetPath)
                }
            }
            if ($source) {
                # Crop transparent borders first.  This keeps tiny favicons from
                # appearing as a barely visible mark inside the 54px tile.
                $bounds = if ($normalizedId -eq 'litellm' -and $AssetPath -eq $autoAssets.litellm -and $source.Width -gt $source.Height) {
                    [Drawing.Rectangle]::new(0,0,$source.Height,$source.Height)
                } else { Get-AIStationImageBounds $source }
                $padding = [Math]::Max(2, [int][Math]::Round($Size * .10))
                $available = [Math]::Max(4, $Size - ($padding * 2))
                $scale = [Math]::Min($available / [double]$bounds.Width, $available / [double]$bounds.Height)
                $width = [Math]::Max(1, [int][Math]::Round($bounds.Width * $scale))
                $height = [Math]::Max(1, [int][Math]::Round($bounds.Height * $scale))
                $x = [int][Math]::Round(($Size - $width) / 2.0)
                $y = [int][Math]::Round(($Size - $height) / 2.0)
                $destination = [Drawing.Rectangle]::new($x, $y, $width, $height)
                $graphics.DrawImage($source, $destination, $bounds.X, $bounds.Y, $bounds.Width, $bounds.Height, [Drawing.GraphicsUnit]::Pixel)
                return $bitmap
            }
        } catch {
            # A missing/corrupt optional asset should never prevent the card UI
            # from rendering; fall through to the deterministic purpose glyph.
        } finally {
            if ($source) { $source.Dispose() }
            if ($icon) { $icon.Dispose() }
        }

        $key = $normalizedId
        $colors = @{
            llamacpp = '#A1887D'; llama = '#A1887D'; litellm = '#B55933'; api = '#B55933'
            voice = '#A1887D'; asr = '#B55933'; speechrecognition = '#B55933'
            reranker = '#A1887D'; embedding = '#B55933'; ffmpeg = '#A1887D'
            training = '#B55933'; train = '#B55933'; comfyui = '#A1887D'; n8n = '#B55933'
        }
        $color = if ($colors.ContainsKey($key)) { [Drawing.ColorTranslator]::FromHtml($colors[$key]) } else { [Drawing.ColorTranslator]::FromHtml('#4E4E4E') }
        $background = [Drawing.SolidBrush]::new([Drawing.Color]::FromArgb(235, $color.R, $color.G, $color.B))
        $graphics.FillEllipse($background, 3, 3, $Size - 6, $Size - 6)
        $background.Dispose()

        $pen = [Drawing.Pen]::new([Drawing.Color]::White, [Math]::Max(2, $Size / 13.0))
        $pen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round; $pen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
        $brush = [Drawing.SolidBrush]::new([Drawing.Color]::White)
        $inner = [int]($Size * .22); $mid = [int]($Size / 2); $outer = $Size - $inner
        switch ($key) {
            { $_ -in @('llamacpp','llama') } { # neutral fallback if upstream asset is unavailable
                $graphics.DrawRectangle($pen,$inner,$inner,$Size-$inner*2,$Size-$inner*2)
                $graphics.DrawLine($pen,$mid,$inner,$mid,$outer); $graphics.DrawLine($pen,$inner,$mid,$outer,$mid)
            }
            { $_ -in @('api','litellm') } { Draw-AIStationRoundedRectangle $graphics $pen $inner $inner ($Size - ($inner * 2)) ($Size - ($inner * 2)) ([int]($Size * .12)); $font = [Drawing.Font]::new('Segoe UI Semibold',[Math]::Max(8,$Size*.22)); $graphics.DrawString('API',$font,$brush,[float]($Size*.18),[float]($Size*.33)); $font.Dispose() }
            'voice' {
                $graphics.FillPolygon($brush,@([Drawing.Point]::new($inner,$mid-3),[Drawing.Point]::new($mid-3,$mid-3),[Drawing.Point]::new($mid+1,$inner),[Drawing.Point]::new($mid+1,$outer),[Drawing.Point]::new($mid-3,$mid+3),[Drawing.Point]::new($inner,$mid+3)))
                $graphics.DrawArc($pen,$mid-1,$mid-6,12,12,-55,110)
            }
            { $_ -in @('asr','speechrecognition') } { foreach ($i in 0..4) { $x = $inner + $i * (($Size-$inner*2)/4); $h = ($Size*.18) + (($i % 3) * $Size*.11); $graphics.DrawLine($pen,$x,$mid-$h,$x,$mid+$h) } }
            'embedding' { $points = @([Drawing.Point]::new($inner,$mid),[Drawing.Point]::new($mid,$inner),[Drawing.Point]::new($outer,$mid),[Drawing.Point]::new($mid,$outer)); foreach ($p in $points) { $graphics.FillEllipse($brush,$p.X-4,$p.Y-4,8,8) }; $graphics.DrawLine($pen,$points[0],$points[1]); $graphics.DrawLine($pen,$points[1],$points[2]); $graphics.DrawLine($pen,$points[2],$points[3]); $graphics.DrawLine($pen,$points[3],$points[0]) }
            'reranker' { $graphics.DrawLine($pen,$inner,$inner+6,$outer-4,$inner+6); $graphics.DrawLine($pen,$inner,$mid,$outer-12,$mid); $graphics.DrawLine($pen,$inner,$outer-6,$outer-20,$outer-6); $graphics.DrawLine($pen,$outer-5,$inner+2,$outer-5,$outer-3); $graphics.DrawLine($pen,$outer-5,$inner+2,$outer-11,$inner+9); $graphics.DrawLine($pen,$outer-5,$inner+2,$outer+1,$inner+9) }
            'ffmpeg' { $graphics.FillPolygon($brush,@([Drawing.Point]::new($inner+3,$inner),[Drawing.Point]::new($outer-2,$mid),[Drawing.Point]::new($inner+3,$outer))); $graphics.DrawRectangle($pen,$inner,$inner,$Size-$inner*2,$Size-$inner*2) }
            { $_ -in @('training','train') } { $graphics.FillPolygon($brush,@([Drawing.Point]::new($inner,$mid-5),[Drawing.Point]::new($mid,$inner),[Drawing.Point]::new($outer,$mid-5),[Drawing.Point]::new($mid,$mid+4))); $graphics.DrawLine($pen,$mid,$mid+4,$mid,$outer); $graphics.DrawLine($pen,$inner+5,$outer,$outer-5,$outer) }
            default { $font = [Drawing.Font]::new('Segoe UI Semibold',[Math]::Max(12,$Size*.38)); $text = if ($Id.Length) { $Id.Substring(0,1).ToUpperInvariant() } else { '?' }; $graphics.DrawString($text,$font,$brush,[float]($Size*.33),[float]($Size*.21)); $font.Dispose() }
        }
        $pen.Dispose(); $brush.Dispose()
        return $bitmap
    } finally {
        $graphics.Dispose()
    }
}

function Draw-AIStationRoundedRectangle($Graphics, $Pen, [int]$X, [int]$Y, [int]$Width, [int]$Height, [int]$Radius) {
    $r = [Math]::Min($Radius, [Math]::Min($Width, $Height) / 2)
    $Graphics.DrawArc($Pen, $X, $Y, $r*2, $r*2, 180, 90); $Graphics.DrawArc($Pen, $X+$Width-$r*2, $Y, $r*2, $r*2, 270, 90)
    $Graphics.DrawArc($Pen, $X+$Width-$r*2, $Y+$Height-$r*2, $r*2, $r*2, 0, 90); $Graphics.DrawArc($Pen, $X, $Y+$Height-$r*2, $r*2, $r*2, 90, 90)
    $Graphics.DrawLine($Pen,$X+$r,$Y,$X+$Width-$r,$Y); $Graphics.DrawLine($Pen,$X+$Width,$Y+$r,$X+$Width,$Y+$Height-$r); $Graphics.DrawLine($Pen,$X+$Width-$r,$Y+$Height,$X+$r,$Y+$Height); $Graphics.DrawLine($Pen,$X,$Y+$Height-$r,$X,$Y+$r)
}

function Fill-AIStationRoundedRectangle($Graphics, $Brush, [int]$X, [int]$Y, [int]$Width, [int]$Height, [int]$Radius) {
    $r = [Math]::Min($Radius, [Math]::Min($Width, $Height) / 2)
    $Graphics.FillRectangle($Brush,$X+$r,$Y,$Width-$r*2,$Height); $Graphics.FillRectangle($Brush,$X,$Y+$r,$Width,$Height-$r*2)
    $Graphics.FillEllipse($Brush,$X,$Y,$r*2,$r*2); $Graphics.FillEllipse($Brush,$X+$Width-$r*2,$Y,$r*2,$r*2); $Graphics.FillEllipse($Brush,$X,$Y+$Height-$r*2,$r*2,$r*2); $Graphics.FillEllipse($Brush,$X+$Width-$r*2,$Y+$Height-$r*2,$r*2,$r*2)
}

function Get-AIStationImageBounds([Drawing.Image] $Image) {
    $alpha = $false
    try { $alpha = ($Image.PixelFormat -band [Drawing.Imaging.PixelFormat]::Alpha) -ne 0 } catch { }
    if (-not $alpha) { return [Drawing.Rectangle]::new(0, 0, $Image.Width, $Image.Height) }
    $left = $Image.Width; $top = $Image.Height; $right = -1; $bottom = -1
    for ($y = 0; $y -lt $Image.Height; $y++) { for ($x = 0; $x -lt $Image.Width; $x++) { if ($Image.GetPixel($x,$y).A -gt 8) { $left=[Math]::Min($left,$x);$top=[Math]::Min($top,$y);$right=[Math]::Max($right,$x);$bottom=[Math]::Max($bottom,$y) } } }
    if ($right -lt $left) { return [Drawing.Rectangle]::new(0,0,$Image.Width,$Image.Height) }
    return [Drawing.Rectangle]::FromLTRB($left,$top,$right+1,$bottom+1)
}
