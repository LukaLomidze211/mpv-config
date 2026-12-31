# Live Twitch chat for mpv (read-only, anonymous). Started by scripts/twitchchat.lua.
# Writes one line per message to $Out:  M<TAB>color<TAB>name<TAB>emotes<TAB>badges<TAB>text   /  S<TAB>status
# and for subs, gift subs, resubs (streaks), raids, announcements, watch streaks, cheers, highlighted messages:
#   N<TAB>kind<TAB>system text<TAB>color<TAB>name<TAB>emotes<TAB>badges<TAB>text (text may be empty)
param([string]$Channel, [string]$Out, [int]$MpvPid)
$utf8 = New-Object System.Text.UTF8Encoding($false)
function Emit([string]$s) { try { [IO.File]::AppendAllText($Out, $s + "`n", $utf8) } catch {} }
# runs while mpv is open AND the chat still wants this channel ($Out.run is removed when mpv
# switches to another file / back to live - otherwise an old copy kept posting = every message twice)
function Alive { return (Test-Path -LiteralPath ($Out + '.run')) -and [bool](Get-Process -Id $MpvPid -ErrorAction SilentlyContinue) }

while (Alive) {
    try {
        $client = New-Object Net.Sockets.TcpClient('irc.chat.twitch.tv', 6667)
        $stream = $client.GetStream()
        $reader = New-Object IO.StreamReader($stream, $utf8)
        $writer = New-Object IO.StreamWriter($stream, $utf8)
        $writer.NewLine = "`r`n"; $writer.AutoFlush = $true
        $writer.WriteLine('CAP REQ :twitch.tv/tags')
        $writer.WriteLine('PASS SCHMOOPIIE')
        $writer.WriteLine('NICK justinfan' + (Get-Random -Minimum 10000 -Maximum 99999))
        $writer.WriteLine('JOIN #' + $Channel)
        Emit ("S`tConnected to " + $Channel)
        $task = $null
        while ($true) {
            if ($null -eq $task) { $task = $reader.ReadLineAsync() }
            if (-not $task.Wait(1000)) { if (-not (Alive)) { exit }; continue }
            $line = $task.Result; $task = $null
            if ($null -eq $line) { break }
            if ($line.StartsWith('PING')) { $writer.WriteLine('PONG' + $line.Substring(4)); continue }
            $u = [regex]::Match($line, '^@(\S+) :\S+ USERNOTICE #\S+(?: :(.*))?$')
            if ($u.Success) {
                if (-not (Test-Path -LiteralPath ($Out + '.run'))) { exit }
                $tags = @{}
                foreach ($kv in $u.Groups[1].Value.Split(';')) { $p = $kv.Split('=', 2); if ($p.Count -eq 2) { $tags[$p[0]] = $p[1] } }
                $kind = $tags['msg-id']
                # the single gifts of a gift bomb ("X is gifting 20 subs") are left out: the bomb line says it
                if ($kind -eq 'subgift' -and $tags['msg-param-community-gift-id']) { continue }
                $sys = $tags['system-msg']; if (-not $sys) { $sys = '' }
                $sys = $sys.Replace('\s', ' ').Replace('\:', ';').Replace('\\', '\') -replace "[\t\r\n]", ' '
                $name = $tags['display-name']; if (-not $name) { $name = $tags['login'] }
                $text = $u.Groups[2].Value -replace "[\t\r\n]", ' '
                if (-not $sys -and -not $text) { continue }
                Emit ("N`t" + $kind + "`t" + $sys + "`t" + $tags['color'] + "`t" + $name + "`t" + $tags['emotes'] + "`t" + $tags['badges'] + "`t" + $text)
                continue
            }
            $m = [regex]::Match($line, '^@(\S+) :(\w+)!\S+ PRIVMSG #\S+ :(.*)$')
            if (-not $m.Success) { continue }
            $tags = @{}
            foreach ($kv in $m.Groups[1].Value.Split(';')) { $p = $kv.Split('=', 2); if ($p.Count -eq 2) { $tags[$p[0]] = $p[1] } }
            $name = $tags['display-name']; if (-not $name) { $name = $m.Groups[2].Value }
            $text = $m.Groups[3].Value
            $a = [regex]::Match($text, "^\x01ACTION (.*)\x01$"); if ($a.Success) { $text = $a.Groups[1].Value }
            $text = $text -replace "[\t\r\n]", ' '
            if (-not (Test-Path -LiteralPath ($Out + '.run'))) { exit }
            # cheers and "highlight my message" are shown highlighted too
            if ($tags['bits']) {
                Emit ("N`tcheer`t" + $name + " cheered " + $tags['bits'] + " bits`t" + $tags['color'] + "`t" + $name + "`t" + $tags['emotes'] + "`t" + $tags['badges'] + "`t" + $text)
                continue
            }
            if ($tags['msg-id'] -eq 'highlighted-message') {
                Emit ("N`thighlight`tHighlighted message`t" + $tags['color'] + "`t" + $name + "`t" + $tags['emotes'] + "`t" + $tags['badges'] + "`t" + $text)
                continue
            }
            Emit ("M`t" + $tags['color'] + "`t" + $name + "`t" + $tags['emotes'] + "`t" + $tags['badges'] + "`t" + $text)
        }
    } catch {}
    try { $client.Close() } catch {}
    if (-not (Alive)) { exit }
    Emit "S`tReconnecting..."
    Start-Sleep -Seconds 3
}
