# Makes an ALL CAPITALS copy of a subtitle file (text only: styling tags, line breaks are kept).
# Used by scripts/subcaps.lua.  subcaps.ps1 <in> <out>
param([string]$In, [string]$Out)
$bytes = [IO.File]::ReadAllBytes($In)
# UTF-8 (with or without BOM); otherwise the Windows code page
$utf8 = New-Object System.Text.UTF8Encoding($false, $true)
try { $text = $utf8.GetString($bytes) } catch { $text = [Text.Encoding]::Default.GetString($bytes) }
$text = $text.TrimStart([char]0xFEFF)
$culture = [Globalization.CultureInfo]::InvariantCulture
$up = [Text.RegularExpressions.MatchEvaluator] { param($m) $v = $m.Value; if ($v.StartsWith('{') -or $v.StartsWith('\') -or $v.StartsWith('<')) { $v } else { $v.ToUpper($culture) } }
$isAss = $In -match '\.(ass|ssa)$'
$lines = $text -split "`r?`n"
for ($i = 0; $i -lt $lines.Count; $i++) {
    $l = $lines[$i]
    if ($isAss) {
        if ($l -match '^(Dialogue:(?:[^,]*,){9})(.*)$') {
            $lines[$i] = $Matches[1] + [regex]::Replace($Matches[2], '\{[^}]*\}|\\[Nnh]|[^{\\]+|\\', $up)
        }
    } else {
        if ($l -match '^\s*\d+\s*$' -or $l -match '-->' -or $l -match '^WEBVTT' -or $l -match '^(NOTE|STYLE|REGION)\b') { continue }
        $lines[$i] = [regex]::Replace($l, '<[^>]*>|\{[^}]*\}|[^<{]+|[<{]', $up)
    }
}
[IO.File]::WriteAllText($Out, ($lines -join "`r`n"), (New-Object System.Text.UTF8Encoding($true)))
