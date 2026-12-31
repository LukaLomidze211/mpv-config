#Requires AutoHotkey v2.0
#SingleInstance Force
; Optional: Ctrl+Space from anywhere opens the mpv home screen (Continue Watching / Library / Streams).
; Needs AutoHotkey v2 (autohotkey.com). Double-click this file to run it; to start it with Windows,
; put a shortcut to it in shell:startup (Win+R, type shell:startup, Enter).
; If mpv.exe isn't on your PATH, write its full path below, e.g. MPV := "C:\mpv\mpv.exe"
MPV := "mpv.exe"

^Space:: {
    ids := WinGetList("ahk_exe mpv.exe ahk_class mpv")   ; front-most first
    if ids.Length = 0 {
        try Run('"' MPV '" --force-window=yes --idle=once --script-opts=lastwatched-autoplay=yes')
        catch
            MsgBox("Couldn't start mpv. Open this file in Notepad and set MPV to the full path of mpv.exe.")
        return
    }
    win := "ahk_id " ids[1]
    if !WinActive(win) {
        WinActivate(win)
        WinWaitActive(win, , 1)
    }
    Send("^h")          ; mpv: Ctrl+H = the home screen
    KeyWait("Space")
}
