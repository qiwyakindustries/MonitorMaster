#Requires AutoHotkey v2.0
#SingleInstance Off   ; OnlyOneCopy below does this job
Persistent

;@Ahk2Exe-SetName Monitor Master
;@Ahk2Exe-SetDescription Monitor Master
;@Ahk2Exe-SetVersion 0.9.9
;@Ahk2Exe-SetCopyright Monitor Master contributors (MIT License)
;@Ahk2Exe-SetOrigFilename MonitorMaster.exe
appVersion := "0.9.9"   ; keep the same as SetVersion above

; Monitor Master: a small control panel for each monitor on its own:
; black it out, put it in standby, set brightness, contrast and blue light, switch its input,
; turn it off on a timer, and see or change its refresh rate and HDR.
;   Win+Ctrl+Shift+Q  black out / restore every monitor
;   Win+Ctrl+Shift+W  put every monitor in standby / wake them all
;   Ctrl+Alt+M        open the panel
;   Ctrl+Alt+1 ... 9  black out / restore that monitor
;   Ctrl+Alt+Shift+1 ... 9  put that monitor in standby / wake it
;   Ctrl+Alt+B        black out / restore the monitor the mouse is on
;   Ctrl+Alt+0        restore every monitor
; Clicking a blacked-out monitor also restores it. Restoring wakes a monitor from standby.

startedFrom := FileGetTime(A_ScriptFullPath)   ; to notice when the file has been updated since
showMessage := DllCall("RegisterWindowMessage", "str", "MonitorMasterShow", "uint")
OnlyOneCopy()

; Use real pixels, so monitors with different scaling are covered fully
DllCall("SetThreadDpiAwarenessContext", "ptr", -3, "ptr")
CoordMode "Mouse", "Screen"

; Settings live in the user's own folder, so the app works from any location
settingsFile := A_AppData "\MonitorMaster\settings.ini"
DirCreate A_AppData "\MonitorMaster"
; Bring over settings from when the app was called Blackout Monitors
if !FileExist(settingsFile)
    for old in [A_AppData "\BlackoutMonitors\settings.ini", A_ScriptDir "\BlackoutMonitors.ini"]
        if FileExist(old) {
            FileCopy old, settingsFile
            break
        }
if (!A_IsCompiled && FileExist(A_ScriptDir "\assets\icon.ico"))
    TraySetIcon A_ScriptDir "\assets\icon.ico"
startupLink  := A_Startup "\Monitor Master.lnk"
if FileExist(A_Startup "\Blackout Monitors.lnk") {
    FileDelete A_Startup "\Blackout Monitors.lnk"
    FileCreateShortcut A_ScriptFullPath, startupLink, A_ScriptDir, "/tray"
}
maxMinutes   := 600
minDimLevel  := 20   ; software dimming never goes darker than this

; Standard input codes. Used for names, and as the list when a monitor doesn't report its own
inputNames  := Map(0x01, "VGA 1", 0x02, "VGA 2", 0x03, "DVI 1", 0x04, "DVI 2"
    , 0x0F, "DisplayPort 1", 0x10, "DisplayPort 2", 0x11, "HDMI 1", 0x12, "HDMI 2", 0x1B, "USB-C")
commonInputs := [0x0F, 0x10, 0x11, 0x12, 0x1B]

covers   := Map()   ; monitor number -> black window
buttons  := Map()   ; monitor number -> its button on the panel
autoMins := Map()   ; monitor number -> minutes until automatic blackout
useSleep := Map()   ; monitor number -> timer uses standby instead of black
asleep   := Map()   ; monitor number -> true while in standby
endsAt   := Map()   ; monitor number -> when its one-time countdown runs out
lastUsed := Map()   ; monitor number -> when it was last in use
cards    := Map()   ; monitor number -> its other controls
handles  := Map()   ; monitor number -> handle for talking to the monitor itself
dims     := Map()   ; monitor number -> see-through dark window (software dimming)
dimLevel := Map()   ; monitor number -> software brightness, 100 = off
warmth   := Map()   ; monitor number -> blue light filter strength, 0 = off
ramps    := Map()   ; display name -> its color curve before the filter was used
found    := Map()   ; monitor number -> what the monitor said it supports
panel    := ""
cardW := 380, cardH := 388, cardGap := 14, topBar := 64, bottomWide := 48     ; room under the sections when they are side by side
bottomTall := 114    ; and in one column, where the help text goes there too
barW     := Ceil(SysGet(2) * 96 / A_ScreenDPI)   ; width of a scroll bar
places   := []      ; every control on the panel, with its spot inside its section
columns  := 0       ; how many monitor sections are next to each other right now
scrollY  := 0, scrollMax := 0
wakeOn   := Integer(IniRead(settingsFile, "Panel", "Wake", 1))   ; wake from standby for the mouse or an alarm
wake     := {quietUntil: 0, active: 0, x: 0, y: 0, lastX: 0, lastY: 0, moved: 0}
popups   := Map()   ; window -> when it was first seen, 0 = leave it alone
helpWin  := ""      ; the list of shortcuts, while it is open
panelPos := ""      ; where the panel was before it was rebuilt
sized    := false   ; true once the panel has been given its size and place
fadeMinutes  := 10   ; the scheduled blue light filter comes and goes over this long
previewUntil := 0    ; show the filter at full strength until then, while its slider is moved
schedule := {on: Integer(IniRead(settingsFile, "Schedule", "On", 0))
    , from: Integer(IniRead(settingsFile, "Schedule", "From", 20 * 60))   ; minutes after midnight
    , to: Integer(IniRead(settingsFile, "Schedule", "To", 7 * 60))}
darkMode := Integer(IniRead(settingsFile, "Panel", "Dark", !WindowsUsesLight()))

DllCall("LoadLibrary", "str", "dxva2", "ptr")
OnExit CleanUp

Loop 9 {
    Hotkey "^!" A_Index, (key) => (Toggle(Integer(SubStr(key, -1))), KeyWait(SubStr(key, -1)))
    Hotkey "^!+" A_Index, (key) => (StandbyKey(Integer(SubStr(key, -1))), KeyWait(SubStr(key, -1)))
}
Hotkey "^!b", (*) => Toggle(MonitorUnderMouse())
Hotkey "^!0", (*) => RestoreAll()
Hotkey "#^+q", (*) => (ToggleAll(), KeyWait("q"))          ; KeyWait: holding the keys counts once
Hotkey "#^+w", (*) => (ToggleStandbyAll(), KeyWait("w"))
Hotkey "^!m", (*) => ShowPanel()

A_IconTip := "Monitor Master " appVersion
A_TrayMenu.Delete()
A_TrayMenu.Add("Open panel", (*) => ShowPanel())
A_TrayMenu.Add("Black out all monitors", (*) => BlackOutAll())
A_TrayMenu.Add("Put all monitors in standby", (*) => StandByAll())
A_TrayMenu.Add("Restore all monitors", (*) => RestoreAll())
A_TrayMenu.Add()
A_TrayMenu.Add("Quit", (*) => ExitApp())
A_TrayMenu.Default := "Open panel"
A_TrayMenu.ClickCount := 1

OnMessage 0x201, CoverClicked                              ; left mouse button
OnMessage 0x115, ScrollBarUsed                            ; scroll bar
OnMessage 0x20A, WheelTurned                              ; mouse wheel
OnMessage 0x232, SaveSize                                 ; finished dragging the window or its edge
OnMessage 0x200, ShowTip                                  ; mouse moved over the panel
OnMessage 0x7E, DisplayChanged                            ; monitor plugged / unplugged

BuildPanel()
if !(A_Args.Length && A_Args[1] = "/tray")
    ShowPanel()
SetTimer CheckIdle, 1000
OnMessage showMessage, AskedToShow   ; from here on, a second copy can ask for the panel
SetTimer KeepWarmth, 30000

; Opening the app while it is running just shows the panel that is already there, which is
; much faster than starting again. A copy from another folder, an older version, or a file
; that has changed since it was started is closed and replaced by this one
OnlyOneCopy() {
    ; Copies started at the same moment take turns here
    turn := DllCall("CreateMutex", "ptr", 0, "int", false, "str", "MonitorMasterStarting", "ptr")
    DllCall("WaitForSingleObject", "ptr", turn, "uint", 10000)
    DetectHiddenWindows true
    for hwnd in WinGetList("ahk_class AutoHotkey") {
        try {
            title := WinGetTitle(hwnd)
            if (hwnd = A_ScriptHwnd || !(title ~= "i)(MonitorMaster|BlackoutMonitors)[^\\]*\.(exe|ahk)( - AutoHotkey|$)"))
                continue
            pid := WinGetPID(hwnd)
            if (RegExReplace(title, " - AutoHotkey v[\d.]+$") = A_ScriptFullPath && AskToShow(hwnd, pid))
                ExitApp
            PostMessage 0x10, 0, 0, , hwnd   ; ask it to quit, so it restores the screens first
            if !WinWaitClose(hwnd, , 4)
                ProcessClose pid
        }
    }
    DetectHiddenWindows false
    DllCall("ReleaseMutex", "ptr", turn), DllCall("CloseHandle", "ptr", turn)
}

; True if the running copy is up to date and has shown its panel
AskToShow(hwnd, pid) {
    DllCall("AllowSetForegroundWindow", "uint", pid)   ; let it come to the front
    show := !(A_Args.Length && A_Args[1] = "/tray")
    Loop 10 {   ; it may be busy, or still starting
        answer := 0
        try answer := SendMessage(showMessage, show, 0, , hwnd, , , , 1000)
        if answer
            return answer = 1
        Sleep 200
    }
    return false
}

; The running copy's side of that question: 1 = done, 2 = my file has changed, replace me
AskedToShow(show, *) {
    try changed := FileGetTime(A_ScriptFullPath) != startedFrom
    catch
        changed := true
    if changed
        return 2
    if show
        SetTimer ShowPanel, -1
    return 1
}

; ---------- Panel ----------

BuildPanel() {
    global panel, places, columns, scrollY, panelPos, sized
    if panel {
        if sized {
            WinGetPos &x, &y, , , panel.Hwnd
            if (WinGetMinMax(panel.Hwnd) != -1)
                panelPos := {x: x, y: y}
        }
        CloseHelp()
        panel.Destroy()
    }
    CloseHandles()
    found.Clear(), buttons.Clear(), cards.Clear()
    places := [], columns := 0, scrollY := 0, sized := false
    count := MonitorGetCount()
    ; 0x200000 = can have a vertical scroll bar
    panel := Gui("+Resize +0x200000 +MinSize" cardW + 40 + barW "x300", "Monitor Master")
    panel.SetFont("s10", "Segoe UI")

    ; Everything is first made in one column. Arrange then moves each section to its spot
    panel.SetFont("s9")
    all := panel.AddButton("x20 y16 w78 h34", "Black out all")
    all.tip := "Win+Ctrl+Shift+Q"
    all.OnEvent("Click", (*) => BlackOutAll())
    rest := panel.AddButton("x102 yp w70 h34", "Standby all")
    rest.tip := "Win+Ctrl+Shift+W`nTurn every monitor off to save power.`nAny that can't do standby are blacked out instead"
    rest.OnEvent("Click", (*) => StandByAll())
    panel.AddButton("x176 yp w70 h34", "Restore all").OnEvent("Click", (*) => RestoreAll())
    identify := panel.AddButton("x250 yp w50 h34", "Identify")
    identify.tip := "Show each monitor's number on its screen"
    identify.OnEvent("Click", (*) => ShowNumbers())
    Remember("top", 20, 0)

    panel.SetFont("s12", "Segoe UI Symbol")
    arrangeBtn := panel.AddButton("x420 y16 w28 h34" (count = 1 ? " Hidden" : ""), "")
    arrangeBtn.role := "arrange"
    arrangeBtn.OnEvent("Click", (*) => SwitchLayout())
    panel.SetFont("s10", "Segoe UI")
    help := panel.AddButton("x452 yp w28 h34", "?")
    help.tip := "Keyboard shortcuts"
    help.OnEvent("Click", (ctrl, *) => ToggleHelp(ctrl))
    panel.SetFont("s12", "Segoe UI Symbol")
    mode := panel.AddButton("x484 yp w28 h34", "")
    mode.role := "mode"
    mode.OnEvent("Click", (*) => SetDarkMode(!darkMode))
    Remember("icons", 420, 0)
    panel.SetFont("s10", "Segoe UI")

    y := topBar
    Loop count {
        AddCard(A_Index, 20, y)
        Remember(A_Index, 20, y)
        y += cardH + cardGap
    }

    AddCheck(20, y, 126, "Blue light from", schedule.on, (ctrl) => SetSchedule("on", ctrl.Value))
    times := []
    Loop 48
        times.Push(ClockText((A_Index - 1) * 30))
    from := panel.AddDropDownList("x150 y" y " w96 Choose" schedule.from // 30 + 1, times)
    from.OnEvent("Change", (ctrl, *) => SetSchedule("from", (ctrl.Value - 1) * 30))
    panel.AddText("x254 y" y + 3 " w16", "to")
    to := panel.AddDropDownList("x276 y" y " w96 Choose" schedule.to // 30 + 1, times)
    to.OnEvent("Change", (ctrl, *) => SetSchedule("to", (ctrl.Value - 1) * 30))
    Remember("bottom", 20, y)
    AddCheck(20, y, 150, "Start with Windows", FileExist(startupLink) ? 1 : 0, SetStartup)
    waking := AddCheck(180, y, 200, "Wake on mouse or alarm", wakeOn, SetWake)
    waking.label.tip := "A screen in standby wakes when you move the mouse onto it,`nor when an alarm or other window pops up there"
    Remember("startup", 20, y)
    panel.SetFont("s9")
    note := panel.AddText("x20 y" y " w" cardW " h34", "Click a black screen to bring it back. "
        . "Win+Ctrl+Shift+Q: black out all, +W: standby all. Ctrl+Alt+M: open this panel.")
    note.role := "note"
    Remember("note", 20, y)
    panel.SetFont("s10")

    ApplyTheme()
    panel.OnEvent("Close", (*) => CloseHelp())
    panel.OnEvent("Size", (g, minMax, w, h) => minMax = -1 ? 0 : Arrange(w, h))
    SetTimer ReadMonitors, -300   ; ask the monitors after the panel has been drawn
}

; Note the controls added since the last call as one section that starts at x, y
Remember(section, x, y) {
    index := 0
    for ctrl in panel {
        if (++index <= places.Length)
            continue
        ctrl.GetPos(&cx, &cy)
        places.Push({ctrl: ctrl, section: section, x: cx - x, y: cy - y})
    }
}

; ---------- List of shortcuts ----------

ToggleHelp(button) {
    global helpWin
    if helpWin {
        CloseHelp()
        return
    }
    look := Colors()
    helpWin := Gui("+Owner" panel.Hwnd " +ToolWindow", "Shortcuts")
    helpWin.BackColor := look.back
    helpWin.MarginX := 16, helpWin.MarginY := 14
    for row in [["Win+Ctrl+Shift+Q", "Black out or restore all"]
        , ["Win+Ctrl+Shift+W", "Standby or wake all"]
        , ["Ctrl+Alt+1 to 9", "Black out or restore that monitor"]
        , ["Ctrl+Alt+Shift+1 to 9", "Standby or wake that monitor"]
        , ["Ctrl+Alt+B", "Black out the monitor under the mouse"]
        , ["Ctrl+Alt+0", "Restore all"]
        , ["Ctrl+Alt+M", "Open the panel"]
        , ["Click a dark screen", "Bring that one back"]] {
        y := 14 + (A_Index - 1) * 26
        helpWin.SetFont("s9 bold c" look.ink, "Segoe UI")
        helpWin.AddText("x16 y" y " w152 h20", row[1])
        helpWin.SetFont("s9 norm c" look.ink)
        helpWin.AddText("x176 y" y " w240 h20", row[2])
    }
    try DllCall("dwmapi\DwmSetWindowAttribute", "ptr", helpWin.Hwnd, "uint", 20, "int*", darkMode, "uint", 4)
    helpWin.OnEvent("Close", (*) => CloseHelp())
    helpWin.OnEvent("Escape", (*) => CloseHelp())

    ; Just under the button, but always fully on the screen
    helpWin.Show("Hide AutoSize")
    WinGetPos , , &w, &h, helpWin.Hwnd
    WinGetPos &bx, &by, &bw, &bh, button.Hwnd
    MonitorGetWorkArea MonitorOfWindow(panel.Hwnd), &left, &top, &right, &bottom
    x := Max(left, Min(bx + bw - w, right - w)), y := Max(top, Min(by + bh + 6, bottom - h))
    WinMove x, y, , , helpWin.Hwnd
    helpWin.Show()
}

CloseHelp() {
    global helpWin
    if helpWin
        helpWin.Destroy()
    helpWin := ""
}

; ---------- Fitting the window ----------

ColumnsFor(width) => Max(1, Min(MonitorGetCount(), (width - 40 + cardGap) // (cardW + cardGap)))

WidthFor(cols) => 40 + cols * (cardW + cardGap) - cardGap

HeightFor(cols) => topBar + Ceil(MonitorGetCount() / cols) * (cardH + cardGap) + (cols > 1 ? bottomWide : bottomTall)

; Put every section where it belongs in a window of this size
Arrange(width, height) {
    global columns, scrollY, scrollMax
    static busy := false
    if busy   ; showing or hiding the scroll bar changes the size again
        return
    busy := true
    ; Decide with the whole width first, then again if a scroll bar has to take some of it
    if (WinGetStyle(panel.Hwnd) & 0x200000)
        width += barW
    cols := ColumnsFor(width)
    if (HeightFor(cols) > height) {
        width -= barW
        cols := ColumnsFor(width)
    }
    scrollMax := Max(0, HeightFor(cols) - height)
    scrollY := Max(0, Min(scrollY, scrollMax))
    info := Buffer(28, 0)
    NumPut("uint", 28, "uint", 7, "int", 0, "int", HeightFor(cols) - 1, "uint", height, "int", scrollY, info)
    DllCall("SetScrollInfo", "ptr", panel.Hwnd, "int", 1, "ptr", info, "int", true)

    inner := WidthFor(cols) - 40
    startX := Max(20, (width - inner) // 2)
    bottomY := topBar + Ceil(MonitorGetCount() / cols) * (cardH + cardGap)
    SendMessage 0xB, 0, 0, , panel.Hwnd   ; hold drawing until everything has moved
    for p in places {
        switch p.section {
            case "top": x := startX, y := 0
            case "icons": x := startX + inner - 92, y := 0
            case "bottom": x := startX, y := bottomY
            case "startup":   ; on the same line when there is room for it
                x := cols > 1 ? startX + cardW + cardGap : startX
                y := cols > 1 ? bottomY : bottomY + 30
            case "note":      ; in the top bar next to the layout button, or at the bottom
                room := inner - 280 - 92 - 28
                x := cols > 1 ? startX + 294 : startX
                y := cols > 1 ? (room > 600 ? 25 : 17) : bottomY + 64
                p.ctrl.Move(, , cols > 1 ? room : cardW)
            default:
                x := startX + Mod(p.section - 1, cols) * (cardW + cardGap)
                y := topBar + (p.section - 1) // cols * (cardH + cardGap)
        }
        p.ctrl.Move(x + p.x, y + p.y - scrollY)
        if (cols != columns && p.ctrl.HasOwnProp("role") && p.ctrl.role = "arrange") {
            p.ctrl.Text := Chr(cols > 1 ? 0x25A4 : 0x25A5)
            p.ctrl.tip := cols > 1 ? "Stack monitors top to bottom" : "Place monitors side by side"
        }
    }
    columns := cols
    SendMessage 0xB, 1, 0, , panel.Hwnd
    DllCall("RedrawWindow", "ptr", panel.Hwnd, "ptr", 0, "ptr", 0, "uint", 0x185)   ; repaint with children, now
    busy := false
}

; Give the window a size, keep it on the screen, and show it
ShowSized(width := 0, height := 0) {
    global sized
    at := panelPos ? MonitorAt(panelPos.x + 100, panelPos.y + 20) : MonitorGetPrimary()
    MonitorGetWorkArea at, &left, &top, &right, &bottom
    scale := A_ScreenDPI / 96
    roomW := Floor((right - left) / scale) - 20, roomH := Floor((bottom - top) / scale) - 44
    if !width {
        width := Integer(IniRead(settingsFile, "Panel", "Width", 0))
        height := Integer(IniRead(settingsFile, "Panel", "Height", 0))
    }
    if !width
        width := WidthFor(ColumnsFor(roomW))
    width := Min(width, roomW)
    if !height
        height := HeightFor(ColumnsFor(width))
    height := Min(height, HeightFor(ColumnsFor(width)))
    if (height > roomH) {
        height := roomH
        if (width < roomW && HeightFor(ColumnsFor(width)) > height)
            width := Max(width, Min(roomW, WidthFor(ColumnsFor(width)) + barW))
    }
    if !sized
        panel.Show("Hide")
    InnerSize(&innerW, &innerH)
    WinGetPos , , &w, &h, panel.Hwnd
    w += Round((width - innerW) * scale), h += Round((height - innerH) * scale)
    x := panelPos ? panelPos.x : left + (right - left - w) // 2
    y := panelPos ? panelPos.y : top + (bottom - top - h) // 2
    x := Max(left, Min(x, right - w)), y := Max(top, Min(y, bottom - h))
    WinMove x, y, w, h, panel.Hwnd
    panel.Show()
    sized := true
    panel.GetClientPos(, , &w, &h)
    Arrange(w, h)
}

; The layout button: as many side by side as fit, or one column
SwitchLayout() {
    global panelPos, scrollY := 0
    if WinGetMinMax(panel.Hwnd)
        panel.Restore()
    WinGetPos &x, &y, , , panel.Hwnd
    panelPos := {x: x, y: y}
    if (columns > 1)
        ShowSized(WidthFor(1))
    else {
        MonitorGetWorkArea MonitorOfWindow(panel.Hwnd), &left, , &right
        ShowSized(WidthFor(ColumnsFor(Floor((right - left) * 96 / A_ScreenDPI) - 20)))
    }
    SaveSize(0, 0, 0, panel.Hwnd)
}

; The space inside the window's frame, counting the scroll bar if it is showing
InnerSize(&w, &h) {
    panel.GetClientPos(, , &w, &h)
    if (WinGetStyle(panel.Hwnd) & 0x200000)
        w += barW
}

SaveSize(wParam, lParam, msg, hwnd) {
    if (!panel || hwnd != panel.Hwnd || WinGetMinMax(hwnd))
        return
    InnerSize(&w, &h)
    IniWrite w, settingsFile, "Panel", "Width"
    IniWrite h, settingsFile, "Panel", "Height"
}

ScrollTo(position) {
    global scrollY
    position := Max(0, Min(position, scrollMax))
    if (position = scrollY)
        return
    scrollY := position
    panel.GetClientPos(, , &w, &h)
    Arrange(w, h)
}

ScrollBarUsed(wParam, lParam, msg, hwnd) {
    if (!panel || hwnd != panel.Hwnd)
        return
    panel.GetClientPos(, , , &h)
    switch wParam & 0xFFFF {
        case 0: ScrollTo(scrollY - 40)
        case 1: ScrollTo(scrollY + 40)
        case 2: ScrollTo(scrollY - h + 40)
        case 3: ScrollTo(scrollY + h - 40)
        case 5: ScrollTo((wParam >> 16) & 0xFFFF)   ; dragging
        case 6: ScrollTo(0)
        case 7: ScrollTo(scrollMax)
    }
    return 0
}

; Scroll the panel instead of whatever slider or list the mouse is over, unless a list is open
WheelTurned(wParam, lParam, msg, hwnd) {
    if (!panel || DllCall("GetAncestor", "ptr", hwnd, "uint", 2, "ptr") != panel.Hwnd)
        return
    ctrl := GuiCtrlFromHwnd(hwnd)
    if (ctrl && ctrl.Type = "DDL" && SendMessage(0x157, 0, 0, ctrl))
        return
    if !scrollMax   ; nothing to scroll: sliders may use the wheel, closed lists may not
        return ctrl && ctrl.Type = "DDL" ? 0 : ""
    turned := (wParam >> 16) & 0xFFFF
    if (turned > 0x7FFF)
        turned -= 0x10000
    ScrollTo(scrollY - turned // 2)
    return 0
}

ShowTip(wParam, lParam, msg, hwnd) {
    static last := 0
    if (hwnd = last)
        return
    last := hwnd
    ctrl := GuiCtrlFromHwnd(hwnd)
    if (ctrl && ctrl.HasOwnProp("tip")) {
        ToolTip ctrl.tip
        SetTimer () => ToolTip(), -2500
    } else
        ToolTip
}

AddCard(n, x, y) {
    AddBorder(x, y, cardW, cardH)
    x += 16
    left := "x" x, mid := "x" x + 100
    panel.SetFont("bold")
    title := panel.AddText(left " y" y + 12 " w288 h20 +0x4080", "Monitor " n)   ; 0x4000 = shorten with ...
    panel.SetFont("s9")
    badge := panel.AddText("x" x + 300 " y" y + 11 " w48 h20 Center +0x200 BackgroundFF5B2E c14171F", "Main")
    badge.role := "badge"
    panel.SetFont("norm s9")
    screenInfo := panel.AddText(left " y" y + 36 " w348 h18 +0x4080", "")
    colorInfo := panel.AddText(left " y" y + 56 " w348 h18 +0x4080", "")
    screenInfo.role := colorInfo.role := "note"
    panel.SetFont("s10")
    AddLine(x, y + 82, 348, 1)

    c := {title: title, badge: badge, screenInfo: screenInfo, colorInfo: colorInfo}
    row := y + 92
    AddName("Screen")
    btn := panel.AddButton(mid " yp w120 h28", covers.Has(n) ? "Restore" : "Black out")
    btn.OnEvent("Click", (*) => Toggle(n))
    buttons[n] := btn
    c.sleep := panel.AddButton("x" x + 228 " yp w120 h28 Disabled", "Standby")
    c.sleep.OnEvent("Click", (*) => ToggleStandby(n))

    c.slider := AddLevel("Brightness", &level, SetBrightness, &name)
    c.level := level, c.levelName := name
    c.contrast := AddLevel("Contrast", &level, SetContrast)
    c.contrastLevel := level
    c.warm := AddLevel("Blue light filter", &level, SetWarmth)
    c.warmLevel := level
    if !warmth.Has(n)
        warmth[n] := Integer(IniRead(settingsFile, "BlueLight", n, 0))
    c.warm.Value := warmth[n]
    c.warm.Enabled := true

    row += 33
    AddName("Input")
    c.input := panel.AddDropDownList(mid " yp w248 Disabled", ["Checking..."])
    c.input.Value := 1
    c.codes := []
    ApplyOnPick(c.input, () => SwitchInput(n), () => ShowInput(n))

    row += 33
    AddName("Refresh rate")
    c.rate := panel.AddDropDownList(mid " yp w120 Disabled", ["Checking..."])
    c.rate.Value := 1
    c.rates := []
    ApplyOnPick(c.rate, () => SetRate(n), () => ShowRate(n))
    c.hdr := AddCheck(x + 236, row, 64, "HDR", 0, (ctrl) => SetHdr(n, ctrl.Value))

    row += 33
    autoMins[n] := Integer(IniRead(settingsFile, "AutoBlackout", n, 0))
    if !lastUsed.Has(n)
        lastUsed[n] := A_TickCount
    AddName("If unused for")
    minutes := panel.AddEdit(mid " yp+1 w64 Number Limit3", autoMins[n])
    minutes.tip := "Goes dark after this many minutes without use. 0 = off"
    panel.AddUpDown("Range0-" maxMinutes " 0x80", autoMins[n])
    minutes.OnEvent("Change", (ctrl, *) => SetAuto(n, ctrl.Value))
    panel.AddText("x" x + 172 " yp-1 w28 h28 +0x200", "min")
    c.countdown := panel.AddText("x" x + 208 " yp w140 h28 +0x200", "")

    row += 33
    AddName("Countdown")
    c.delay := panel.AddEdit(mid " yp+1 w64 Number Limit3", 0)
    c.delay.tip := "Goes dark once, after this many minutes, even if you're using it"
    c.delaySpin := panel.AddUpDown("Range0-" maxMinutes " 0x80", 0)
    panel.AddText("x" x + 172 " yp-1 w28 h28 +0x200", "min")
    c.start := panel.AddButton("x" x + 208 " yp w72 h28", "Start")
    c.start.OnEvent("Click", (*) => endsAt.Has(n) ? CancelCountdown(n) : StartCountdown(n))
    c.remaining := panel.AddText("x" x + 290 " yp w58 h28 +0x200", "")

    useSleep[n] := Integer(IniRead(settingsFile, "TimerStandby", n, 0))
    c.useSleep := AddCheck(x, row + 32, 320, "Both timers use standby instead of black", useSleep[n], (ctrl) => SetTimerStandby(n, ctrl.Value))
    cards[n] := c
    SetCheckEnabled(c.hdr, false), SetCheckEnabled(c.useSleep, false)
    ShowCountdown(n)
    ShowRemaining(n)
    ShowDetails(n)
    ApplyWarmth(n)

    AddName(text) => panel.AddText(left " y" row " w96 h28 +0x300", text)   ; 0x100 = lets it show a tip

    AddLevel(text, &level, action, &name := 0) {
        row += 33
        name := AddName(text)
        slider := panel.AddSlider(mid " yp w160 h28 Range0-100 ToolTip Disabled", 100)
        slider.OnEvent("Change", (ctrl, *) => action(n, ctrl.Value))
        level := panel.AddText("x" x + 264 " yp w84 h28 +0x200", "Checking")
        return slider
    }
}

; A checkbox with its label as separate text. Windows can't recolor the text of its own
; checkboxes, so this is what lets both the box and the label look right in dark mode
AddCheck(x, y, w, text, value, action) {
    label := panel.AddText("x" x + 20 " y" y " w" w - 20 " h28 +0x300", text)
    check := panel.AddCheckbox("x" x " y" y + 6 " w16 h16")
    check.Value := value
    check.label := label, label.check := check, label.role := "checkLabel"
    check.OnEvent("Click", (ctrl, *) => action(ctrl))
    label.OnEvent("Click", Clicked), label.OnEvent("DoubleClick", Clicked)
    return check

    Clicked(*) {
        if !check.Enabled
            return
        check.Value := !check.Value
        action(check)
    }
}

SetCheckEnabled(check, on) {
    check.Enabled := on
    check.label.SetFont("c" (on ? Colors().ink : Colors().off))
}

; Make a list act as soon as something is picked from it. Arrow keys on a closed list
; open it instead of acting, so nothing changes by accident
ApplyOnPick(list, apply, putBack) {
    closedAt := 0
    list.OnCommand(8, (*) => (closedAt := A_TickCount, SetTimer(Settle, -60)))   ; the list closed
    list.OnEvent("Change", (*) => SetTimer(Settle, -60))

    Settle() {
        try {
            if SendMessage(0x157, 0, 0, list)   ; still open
                return
            if (A_TickCount - closedAt < 1000) {
                closedAt := 0
                apply()
            } else {
                putBack()
                if list.Focused
                    SendMessage 0x14F, 1, 0, list   ; open it
            }
        }
    }
}

AddLine(x, y, w, h) {
    line := panel.AddText("x" x " y" y " w" w " h" h)
    line.role := "line"
}

AddBorder(x, y, w, h) {
    AddLine(x, y, w, 1), AddLine(x, y + h - 1, w, 1)
    AddLine(x, y, 1, h), AddLine(x + w - 1, y, 1, h)
}

; ---------- Monitor details ----------

ShowDetails(n) {
    c := cards[n]
    d := GetDetails(n)
    c.badge.Visible := n = MonitorGetPrimary()
    SetText(c.title, "Monitor " n (d.name != "" ? ":  " d.name : ""))
    dot := " " Chr(0xB7) " "

    hz := d.hz ? TrimHz(d.hz) " Hz" : "refresh rate unknown"
    if (d.hz && d.maxHz > d.hz + 1)
        hz .= " (can do " d.maxHz ")"
    SetText(c.screenInfo, d.width " x " d.height dot hz dot d.scale "% scaling")
    port := d.port != "" ? StrUpper(SubStr(d.port, 1, 1)) SubStr(d.port, 2) dot : ""
    SetText(c.colorInfo, port (d.hasColor ? d.bits "-bit" dot d.format dot d.hdr : "Color details not available"))

    c.details := d
    c.hdr.Value := d.hdrOn
    SetCheckEnabled(c.hdr, d.hdrAble)
    c.hdr.label.tip := d.hdrAble ? "" : "This monitor doesn't support HDR"
    c.rates := d.rates
    c.rate.Delete()
    for rate in d.rates
        c.rate.Add([rate " Hz"])
    if !d.rates.Length
        c.rate.Add(["Unknown"])
    ShowRate(n)
    c.rate.Enabled := d.rates.Length > 1

    SetText(ctrl, text) {
        if (ctrl.Text != text)
            ctrl.Text := text
    }
}

; Point the lists at what is really in use
ShowRate(n) {
    c := cards[n], c.rate.Value := c.rates.Length ? 0 : 1
    for i, rate in c.rates
        if (rate = c.details.setHz)
            c.rate.Value := i
}

ShowInput(n) {
    c := cards[n], c.input.Value := c.codes.Length ? 0 : 1
    for i, code in c.codes
        if (code = found[n].input)
            c.input.Value := i
}

TrimHz(hz) => RegExReplace(Format("{:.1f}", hz), "\.0$")

GetDetails(n) {
    MonitorGet n, &left, &top, &right, &bottom
    device := MonitorGetName(n)
    d := {name: "", width: right - left, height: bottom - top, hz: 0, maxHz: 0, port: "", hasColor: false
        , setHz: 0, rates: [], hdrAble: false, hdrOn: false}

    dpi := 96
    x := (left + right) // 2, y := (top + bottom) // 2
    screen := DllCall("MonitorFromPoint", "int64", (x & 0xFFFFFFFF) | (y << 32), "uint", 2, "ptr")
    try DllCall("shcore\GetDpiForMonitor", "ptr", screen, "int", 0, "uint*", &dpi, "uint*", &unused := 0)
    d.scale := Round(dpi * 100 / 96)

    ; Current refresh rate, and the fastest one offered at this resolution
    mode := Buffer(220, 0)
    NumPut("ushort", 220, mode, 68)
    if DllCall("EnumDisplaySettingsW", "str", device, "uint", -1, "ptr", mode) {
        w := NumGet(mode, 172, "uint"), h := NumGet(mode, 176, "uint")
        d.hz := NumGet(mode, 184, "uint")
        d.hz := d.hz > 1 ? d.hz : 0
        d.setHz := d.hz, bpp := NumGet(mode, 168, "uint")
        index := 0, seen := Map()
        while DllCall("EnumDisplaySettingsW", "str", device, "uint", index++, "ptr", mode) {
            rate := NumGet(mode, 184, "uint"), interlaced := NumGet(mode, 180, "uint") & 2
            if (NumGet(mode, 172, "uint") = w && NumGet(mode, 176, "uint") = h
                && NumGet(mode, 168, "uint") = bpp && rate > 1 && !interlaced)
                seen[rate] := true
        }
        for rate in seen   ; a Map lists numbers from low to high, so this puts the fastest first
            d.rates.InsertAt(1, rate)
        if d.rates.Length
            d.maxHz := d.rates[1]
    }
    ReadConnection(device, d)
    return d
}

; Name, connection, exact refresh rate and color, from Windows' own display settings
ReadConnection(device, d) {
    if DllCall("GetDisplayConfigBufferSizes", "uint", 2, "uint*", &paths := 0, "uint*", &modes := 0)
        return
    pathList := Buffer(72 * paths, 0), modeList := Buffer(64 * modes, 0)
    if DllCall("QueryDisplayConfig", "uint", 2, "uint*", &paths, "ptr", pathList, "uint*", &modes, "ptr", modeList, "ptr", 0)
        return
    Loop paths {
        path := pathList.Ptr + (A_Index - 1) * 72
        source := Ask(1, 84, path, path + 8)
        if (!source || StrGet(source.Ptr + 20, 32, "UTF-16") != device)
            continue
        if NumGet(path, 52, "uint")
            d.hz := NumGet(path, 48, "uint") / NumGet(path, 52, "uint")
        ports := Map(0, "VGA", 4, "DVI", 5, "HDMI", 6, "built-in", 10, "DisplayPort", 11, "built-in"
            , 15, "wireless", 16, "USB adapter", 18, "DisplayPort over USB", 0x80000000, "built-in")
        d.port := ports.Get(NumGet(path, 36, "uint"), "")
        if target := Ask(2, 420, path + 20, path + 28)
            d.name := Trim(StrGet(target.Ptr + 36, 64, "UTF-16"))
        if (d.name = "" && d.port = "built-in")
            d.name := "Built-in screen"

        ; Newer Windows 11 tells HDR apart from wide color. Older versions only have the second request
        if color := Ask(15, 36, path + 20, path + 28) {
            able := NumGet(color, 20, "uint") & 0x10
            on := NumGet(color, 32, "uint") = 2
            d.hdrRequests := [16, 10]
        } else if color := Ask(9, 32, path + 20, path + 28) {
            able := NumGet(color, 20, "uint") & 1
            on := NumGet(color, 20, "uint") & 2
            d.hdrRequests := [10]
        } else
            return
        d.hasColor := true
        d.format := ["RGB", "YCbCr 4:4:4", "YCbCr 4:2:2", "YCbCr 4:2:0", "Grayscale"].Get(NumGet(color, 24, "uint") + 1, "Unknown format")
        d.bits := NumGet(color, 28, "uint")
        d.hdrAble := able != 0, d.hdrOn := on != 0
        d.adapter := NumGet(path, 20, "int64"), d.target := NumGet(path, 28, "uint")
        d.hdr := on ? "HDR on" : able ? "HDR off" : "No HDR"
        return
    }

    Ask(type, size, adapter, id) {
        packet := Buffer(size, 0)
        NumPut("uint", type, "uint", size, "int64", NumGet(adapter, 0, "int64"), "uint", NumGet(id, 0, "uint"), packet)
        return DllCall("DisplayConfigGetDeviceInfo", "ptr", packet) ? 0 : packet
    }
}

; ---------- Changing HDR and refresh rate ----------

SetHdr(n, on) {
    d := cards[n].details, done := false
    for request in d.hdrRequests {
        packet := Buffer(24, 0)
        NumPut("uint", request, "uint", 24, "int64", d.adapter, "uint", d.target, "uint", on ? 1 : 0, packet)
        if !DllCall("DisplayConfigSetDeviceInfo", "ptr", packet) {
            done := true
            break
        }
    }
    if !done
        TrayTip "Windows didn't let HDR change on monitor " n ".", "Monitor Master"
    SetTimer RefreshDetails, -2500   ; the screen needs a moment to change over
}

RefreshDetails() {
    Critical
    for n in cards
        ShowDetails(n)
}

SetRate(n) {
    c := cards[n]
    if (!c.rate.Value || !c.rates.Length)
        return
    rate := c.rates[c.rate.Value], device := MonitorGetName(n)
    if (rate = c.details.setHz)
        return
    ; Try it without saving. Unless it is confirmed, Windows goes back to the saved rate
    if !ChangeRate(device, rate, 0) {
        MsgBox "Monitor " n " can't run at " rate " Hz right now.", "Monitor Master", "Icon!"
        RefreshDetails()
        return
    }
    answer := MsgBox("Keep monitor " n " at " rate " Hz?`n`nIt goes back by itself in 15 seconds."
        , "Monitor Master", "YesNo Icon? Default2 T15 0x40000")
    if (answer = "Yes")
        ChangeRate(device, rate, 1)
    else
        DllCall("ChangeDisplaySettingsExW", "str", device, "ptr", 0, "ptr", 0, "uint", 0, "ptr", 0)
    SetTimer RefreshDetails, -2500
}

; save: 0 = until undone, 1 = remember
ChangeRate(device, rate, save) {
    mode := Buffer(220, 0)
    NumPut("ushort", 220, mode, 68)
    if !DllCall("EnumDisplaySettingsW", "str", device, "uint", -1, "ptr", mode)
        return false
    NumPut("uint", 0x5C0000, mode, 72)   ; color depth, width, height and refresh rate are set
    NumPut("uint", rate, mode, 184)
    for flags in [2, save]   ; 2 = only test whether it would work
        if DllCall("ChangeDisplaySettingsExW", "str", device, "ptr", mode, "ptr", 0, "uint", flags, "ptr", 0)
            return false
    return true
}

; ---------- Blue light filter ----------

SetSchedule(what, value) {
    schedule.%what% := value
    IniWrite value, settingsFile, "Schedule", what
    if (what = "on" && value) {
        ; A schedule with every slider at 0 would do nothing, so start from a medium strength
        strongest := 0
        for n in cards
            strongest := Max(strongest, warmth.Get(n, 0))
        if !strongest
            for n, c in cards {
                warmth[n] := c.warm.Value := 50
                IniWrite 50, settingsFile, "BlueLight", n
            }
    }
    for n in cards
        ApplyWarmth(n)
}

; How much of the filter should be on at this time of day, from 0 to 1
NightShare(now) {
    if !schedule.on
        return 1
    length := Mod(schedule.to - schedule.from + 1440, 1440)
    if !length   ; same start and end: all day
        return 1
    since := Mod(now - schedule.from + 1440, 1440)
    if (since < length)
        return Min(1, (since + 1) / fadeMinutes)
    return Max(0, 1 - (since - length + 1) / fadeMinutes)
}

ClockText(minutes) {
    hour := minutes // 60
    return Format("{}:{:02} {}", Mod(hour + 11, 12) + 1, Mod(minutes, 60), hour < 12 ? "AM" : "PM")
}

SetWarmth(n, percent) {
    warmth[n] := percent
    IniWrite percent, settingsFile, "BlueLight", n
    if schedule.on {   ; show the new strength briefly, even outside the scheduled hours
        global previewUntil := A_TickCount + 4000
        SetTimer EndPreview, -4100
    }
    ApplyWarmth(n)
}

; Lowers blue, and green a little, in the graphics card's color curve for one screen.
; 100% is about 3400 K. Windows refuses curves much stronger than that
ApplyWarmth(n) {
    c := cards[n], strength := warmth.Get(n, 0)
    share := A_TickCount < previewUntil ? 1 : NightShare(A_Hour * 60 + A_Min)
    percent := Round(strength * share)
    label := !strength ? "Off" : share ? strength "%" : "From " ClockText(schedule.from)
    device := MonitorGetName(n)
    if (!percent && !ramps.Has(device)) {
        if (c.warmLevel.Text != label)
            c.warmLevel.Text := label
        return
    }
    if !ramps.Has(device) {
        original := Buffer(1536, 0)
        if (!UseRamp(device, "GetDeviceGammaRamp", original) || !NumGet(original, 510, "ushort")
            || NumGet(original, 1534, "ushort") < NumGet(original, 510, "ushort") * 0.9)
            Loop 768   ; none, or a leftover filter: start from a neutral curve
                NumPut("ushort", Mod(A_Index - 1, 256) * 257, original, (A_Index - 1) * 2)
        ramps[device] := original
    }
    original := ramps[device], ramp := Buffer(1536, 0)
    for channel, keep in [1, 1 - 0.25 * percent / 100, 1 - 0.46 * percent / 100]
        Loop 256 {
            at := ((channel - 1) * 256 + A_Index - 1) * 2
            NumPut("ushort", Round(NumGet(original, at, "ushort") * keep), ramp, at)
        }
    text := !UseRamp(device, "SetDeviceGammaRamp", ramp) ? "N/A" : label
    if (c.warmLevel.Text != text)
        c.warmLevel.Text := text
}

UseRamp(device, action, ramp) {
    if !dc := DllCall("gdi32\CreateDC", "str", device, "str", device, "ptr", 0, "ptr", 0, "ptr")
        return false
    ok := DllCall("gdi32\" action, "ptr", dc, "ptr", ramp)
    DllCall("gdi32\DeleteDC", "ptr", dc)
    return ok
}

; Games, sleep and other apps can reset the color curve, so put it back now and then
EndPreview() => KeepWarmth()

KeepWarmth() {
    for n in cards
        if warmth.Get(n, 0)
            ApplyWarmth(n)
}

; ---------- Dark and light mode ----------

WindowsUsesLight() => RegRead("HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 1)

SetDarkMode(on) {
    global darkMode := on ? 1 : 0
    IniWrite darkMode, settingsFile, "Panel", "Dark"
    CloseHelp()
    ApplyTheme()
}

Colors() => darkMode
    ? {back: "202124", field: "2D2E32", ink: "ECECEC", muted: "A8ABB0", rule: "4A4C52", off: "6E7178"}
    : {back: "FFFFFF", field: "FFFFFF", ink: "1A1A1A", muted: "555555", rule: "D0D0D0", off: "9A9A9A"}

ApplyTheme() {
    look := Colors()
    back := look.back, field := look.field, ink := look.ink, muted := look.muted, rule := look.rule

    ; Ask Windows for its own dark buttons, menus and title bar. Older versions
    ; don't have these, and then those parts simply stay light
    if theme := DllCall("GetModuleHandle", "str", "uxtheme", "ptr") {
        if setMode := DllCall("GetProcAddress", "ptr", theme, "ptr", 135, "ptr")
            DllCall(setMode, "int", darkMode ? 2 : 3)
        if flushMenus := DllCall("GetProcAddress", "ptr", theme, "ptr", 136, "ptr")
            DllCall(flushMenus)
    }
    try DllCall("dwmapi\DwmSetWindowAttribute", "ptr", panel.Hwnd, "uint", 20, "int*", darkMode, "uint", 4)

    panel.BackColor := back
    SetTheme(panel, darkMode ? "DarkMode_Explorer" : "")   ; the scroll bar
    for ctrl in panel {
        if (ctrl.Type = "Button" || ctrl.Type = "Slider")
            ctrl.Opt("Background" back)   ; otherwise a lighter box shows around rounded buttons
        role := ctrl.HasOwnProp("role") ? ctrl.role : ctrl.Type
        switch role {
            case "line":
                ctrl.Opt("Background" rule)
            case "badge":   ; keeps its own colors in both modes
            case "note":
                ctrl.SetFont("c" muted)
            case "Edit", "DDL":
                ctrl.Opt("Background" field)
                ctrl.SetFont("c" ink)
                SetTheme(ctrl, darkMode ? "DarkMode_CFD" : "")
            case "CheckBox":
                ctrl.Opt("Background" back)
                SetTheme(ctrl, darkMode ? "DarkMode_Explorer" : "")
            case "checkLabel":
                ctrl.SetFont("c" (ctrl.check.Enabled ? ink : look.off))
            case "mode":   ; shows what a click changes to: sun for light, moon for dark
                ctrl.Text := Chr(darkMode ? 0x2600 : 0x263E)
                ctrl.tip := darkMode ? "Switch to light mode" : "Switch to dark mode"
                SetTheme(ctrl, darkMode ? "DarkMode_Explorer" : "")
            case "Button", "UpDown", "Slider", "arrange":
                SetTheme(ctrl, darkMode ? "DarkMode_Explorer" : "")
            default:
                ctrl.SetFont("c" ink)
        }
    }
    WinRedraw panel
}

SetTheme(ctrl, name) {
    DllCall("uxtheme\SetWindowTheme", "ptr", ctrl.Hwnd, "ptr", name = "" ? 0 : StrPtr(name), "ptr", 0)
}

ShowPanel() {
    ; If the panel is behind a black screen, bring that screen back first
    if sized
        panel.Show()
    else
        ShowSized()
    n := MonitorOfWindow(panel.Hwnd)
    if covers.Has(n)
        Restore(n)
    SetTimer RefreshDetails, -50   ; after the panel is up, so it appears at once
}

SetAuto(n, text) {
    mins := IsInteger(text) ? Min(Integer(text), maxMinutes) : 0
    autoMins[n] := mins
    lastUsed[n] := A_TickCount
    IniWrite mins, settingsFile, "AutoBlackout", n
    ShowCountdown(n)
}

SetTimerStandby(n, on) {
    useSleep[n] := on
    IniWrite on, settingsFile, "TimerStandby", n
}

SetStartup(ctrl, *) {
    if ctrl.Value
        FileCreateShortcut A_ScriptFullPath, startupLink, A_ScriptDir, "/tray"
    else if FileExist(startupLink)
        FileDelete startupLink
}

ShowNumbers() {
    Loop MonitorGetCount() {
        MonitorGet A_Index, &left, &top, &right, &bottom
        badge := Gui("+AlwaysOnTop -Caption +ToolWindow -DPIScale +E0x08000000")
        badge.BackColor := "1F4E8C"
        badge.SetFont("s90 cFFFFFF bold", "Segoe UI")
        badge.AddText("x0 y0 w260 h260 Center +0x200", A_Index)
        if (A_Index = MonitorGetPrimary()) {
            badge.SetFont("s16 norm")
            badge.AddText("x0 y212 w260 h34 Center BackgroundTrans", "Main")
        }
        badge.Show("NA x" (left + right - 260) // 2 " y" (top + bottom - 260) // 2 " w260 h260")
        SetTimer DestroyLater(badge), -2000
    }
}

DestroyLater(window) => (*) => window.Destroy()

; ---------- Brightness and input ----------

; Ask each monitor what it supports, then fill in its card
ReadMonitors() {
    Critical
    Loop MonitorGetCount() {
        n := A_Index
        if !cards.Has(n)
            continue
        m := {bright: 0, brightTop: 0, contrast: 0, contrastTop: 0, input: 0, codes: [], canSleep: false}
        if h := OpenMonitor(n) {
            handles[n] := h
            if ReadSetting(h, 0x10, &now, &top)
                m.bright := now, m.brightTop := top
            if ReadSetting(h, 0x12, &now, &top)
                m.contrast := now, m.contrastTop := top
            capabilities := ReadCapabilities(h)
            power := 0
            m.canSleep := ReadSetting(h, 0xD6, &power, &unused) || RegExMatch(capabilities, "i)\bD6\b")
            if (m.canSleep && ((power & 0xFF) = 4 || (power & 0xFF) = 5))
                asleep[n] := true
            m.codes := ParseInputs(capabilities)
            if ReadSetting(h, 0x60, &now, &unused) {
                m.input := now & 0xFF
                if !m.codes.Length
                    m.codes := commonInputs.Clone()
            }
        }
        found[n] := m
        FillCard(n)
    }
    if asleep.Count
        WatchForWake()
}

FillCard(n) {
    if !found.Has(n)
        return
    c := cards[n], m := found[n]
    if m.brightTop {
        c.slider.Value := Round(m.bright * 100 / m.brightTop)
        c.level.Text := c.slider.Value "%"
    } else {
        c.slider.Opt("Range" minDimLevel "-100")
        c.slider.Value := dimLevel.Get(n, 100)
        ApplyDim(n)
        c.level.Text := c.slider.Value "%"
        c.levelName.Text := "Dimming"
        c.levelName.tip := "This monitor's own brightness can't be changed from the PC,`nso the picture is darkened instead"
    }
    c.slider.Enabled := true

    if m.contrastTop {
        c.contrast.Value := Round(m.contrast * 100 / m.contrastTop)
        c.contrastLevel.Text := c.contrast.Value "%"
        c.contrast.Enabled := true
    } else
        c.contrastLevel.Text := "N/A"

    c.sleep.Enabled := m.canSleep
    SetCheckEnabled(c.useSleep, m.canSleep)
    c.sleep.Text := asleep.Has(n) ? "Wake" : "Standby"

    c.input.Delete()
    c.codes := m.codes
    if !m.codes.Length {
        c.input.Add(["Not supported"])
        c.input.Value := 1
        return
    }
    for code in m.codes
        c.input.Add([inputNames.Get(code, Format("Input {:02X}", code))])
    ShowInput(n)
    c.input.Enabled := true
}

SetBrightness(n, percent) {
    m := found[n]
    if m.brightTop {
        m.bright := Round(percent * m.brightTop / 100)
        cards[n].level.Text := WriteSetting(handles[n], 0x10, m.bright) ? percent "%" : "No response"
    } else {
        dimLevel[n] := percent
        ApplyDim(n)
        cards[n].level.Text := percent "%"
    }
}

SetContrast(n, percent) {
    m := found[n]
    m.contrast := Round(percent * m.contrastTop / 100)
    cards[n].contrastLevel.Text := WriteSetting(handles[n], 0x12, m.contrast) ? percent "%" : "No response"
}

; For screens that can't be controlled directly: a see-through dark layer that clicks pass through
ApplyDim(n) {
    level := dimLevel.Get(n, 100)
    if (level >= 100) {
        RemoveDim(n)
        return
    }
    if !dims.Has(n) {
        MonitorGet n, &left, &top, &right, &bottom
        w := right - left, h := bottom - top
        layer := Gui("+AlwaysOnTop -Caption +ToolWindow -DPIScale +E0x08000020")
        layer.BackColor := "000000"
        WinSetTransparent 0, layer
        layer.Show("NA x" left " y" top " w" w " h" h)
        WinMove left, top, w, h, layer.Hwnd
        dims[n] := layer
    }
    WinSetTransparent Round((100 - level) * 2.55), dims[n]
}

RemoveDim(n) {
    if dims.Has(n) {
        dims[n].Destroy()
        dims.Delete(n)
    }
}

SwitchInput(n) {
    c := cards[n], pick := c.input.Value
    if (!pick || !c.codes.Length || c.codes[pick] = found[n].input)
        return
    code := c.codes[pick]
    ; Only ask when this panel would disappear along with the picture
    if (MonitorOfWindow(panel.Hwnd) = n) {
        answer := MsgBox("Switch this monitor to " c.input.Text "?`n`nThis panel is on it, so you may lose sight of it. "
            . "To get back, use the monitor's own buttons.", "Monitor Master", "OKCancel Icon! Owner" panel.Hwnd)
        if (answer != "OK") {
            ShowInput(n)
            return
        }
    }
    if (handles.Has(n) && WriteSetting(handles[n], 0x60, code))
        found[n].input := code
    else {
        TrayTip "Monitor " n " didn't respond. Check that DDC/CI is on in its own menu.", "Monitor Master"
        ShowInput(n)
    }
}

ParseInputs(capabilities) {
    codes := []
    if RegExMatch(capabilities, "i)\b60\s*\(([0-9A-F\s]+)\)", &found)
        Loop Parse, Trim(RegExReplace(found[1], "\s+", " ")), " "
            codes.Push(Integer("0x" A_LoopField))
    return codes
}

; ---------- Talking to the monitor (DDC/CI) ----------

OpenMonitor(n) {
    MonitorGet n, &left, &top, &right, &bottom
    x := (left + right) // 2, y := (top + bottom) // 2
    screen := DllCall("MonitorFromPoint", "int64", (x & 0xFFFFFFFF) | (y << 32), "uint", 2, "ptr")
    count := 0
    if !DllCall("dxva2\GetNumberOfPhysicalMonitorsFromHMONITOR", "ptr", screen, "uint*", &count) || !count
        return 0
    size := A_PtrSize + 256   ; one handle plus a 128-character name
    list := Buffer(size * count, 0)
    if !DllCall("dxva2\GetPhysicalMonitorsFromHMONITOR", "ptr", screen, "uint", count, "ptr", list)
        return 0
    Loop count - 1   ; mirrored screens: control the first one only
        DllCall("dxva2\DestroyPhysicalMonitor", "ptr", NumGet(list, A_Index * size, "ptr"))
    return NumGet(list, 0, "ptr")
}

CloseHandles() {
    for , h in handles
        DllCall("dxva2\DestroyPhysicalMonitor", "ptr", h)
    handles.Clear()
}

; Monitors sometimes miss a request, so each one is tried up to three times
ReadSetting(h, code, &now, &top) {
    now := 0, top := 0
    Loop 3 {
        if DllCall("dxva2\GetVCPFeatureAndVCPFeatureReply", "ptr", h, "uchar", code, "ptr", 0, "uint*", &now, "uint*", &top)
            return true
        Sleep 60
    }
    return false
}

WriteSetting(h, code, value) {
    Loop 3 {
        if DllCall("dxva2\SetVCPFeature", "ptr", h, "uchar", code, "uint", value)
            return true
        Sleep 60
    }
    return false
}

ReadCapabilities(h) {
    Loop 2 {
        length := 0
        if (DllCall("dxva2\GetCapabilitiesStringLength", "ptr", h, "uint*", &length) && length) {
            text := Buffer(length + 1, 0)
            if DllCall("dxva2\CapabilitiesRequestAndCapabilitiesReply", "ptr", h, "ptr", text, "uint", length)
                return StrGet(text, "CP0")
        }
        Sleep 60
    }
    return ""
}

; ---------- Blacking out ----------

Toggle(n) {
    if covers.Has(n)
        Restore(n)
    else
        BlackOut(n)
}

BlackOutAll() {
    Loop MonitorGetCount()
        if !asleep.Has(A_Index)
            BlackOut(A_Index)
}

; Black first, so every screen goes dark at once, then standby on the ones that can
StandByAll() {
    BlackOutAll()
    Loop MonitorGetCount()
        if !asleep.Has(A_Index)
            StandBy(A_Index)
}

; The standby shortcut: everything off, or everything back if it already is
ToggleStandbyAll() {
    dark := AllDark()
    if (dark && asleep.Count) {
        RestoreAll()
        return
    }
    StandByAll()
    if (dark && !asleep.Count)   ; already black, and none of them can do standby
        RestoreAll()
}

; The shortcut: everything black, or everything back if it already is
ToggleAll() {
    Loop MonitorGetCount()
        if !(covers.Has(A_Index) || asleep.Has(A_Index)) {
            BlackOutAll()
            return
        }
    RestoreAll()
}

BlackOut(n) {
    if (covers.Has(n) || n < 1 || n > MonitorGetCount())
        return
    MonitorGet n, &left, &top, &right, &bottom
    w := right - left, h := bottom - top
    ; On top, no border, no taskbar button, never takes keyboard focus
    cover := Gui("+AlwaysOnTop -Caption +ToolWindow -DPIScale +E0x08000000")
    cover.BackColor := "000000"
    cover.Show("NA x" left " y" top " w" w " h" h)
    WinMove left, top, w, h, cover.Hwnd
    covers[n] := cover
    if buttons.Has(n)
        buttons[n].Text := "Restore"
}

; Real power saving: the monitor itself goes into standby. The black cover goes on too, so
; that clicking that screen wakes it, and it still looks black if the monitor ignores the request
StandBy(n) {
    if (!found.Has(n) || !found[n].canSleep || !handles.Has(n))
        return false
    BlackOut(n)
    if !WriteSetting(handles[n], 0xD6, 4)
        return false
    asleep[n] := true
    cards[n].sleep.Text := "Wake"
    WatchForWake()
    return true
}

; ---------- Waking from standby ----------

SetWake(ctrl) {
    global wakeOn := ctrl.Value
    IniWrite wakeOn, settingsFile, "Panel", "Wake"
    if (wakeOn && asleep.Count)
        WatchForWake()
}

WatchForWake() {
    if !wakeOn
        return
    wake.quietUntil := A_TickCount + 3000   ; time to let go of the mouse
    popups.Clear()
    for hwnd in OpenWindows()   ; already there, so not a reason to wake
        popups[hwnd] := 0
    wake.active := WinExist("A")
    SetTimer CheckWake, 150
}

CheckWake() {
    if (!wakeOn || !asleep.Count) {
        SetTimer CheckWake, 0
        return
    }
    now := A_TickCount
    MouseGetPos &x, &y
    if (x != wake.lastX || y != wake.lastY)
        wake.lastX := x, wake.lastY := y, wake.moved := now
    ; Small bumps don't add up: measuring starts over whenever the mouse has been still
    if (now < wake.quietUntil || now - wake.moved > 1000)
        wake.x := x, wake.y := y
    else if (Abs(x - wake.x) + Abs(y - wake.y) >= 40) {
        wake.x := x, wake.y := y
        if AllDark() {
            RestoreAll()
            return
        }
        if asleep.Has(n := MonitorUnderMouse())
            Restore(n)
    }

    ; An alarm is a window that pops up by itself, so wake the screen it is on. Windows' own
    ; notifications are the exception: ordinary ones go away after a time set in Windows,
    ; so only one that is still there later, like an alarm or a reminder, counts
    seconds := 5
    DllCall("SystemParametersInfo", "uint", 0x2016, "uint", 0, "uint*", &seconds, "uint", 0)
    showing := Map()
    for hwnd in OpenWindows() {
        showing[hwnd] := true
        if !popups.Has(hwnd)
            popups[hwnd] := now
        else if popups[hwnd] {
            try fromWindows := WinGetProcessName(hwnd) = "ShellExperienceHost.exe"
            catch
                continue
            if (now - popups[hwnd] > (fromWindows ? (seconds + 4) * 1000 : 1000)) {
                popups[hwnd] := 0
                WakeFor(hwnd)
            }
        }
    }
    for hwnd in popups.Clone()
        if !showing.Has(hwnd)
            popups.Delete(hwnd)

    ; Some alarm apps bring a window forward that was already open
    active := WinExist("A")
    if (active != wake.active) {
        wake.active := active
        if (active && A_TimeIdle > 1000 && showing.Has(active))   ; not something the user just did
            WakeFor(active)
    }
}

WakeFor(hwnd) {
    n := MonitorOfWindow(hwnd)
    if (asleep.Has(n) || (covers.Has(n) && AllDark()))
        Restore(n)
}

; Windows of other apps that can be seen, leaving out tiny ones and hover tips
OpenWindows() {
    list := []
    for hwnd in WinGetList() {
        try {
            if (WinGetPID(hwnd) = ProcessExist() || WinGetMinMax(hwnd) = -1 || WinGetClass(hwnd) = "tooltips_class32")
                continue
            WinGetPos , , &w, &h, hwnd
            if (w >= 100 && h >= 40)
                list.Push(hwnd)
        }
    }
    return list
}

AllDark() {
    Loop MonitorGetCount()
        if !(covers.Has(A_Index) || asleep.Has(A_Index))
            return false
    return true
}

ToggleStandby(n) {
    if asleep.Has(n)
        Restore(n)
    else if !StandBy(n)
        TrayTip "Monitor " n " didn't respond to standby, so it is only blacked out.", "Monitor Master"
}

; The shortcut for one monitor. One that can't do standby is blacked out instead
StandbyKey(n) {
    if (n > MonitorGetCount())
        return
    canSleep := found.Has(n) && found[n].canSleep
    if (asleep.Has(n) || (covers.Has(n) && !canSleep))
        Restore(n)
    else if !StandBy(n)
        BlackOut(n)
}

Restore(n) {
    if asleep.Has(n) {
        asleep.Delete(n)
        if (!handles.Has(n) || !WriteSetting(handles[n], 0xD6, 1))
            TrayTip "Monitor " n " didn't wake. Press its power button.", "Monitor Master"
        if cards.Has(n)
            cards[n].sleep.Text := "Standby"
    }
    if covers.Has(n) {
        covers[n].Destroy()
        covers.Delete(n)
    }
    lastUsed[n] := A_TickCount
    if buttons.Has(n)
        buttons[n].Text := "Black out"
}

RestoreAll() {
    Loop 16
        if (covers.Has(A_Index) || asleep.Has(A_Index))
            Restore(A_Index)
}

CleanUp(*) {
    RestoreAll()
    for device, original in ramps
        UseRamp(device, "SetDeviceGammaRamp", original)
    CloseHandles()
}

CoverClicked(wParam, lParam, msg, hwnd) {
    for n, cover in covers {
        if (cover.Hwnd = hwnd) {
            Restore(n)
            return 0
        }
    }
}

DisplayChanged(*) {
    SetTimer MonitorsChanged, -1500
}

MonitorsChanged() {
    Critical   ; keep the timers from touching the panel while it is rebuilt
    ; Some monitors disconnect when they go into standby. Don't wake them because of that
    asleep.Clear()
    RestoreAll()
    Loop 16
        RemoveDim(A_Index)
    wasOpen := DllCall("IsWindowVisible", "ptr", panel.Hwnd)
    BuildPanel()
    if wasOpen
        ShowSized()
}

; ---------- Automatic blackout ----------

CheckIdle() {
    ; Any recent input counts for the mouse's screen and the active window's screen
    if (A_TimeIdle < 1500) {
        lastUsed[MonitorUnderMouse()] := A_TickCount
        if active := WinExist("A")
            lastUsed[MonitorOfWindow(active)] := A_TickCount
    }
    Loop MonitorGetCount() {
        mins := autoMins.Get(A_Index, 0)
        if (mins && !covers.Has(A_Index) && A_TickCount - lastUsed.Get(A_Index, A_TickCount) > mins * 60000)
            TurnOff(A_Index)
        if (endsAt.Has(A_Index) && A_TickCount >= endsAt[A_Index]) {
            endsAt.Delete(A_Index)
            cards[A_Index].delay.Value := 0   ; one time only: it has to be set again
            if !asleep.Has(A_Index)
                TurnOff(A_Index)
        }
        ShowRemaining(A_Index)
        ShowCountdown(A_Index)
    }
}

; What both timers do when they run out
TurnOff(n) {
    if !(useSleep.Get(n, 0) && StandBy(n))
        BlackOut(n)
}

; ---------- One-time countdown ----------

StartCountdown(n) {
    text := cards[n].delay.Value
    mins := IsInteger(text) ? Min(Integer(text), maxMinutes) : 0
    if !mins
        return
    endsAt[n] := A_TickCount + mins * 60000
    ShowRemaining(n)
}

CancelCountdown(n) {
    endsAt.Delete(n)
    ShowRemaining(n)
}

ShowRemaining(n) {
    if !cards.Has(n)
        return
    c := cards[n], running := endsAt.Has(n)
    if running {
        left := Max(0, Ceil((endsAt[n] - A_TickCount) / 1000))
        text := Format("{}:{:02}", left // 60, Mod(left, 60))
    } else
        text := ""
    if (c.remaining.Text != text)
        c.remaining.Text := text
    if (c.delay.Enabled = running) {
        c.delay.Enabled := c.delaySpin.Enabled := !running
        c.start.Text := running ? "Cancel" : "Start"
    }
}

ShowCountdown(n) {
    if !cards.Has(n)
        return
    if !autoMins.Get(n, 0)
        text := "Off"
    else if asleep.Has(n)
        text := "In standby"
    else if covers.Has(n)
        text := "Black now"
    else {
        left := Max(0, autoMins[n] * 60 - (A_TickCount - lastUsed[n]) // 1000)
        text := Format("in {}:{:02}", left // 60, Mod(left, 60))
    }
    if (cards[n].countdown.Text != text)
        cards[n].countdown.Text := text
}

MonitorUnderMouse() {
    MouseGetPos &x, &y
    return MonitorAt(x, y)
}

MonitorOfWindow(hwnd) {
    try {
        WinGetPos &x, &y, &w, &h, hwnd
        return MonitorAt(x + w // 2, y + h // 2)
    }
    return MonitorGetPrimary()
}

MonitorAt(x, y) {
    Loop MonitorGetCount() {
        MonitorGet A_Index, &left, &top, &right, &bottom
        if (x >= left && x < right && y >= top && y < bottom)
            return A_Index
    }
    return MonitorGetPrimary()
}