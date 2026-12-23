# ============================================================
# ocr.ps1 - Image text recognition using Windows built-in OCR.
#
# Uses Windows.Media.Ocr (no third-party dependencies). Every
# recognized word carries a bounding box, which lets us rebuild
# the original layout (line breaks, indentation, proportional
# spacing) instead of emitting a flat word dump.
#
# The engine only returns text it actually detected, so an image
# with no text yields NO_TEXT_FOUND rather than invented content.
#
# NOTE: This file is intentionally 100% ASCII so that Windows
# PowerShell 5.1 reads it correctly regardless of system codepage.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File ocr.ps1 -ImagePath "C:\pic.png"
#   powershell -NoProfile -ExecutionPolicy Bypass -File ocr.ps1 -ImagePath "C:\pic.png" -Mode json
#   powershell -NoProfile -ExecutionPolicy Bypass -File ocr.ps1 -Mode list-languages
#
#   -ImagePath  path to a png/jpg/jpeg/bmp/gif/tiff file
#   -Mode       text (default) | json | list-languages
#   -Language   comma-separated BCP-47 tags, e.g. "zh-Hans-CN,en-US".
#               Default: all installed OCR languages (auto).
#   -OutFile    write result to a file instead of stdout.
# ============================================================
param(
    [string]$ImagePath = "",
    [ValidateSet("text", "json", "list-languages")]
    [string]$Mode = "text",
    [string]$Language = "",
    [string]$OutFile = "",
    [switch]$NoTesseract
)

$ErrorActionPreference = 'Stop'

# ---------- WinRT plumbing (must run before any WinRT call) ----------
Add-Type -AssemblyName System.Runtime.WindowsRuntime | Out-Null
$asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
})[0]

function Await($WinRtTask, $ResultType) {
    $asTask = $asTaskGeneric.MakeGenericMethod($ResultType)
    $netTask = $asTask.Invoke($null, @($WinRtTask))
    $netTask.Wait() | Out-Null
    $netTask.Result
}

[Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime] > $null
[Windows.Globalization.Language, Windows.Globalization, ContentType = WindowsRuntime] > $null
[Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime] > $null
[Windows.Storage.Streams.IRandomAccessStream, Windows.Storage.Streams, ContentType = WindowsRuntime] > $null
[Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics.Imaging, ContentType = WindowsRuntime] > $null
[Windows.Graphics.Imaging.SoftwareBitmap, Windows.Graphics.Imaging, ContentType = WindowsRuntime] > $null
[Windows.Graphics.Imaging.BitmapTransform, Windows.Graphics.Imaging, ContentType = WindowsRuntime] > $null
[Windows.Graphics.Imaging.BitmapPixelFormat, Windows.Graphics.Imaging, ContentType = WindowsRuntime] > $null
[Windows.Graphics.Imaging.BitmapAlphaMode, Windows.Graphics.Imaging, ContentType = WindowsRuntime] > $null
[Windows.Graphics.Imaging.ExifOrientationMode, Windows.Graphics.Imaging, ContentType = WindowsRuntime] > $null
[Windows.Graphics.Imaging.ColorManagementMode, Windows.Graphics.Imaging, ContentType = WindowsRuntime] > $null

function Test-IsCJKChar([int]$cp) {
    # CJK ideographs, CJK punctuation, and fullwidth forms. Codepoint
    # checks keep this file pure ASCII (no encoding issues).
    return (($cp -ge 0x4e00 -and $cp -le 0x9fff) -or
            ($cp -ge 0x3400 -and $cp -le 0x4dbf) -or
            ($cp -ge 0x3000 -and $cp -le 0x303f) -or
            ($cp -ge 0xff00 -and $cp -le 0xffef))
}

function Test-IsCJK([string]$s) {
    foreach ($ch in $s.ToCharArray()) {
        if (Test-IsCJKChar ([int]$ch)) { return $true }
    }
    return $false
}

function Get-CjkRatio([string]$text) {
    $cjk = 0; $tot = 0
    foreach ($ch in $text.ToCharArray()) {
        $tot++
        if (Test-IsCJKChar ([int]$ch)) { $cjk++ }
    }
    if ($tot -eq 0) { return 0.0 }
    return [double]$cjk / $tot
}

function Test-WordOverlap($a, $b) {
    # Same visual word if Y-ranges overlap by >50% of the shorter one AND
    # X-ranges touch.
    $aTop = $a.Y; $aBot = $a.Y + $a.H
    $bTop = $b.Y; $bBot = $b.Y + $b.H
    $minH = [Math]::Min($a.H, $b.H)
    if ($minH -le 0) { return $false }
    $yOverlap = [Math]::Max(0, [Math]::Min($aBot, $bBot) - [Math]::Max($aTop, $bTop))
    if (($yOverlap / $minH) -lt 0.5) { return $false }
    $xOverlap = [Math]::Max(0, [Math]::Min($a.X + $a.W, $b.X + $b.W) - [Math]::Max($a.X, $b.X))
    if ($xOverlap -le 0) { return $false }
    return $true
}

# ---------- mode: list-languages ----------
if ($Mode -eq 'list-languages') {
    $list = @([Windows.Media.Ocr.OcrEngine]::AvailableRecognizerLanguages | ForEach-Object {
        @{ tag = $_.LanguageTag; display_name = $_.DisplayName }
    })
    if ($OutFile) { ($list | ConvertTo-Json) | Out-File -FilePath $OutFile -Encoding utf8 }
    else { $list | ConvertTo-Json }
    exit 0
}

# ---------- input validation ----------
if (-not $ImagePath -or -not (Test-Path -LiteralPath $ImagePath)) {
    Write-Error "Image not found: '$ImagePath'. Pass a path to a png/jpg/jpeg/bmp/gif/tiff file."
    exit 1
}
$fullPath = (Resolve-Path -LiteralPath $ImagePath).Path

# ---------- detect Tesseract (supplementary English engine) ----------
# Tesseract eng reads Latin far more accurately than the Chinese Windows
# engine, so when it is present we let it own English and keep Windows OCR
# for Chinese only.
$tessPath = $null
$tessHasEng = $false
if (-not $NoTesseract) {
    $tessCmd = Get-Command tesseract -ErrorAction SilentlyContinue
    if ($tessCmd) { $tessPath = $tessCmd.Source }
    else {
        foreach ($p in @("$env:ProgramFiles\Tesseract-OCR\tesseract.exe", "$env:LOCALAPPDATA\Tesseract-OCR\tesseract.exe", "$env:LOCALAPPDATA\Programs\Tesseract-OCR\tesseract.exe", "$env:ProgramFiles(x86)\Tesseract-OCR\tesseract.exe")) {
            if ($p -and (Test-Path $p)) { $tessPath = $p; break }
        }
    }
    if ($tessPath) {
        # tesseract writes harmless warnings to stderr; with EAP=Stop, PS 5.1
        # promotes those to terminating errors, so run native calls with EAP
        # temporarily Continue.
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        $tessLangs = @(& $tessPath --list-langs 2>$null)
        $ErrorActionPreference = $prevEap
        $tessHasEng = ($tessLangs -match '^eng$').Count -gt 0
    }
}

# ---------- select OCR engines ----------
$available = @([Windows.Media.Ocr.OcrEngine]::AvailableRecognizerLanguages)
$availableTags = @($available | ForEach-Object { $_.LanguageTag })

$requested = @()
if ($Language) { $requested = @($Language -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
if ($requested.Count -eq 0) {
    # auto mode: when Tesseract eng is present it owns English, so use only
    # Chinese-capable Windows engines -- an English Windows engine garbles
    # CJK into broad spans that corrupt the word merge.
    if ($tessHasEng) { $requested = @($availableTags | Where-Object { $_ -match 'Hans|Hant' }) }
    else { $requested = @($availableTags) }
}

$engines = @()   # @{ Tag; Engine }
foreach ($tag in $requested) {
    $lang = $available | Where-Object { $_.LanguageTag -eq $tag } | Select-Object -First 1
    if ($lang) {
        $eng = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($lang)
        if ($eng) { $engines += @{ Tag = $tag; Engine = $eng } }
    }
}

if ($engines.Count -eq 0) {
    $msg = "No usable OCR language. Requested: '$Language'. Installed: '$($availableTags -join ', ')'."
    if (-not ($requested -contains 'en-US') -and $availableTags -notcontains 'en-US') {
        $msg += "`nEnglish (en-US) OCR is not installed. To install, run ELEVATED PowerShell:" +
                "`n   Add-WindowsCapability -Online -Name 'Language.OCR~~~en-US~0.0.1.0'" +
                "`nor use the bundled helper:  powershell -File install-languages.ps1  (will prompt UAC)."
    }
    Write-Error $msg
    exit 2
}

# ---------- decode image (downscale if larger than engine limit) ----------
try {
    $file = Await ([Windows.Storage.StorageFile]::GetFileFromPathAsync($fullPath)) ([Windows.Storage.StorageFile])
    $stream = Await ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
    $decoder = Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
} catch {
    Write-Error "Could not decode image '$ImagePath': $($_.Exception.Message)"
    exit 3
}

$maxDim = [Windows.Media.Ocr.OcrEngine]::MaxImageDimension
$scale = [Math]::Min(1.0, $maxDim / [Math]::Max($decoder.PixelWidth, $decoder.PixelHeight))
if ($scale -lt 1.0) {
    $t = New-Object Windows.Graphics.Imaging.BitmapTransform
    $t.ScaledWidth = [uint32][Math]::Max(1, [int][Math]::Floor($decoder.PixelWidth * $scale))
    $t.ScaledHeight = [uint32][Math]::Max(1, [int][Math]::Floor($decoder.PixelHeight * $scale))
    $bitmap = Await ($decoder.GetSoftwareBitmapAsync(
        [Windows.Graphics.Imaging.BitmapPixelFormat]::Bgra8,
        [Windows.Graphics.Imaging.BitmapAlphaMode]::Premultiplied,
        $t,
        [Windows.Graphics.Imaging.ExifOrientationMode]::IgnoreExifOrientation,
        [Windows.Graphics.Imaging.ColorManagementMode]::DoNotColorManage)) ([Windows.Graphics.Imaging.SoftwareBitmap])
} else {
    $bitmap = Await ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
}
$imgWidth = [double]$decoder.PixelWidth
$imgHeight = [double]$decoder.PixelHeight

# ---------- run one engine; returns line objects ----------
function Invoke-Ocr($eng, $bmp) {
    $lines = New-Object System.Collections.ArrayList
    try {
        $result = Await ($eng.Engine.RecognizeAsync($bmp)) ([Windows.Media.Ocr.OcrResult])
        foreach ($ocLine in @($result.Lines)) {
            $words = New-Object System.Collections.ArrayList
            foreach ($ocWord in @($ocLine.Words)) {
                $r = $ocWord.BoundingRect
                [void]$words.Add([PSCustomObject]@{
                    Text = [string]$ocWord.Text
                    X = [double]$r.X; Y = [double]$r.Y
                    W = [double]$r.Width; H = [double]$r.Height
                })
            }
            if ($words.Count -gt 0) {
                $lineText = (($ocLine.Words | ForEach-Object { $_.Text }) -join '')
                $minX = ($words | Measure-Object -Property X -Minimum).Minimum
                $minY = ($words | Measure-Object -Property Y -Minimum).Minimum
                $maxX = ($words | ForEach-Object { $_.X + $_.W } | Measure-Object -Maximum).Maximum
                $maxY = ($words | ForEach-Object { $_.Y + $_.H } | Measure-Object -Maximum).Maximum
                [void]$lines.Add([PSCustomObject]@{
                    Lang = $eng.Tag
                    Text = $lineText
                    X = $minX; Y = $minY; W = $maxX - $minX; H = $maxY - $minY
                    Words = $words
                })
            }
        }
    } catch {
        Write-Warning "OCR failed for '$($eng.Tag)': $($_.Exception.Message)"
    }
    return $lines
}

# ---------- collect words from Windows OCR engines ----------
$winWords = New-Object System.Collections.ArrayList
foreach ($eng in $engines) {
    foreach ($ln in (Invoke-Ocr $eng $bitmap)) {
        foreach ($w in $ln.Words) {
            [void]$winWords.Add([PSCustomObject]@{
                Text = $w.Text; X = $w.X; Y = $w.Y; W = $w.W; H = $w.H; Lang = $eng.Tag
            })
        }
    }
}

# A Windows engine for another script (e.g. en-US) sometimes emits one
# garbage word spanning a whole CJK run; that word would bridge-separate
# CJK clusters. Drop any non-Chinese word that overlaps two or more
# Chinese words -- its genuine English readings overlap at most one.
$filteredWin = New-Object System.Collections.ArrayList
foreach ($ww in $winWords) {
    if ($ww.Lang -match 'Hans|Hant') { [void]$filteredWin.Add($ww); continue }
    $cjkHits = 0
    foreach ($cc in $winWords) {
        if ($cc.Lang -match 'Hans|Hant' -and (Test-IsCJK $cc.Text) -and (Test-WordOverlap $cc $ww)) {
            $cjkHits++
            if ($cjkHits -ge 2) { break }
        }
    }
    if ($cjkHits -lt 2) { [void]$filteredWin.Add($ww) }
}
$winWords = $filteredWin

# ---------- Tesseract as a supplementary engine ----------
# Tesseract's eng model reads Latin text far more accurately than the
# Chinese Windows-OCR engine reads English. We only keep tesseract words
# that overlap a word the Windows engine detected (Windows OCR is a
# reliable "there is text here" detector even when it misreads letters)
# or that carry very high confidence -- so stray artifacts on blank
# images never become output.
$tessUsed = $false
if ($tessPath -and $tessHasEng) {
    try {
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        $tsvRows = @(& $tessPath $fullPath stdout tsv 2>$null)
        $ErrorActionPreference = $prevEap
            $tessWords = New-Object System.Collections.ArrayList
            foreach ($row in $tsvRows) {
                if ($row -match '^5\t') {   # word-level TSV rows
                    $f = $row -split "`t"
                    if ($f.Count -ge 12 -and $f[11] -and $f[11].Trim().Length -gt 0) {
                        [void]$tessWords.Add([PSCustomObject]@{
                            Text = [string]$f[11]
                            X = [double]$f[6]; Y = [double]$f[7]
                            W = [double]$f[8]; H = [double]$f[9]
                            Conf = [double]$f[10]; Lang = 'tesseract'
                        })
                    }
                }
            }
            # Keep a tesseract word only if it is confident enough AND
            # overlaps a word the Windows engine detected. Windows OCR is
            # the conservative "there is text here" detector, so tesseract
            # can never introduce text on an image Windows found empty.
            # (Filtering low-confidence words before clustering also stops
            # tesseract's giant CJK-garbage words from merging whole lines.)
            # Confidence floor for tesseract words. Genuine Latin reads at
            # ~90+, while garbage produced over CJK spans usually sits below
            # ~80; 75 keeps real English words while filtering the bridging
            # garbage that would otherwise fuse adjacent CJK characters into
            # one cluster.
            $keptTess = New-Object System.Collections.ArrayList
            foreach ($tw in $tessWords) {
                if ($tw.Conf -lt 75) { continue }
                $overlaps = $false
                foreach ($ww in $winWords) { if (Test-WordOverlap $ww $tw) { $overlaps = $true; break } }
                if ($overlaps) { [void]$keptTess.Add($tw) }
            }
            foreach ($tw in $keptTess) { [void]$winWords.Add($tw) }
            $tessUsed = ($keptTess.Count -gt 0)
        } catch {
            Write-Warning "Tesseract OCR failed: $($_.Exception.Message)"
        }
}

$allWords = $winWords

function Get-XOverlap($a, $b) {
    return [Math]::Max(0, [Math]::Min($a.X + $a.W, $b.X + $b.W) - [Math]::Max($a.X, $b.X))
}

# Cluster words into visual lines by Y proximity (engines may differ by a
# pixel or two on the same line, so require strong vertical overlap).
$sortedWords = @($allWords | Sort-Object { $_.Y }, { $_.X })
$wordLines = New-Object System.Collections.ArrayList   # each element: ArrayList of words
$curLine = New-Object System.Collections.ArrayList
$lineTop = 0.0; $lineBot = 0.0
foreach ($w in $sortedWords) {
    if ($curLine.Count -eq 0) {
        [void]$curLine.Add($w); $lineTop = $w.Y; $lineBot = $w.Y + $w.H; continue
    }
    $wTop = $w.Y; $wBot = $w.Y + $w.H
    $lineH = $lineBot - $lineTop
    $minH = [Math]::Min($lineH, $wBot - $wTop)
    $overlap = [Math]::Max(0, [Math]::Min($lineBot, $wBot) - [Math]::Max($lineTop, $wTop))
    if ($minH -gt 0 -and ($overlap / $minH) -ge 0.5) {
        [void]$curLine.Add($w)
        if ($wTop -lt $lineTop) { $lineTop = $wTop }
        if ($wBot -gt $lineBot) { $lineBot = $wBot }
    } else {
        [void]$wordLines.Add($curLine)
        $curLine = New-Object System.Collections.ArrayList
        [void]$curLine.Add($w); $lineTop = $wTop; $lineBot = $wBot
    }
}
if ($curLine.Count -gt 0) { [void]$wordLines.Add($curLine) }

# Within each line, cluster words from different engines that overlap in X
# (same visual span) and keep the most accurate candidate for that span.
function Select-BestWord($candidates, $lineRatio) {
    # Engines that read Latin: Tesseract eng (with a confidence gate) and
    # any non-Chinese Windows engine (e.g. en-US). They beat a Chinese
    # candidate when the cluster is really a mangled Latin word -- the
    # Chinese engine splits/hallucinates inside English ("Beijing" ->
    # "Be"+<cjk>+"ing") -- which shows up as the Chinese candidates not
    # all being CJK.
    $latinReaders = @($candidates | Where-Object {
        ($_.Lang -eq 'tesseract' -and $_.Conf -ge 75) -or
        ($_.Lang -ne 'tesseract' -and $_.Lang -notmatch 'Hans|Hant')
    })
    if ($latinReaders.Count -gt 0) {
        $zhOthers = @($candidates | Where-Object { $_.Lang -match 'Hans|Hant' })
        $zhAllCjk = $true
        if ($zhOthers.Count -eq 0) { $zhAllCjk = $false }
        else {
            foreach ($oc in $zhOthers) { if (-not (Test-IsCJK $oc.Text)) { $zhAllCjk = $false; break } }
        }
        if (-not $zhAllCjk) { return $latinReaders[0] }
        # All Chinese candidates are CJK, so the span may be genuine
        # Chinese. Only override when the line is almost entirely Latin AND
        # Tesseract is very confident -- then the lone CJK glyph is itself
        # a hallucination ("to" -> a lone CJK glyph).
        $hiTess = @($latinReaders | Where-Object { $_.Lang -eq 'tesseract' -and $_.Conf -ge 90 })
        if ($hiTess.Count -gt 0 -and $lineRatio -lt 0.15) { return $hiTess[0] }
    }
    # Genuine CJK is authoritative (only a Chinese engine produces CJK).
    $cjk = @($candidates | Where-Object { Test-IsCJK $_.Text })
    if ($cjk.Count -gt 0) { return $cjk[0] }
    $tess = @($candidates | Where-Object { $_.Lang -eq 'tesseract' })
    if ($tess.Count -gt 0) { return $tess[0] }
    $latin = @($candidates | Where-Object { $_.Lang -notmatch 'Hans|Hant' })
    if ($latin.Count -gt 0) { return $latin[0] }
    return $candidates[0]
}

$merged = New-Object System.Collections.ArrayList   # line objects: {X,Y,W,H,Words}
foreach ($wLine in $wordLines) {
    $sw = @($wLine | Sort-Object { $_.X })
    $clusters = New-Object System.Collections.ArrayList
    $curCluster = New-Object System.Collections.ArrayList
    foreach ($w in $sw) {
        $join = $false
        if ($curCluster.Count -gt 0) {
            foreach ($member in $curCluster) {
                if ((Get-XOverlap $member $w) -gt 0) { $join = $true; break }
            }
        }
        if ($join) { [void]$curCluster.Add($w) }
        else {
            if ($curCluster.Count -gt 0) { [void]$clusters.Add($curCluster) }
            $curCluster = New-Object System.Collections.ArrayList
            [void]$curCluster.Add($w)
        }
    }
    if ($curCluster.Count -gt 0) { [void]$clusters.Add($curCluster) }

    # CJK ratio among the Windows-engine words in this line, used to tell
    # a genuine CJK word from a hallucinated glyph inside English text.
    $winText = (($wLine | Where-Object { $_.Lang -ne 'tesseract' } | ForEach-Object { $_.Text }) -join '')
    $lineRatio = Get-CjkRatio $winText

    $mergedWords = New-Object System.Collections.ArrayList
    foreach ($cl in $clusters) {
        [void]$mergedWords.Add((Select-BestWord @($cl) $lineRatio))
    }
    if ($mergedWords.Count -gt 0) {
        $minX = ($mergedWords | Measure-Object -Property X -Minimum).Minimum
        $minY = ($mergedWords | Measure-Object -Property Y -Minimum).Minimum
        $maxX = ($mergedWords | ForEach-Object { $_.X + $_.W } | Measure-Object -Maximum).Maximum
        $maxY = ($mergedWords | ForEach-Object { $_.Y + $_.H } | Measure-Object -Maximum).Maximum
        [void]$merged.Add([PSCustomObject]@{
            X = $minX; Y = $minY; W = $maxX - $minX; H = $maxY - $minY
            Words = $mergedWords
        })
    }
}

$detected = ($merged.Count -gt 0)

# ---------- reconstruct layout ----------
# Global left margin and an average character width turn pixel offsets
# into spaces, preserving indentation and column structure.
$globalMinX = 0.0; $charW = 1.0
if ($detected) {
    $globalMinX = ($merged | Measure-Object -Property X -Minimum).Minimum
    $cwSum = 0.0; $cwCnt = 0
    foreach ($ln in $merged) {
        foreach ($w in $ln.Words) {
            $len = [Math]::Max(1, $w.Text.Length)
            $cwSum += ($w.W / $len); $cwCnt++
        }
    }
    if ($cwCnt -gt 0) { $charW = $cwSum / $cwCnt }
}

function Format-Layout([System.Collections.IList]$lines, $baseX, $cw) {
    $sb = New-Object System.Text.StringBuilder
    for ($k = 0; $k -lt $lines.Count; $k++) {
        $line = $lines[$k]
        $words = @($line.Words | Sort-Object { $_.X })
        # indentation: offset from the global left margin, measured in the
        # line's own character width so mixed font sizes stay proportional
        $lineCW = $cw; $lcwSum = 0.0; $lcwCnt = 0
        foreach ($lw in $words) {
            $llen = [Math]::Max(1, $lw.Text.Length)
            $lcwSum += ($lw.W / $llen); $lcwCnt++
        }
        if ($lcwCnt -gt 0) { $lineCW = $lcwSum / $lcwCnt }
        $indent = 0
        if ($lineCW -gt 0) { $indent = [int][Math]::Round(($words[0].X - $baseX) / $lineCW) }
        if ($indent -lt 0) { $indent = 0 }
        if ($indent -gt 40) { $indent = 40 }
        if ($indent -gt 0) { [void]$sb.Append((' ' * $indent)) }
        for ($w = 0; $w -lt $words.Count; $w++) {
            $cur = $words[$w]
            if ($w -gt 0) {
                $prev = $words[$w - 1]
                # CJK is set solid (no space between Han characters, nor
                # between Han and Latin). Latin/digit gaps get spacing
                # proportional to the pixel gap so justified or tabular
                # text keeps its horizontal structure.
                if (-not (Test-IsCJK $prev.Text) -and -not (Test-IsCJK $cur.Text)) {
                    $gap = $cur.X - ($prev.X + $prev.W)
                    $cwLocal = $prev.W / [Math]::Max(1, $prev.Text.Length)
                    $n = 1
                    if ($cwLocal -gt 0) { $n = [int][Math]::Round($gap / $cwLocal) }
                    if ($n -lt 1) { $n = 1 }
                    if ($n -gt 8) { $n = 8 }
                    [void]$sb.Append((' ' * $n))
                }
            }
            [void]$sb.Append($cur.Text)
        }
        if ($k -lt $lines.Count - 1) { [void]$sb.AppendLine() }
    }
    return $sb.ToString()
}

$layoutText = ""
if ($detected) { $layoutText = Format-Layout $merged $globalMinX $charW }

# ---------- emit result ----------
$langList = @($engines | ForEach-Object { $_.Tag })
if ($tessUsed) { $langList += 'tesseract-eng' }

if ($Mode -eq 'text') {
    if ($detected) { $result = $layoutText } else { $result = "NO_TEXT_FOUND" }
} else {
    $result = @{
        source        = $fullPath
        ocr_engine    = "Windows.Media.Ocr" + $(if ($tessUsed) { " + Tesseract" } else { "" })
        languages     = $langList
        image         = @{ width = $imgWidth; height = $imgHeight }
        text_detected = $detected
        lines         = @($merged | ForEach-Object {
            @{
                text  = (($_.Words | ForEach-Object { $_.Text }) -join '')
                x     = $_.X; y = $_.Y; width = $_.W; height = $_.H
                words = @($_.Words | ForEach-Object {
                    @{ text = $_.Text; x = $_.X; y = $_.Y; width = $_.W; height = $_.H; lang = $_.Lang }
                })
            }
        })
        layout_text   = $layoutText
    } | ConvertTo-Json -Depth 6
}

if ($OutFile) { $result | Out-File -FilePath $OutFile -Encoding utf8 }
else { Write-Output $result }
exit 0
