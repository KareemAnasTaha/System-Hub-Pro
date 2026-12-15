#Requires AutoHotkey v2.0
#SingleInstance Force
SendMode "Input"
SetWorkingDir A_ScriptDir

; Enable Per-Monitor DPI Awareness v2 BEFORE creating any GUI (zero blurriness)
try DllCall("SetProcessDpiAwarenessContext", "Ptr", -4)

; ==============================================================================
; System Hub Lite (v1.0) — Open-Source Lightweight Taskbar Monitor
; Pure AutoHotkey v2.0 | HiDPI GDI+ | Ultra-Low RAM Footprint
; - Left-only Taskbar Pill: Weather, CPU, GPU, RAM & Network Speed
; - Compact 4-Tab Flyout: Weather, Resources, Session Stats & Settings
; - Native Telemetry (Win32 + NVML Direct + Optional HWiNFO64 Shared Memory)
; ==============================================================================

global APP_VER := "v10"
global INI_PATH := A_ScriptDir "\System_Hub_Lite.ini"
global S := A_ScreenDPI / 96.0
global g_isExiting := false

; --- Configuration ---
global cfg := Map(
    "city", "Cairo, Egypt",
    "lat", "30.0444",
    "lon", "31.2357",
    "unit", "C",
    "pillOpacity", 88,
    "showWeather", 1,
    "showCpu", 1,
    "showGpu", 1,
    "showRam", 1,
    "showNet", 1,
    "pinned", 0,
    "barMonitor", "Main",
    "flyoutMon", "Auto"
)
LoadConfig()

; --- Weather Data Model ---
global wData := Map(
    "loaded", false, "temp", 0, "feels", 0, "high", 0, "low", 0,
    "code", 0, "isDay", 1, "desc", "Loading...", "humidity", 0, "wind", 0,
    "updated", "Updating...", "days", []
)

; --- System Telemetry Model ---
global sysData := Map(
    "cpu", 0, "ramPct", 0, "ramUsed", 0.0, "ramTotal", 0.0,
    "gpuReady", false, "gpuName", "GPU", "gpuLoad", 0, "gpuTemp", 0,
    "vramUsed", 0.0, "vramTotal", 0.0, "gpuFan", -1, "gpuWatts", 0,
    "cpuTemp", -1, "cpuWatts", -1, "cpuFanRpm", -1, "hwinfoActive", false,
    "netDown", 0.0, "netUp", 0.0,
    "cpuHist", [], "gpuHist", []
)

; --- Session Stats (In-Memory Only, Zero Disk Overhead) ---
global sessionStartTick := A_TickCount
global sessionDownBytes := 0.0
global sessionUpBytes := 0.0
global peakCpu := 0
global peakRam := 0
global peakGpu := 0

; --- Internal Counters & GDI+ Cache ---
global prevIdle := 0, prevKern := 0, prevUser := 0
global prevNetIn := 0, prevNetOut := 0, prevNetTick := 0
global hNvml := 0, hGpuDev := 0
global gdiToken := 0
global famRegular := 0, famSemi := 0
global fontCache := Map(), fmtCache := Map(), brushCache := Map(), penCache := Map()
global pillSurface := ""
global flySurface := ""
global attachedTaskbar := 0, attachedTaskbar2 := 0
global lastPillX := -9999, lastPillY := -9999, lastPillW := -1
global lastPill2X := -9999, lastPill2Y := -9999, lastPill2W := -1

; --- UI State ---
global pillW := 430, pillH := 42
global flyW := 412, flyH := 592
global flyVisible := false
global lastFlyoutOpenTick := 0
global activeTab := 2 ; 1=Weather, 2=Resources, 3=Drives, 4=Apps, 5=Stats, 6=Clean, 7=Settings
global pillHover := false
global hoverHitIdx := 0
global flyHits := []
global cityGui := 0
global liveApps := []
global appsSort := ""
global appsScroll := 0
global lastAppsTick := 0
global netTest := Map("busy", false, "status", "", "pingMs", -1, "downMbps", -1.0, "upMbps", -1.0)
global driveParts := []
global smartDrives := []
global benchResults := Map()
global cleanData := Map("scanned", false, "userTemp", 0.0, "winTemp", 0.0, "shader", 0.0, "status", "Ready to boost RAM & clear temporary cache")
global hHandCursor := DllCall("LoadCursor", "Ptr", 0, "Ptr", 32649, "Ptr")
global hArrowCursor := DllCall("LoadCursor", "Ptr", 0, "Ptr", 32512, "Ptr")

; --- Initialize ---
InitGDIPlus()
InitNVML()
InitTrayMenu()

; --- Create Layered Windows ---
global pillGui := Gui("-DPIScale -Caption +ToolWindow +E0x80000 +E0x08000000", "SysHubLite_Pill")
pillGui.Show("Hide x0 y0 w" Px(pillW) " h" Px(pillH))
global pillHwnd := pillGui.Hwnd

global pill2Gui := Gui("-DPIScale -Caption +ToolWindow +E0x80000 +E0x08000000", "SysHubLite_Pill2")
pill2Gui.Show("Hide x0 y0 w" Px(pillW) " h" Px(pillH))
global pill2Hwnd := pill2Gui.Hwnd

global flyGui := Gui("-DPIScale +AlwaysOnTop -Caption +ToolWindow +E0x80000", "SysHubLite_Flyout")
flyGui.Show("Hide x0 y0 w" Px(flyW) " h" Px(flyH))
global flyHwnd := flyGui.Hwnd

AttachToTaskbar()

; --- Window Messages ---
OnMessage(0x0201, OnLButtonDown)
OnMessage(0x0203, OnLButtonDown)
OnMessage(0x0204, OnRButtonDown)
OnMessage(0x0200, OnMouseMove)
OnMessage(0x0020, OnSetCursor)
OnMessage(0x020A, OnMouseWheel)
OnMessage(0x0111, OnAhkManagerOpenGui)
OnMessage(0x5523, OnAhkManagerDirectIpc)
OnMessage(0x0404, OnAhkTrayDblClick)
OnMessage(0x0018, OnAhkScriptShow)
OnExit(CleanupAndExit)
OnMessage(0x0010, (wP, lP, msg, hwnd) => (hwnd == A_ScriptHwnd ? (g_isExiting := true, ExitApp()) : ""))

; Handle Explorer restart gracefully
try {
    tbCreatedMsg := DllCall("user32\RegisterWindowMessageW", "WStr", "TaskbarCreated", "UInt")
    if (tbCreatedMsg)
        OnMessage(tbCreatedMsg, (*) => SetTimer(() => Reload(), -1200))
}

; --- Initial Render & Reveal ---
UpdateSystemStats()
PositionPill(true)
DrawPill()
if (cfg["barMonitor"] = "Main" || cfg["barMonitor"] = "Both")
    DllCall("SetWindowPos", "Ptr", pillHwnd, "Ptr", 0, "Int", 0, "Int", 0, "Int", 0, "Int", 0, "UInt", 0x0053)
if ((cfg["barMonitor"] = "2nd" || cfg["barMonitor"] = "Both") && attachedTaskbar2)
    DllCall("SetWindowPos", "Ptr", pill2Hwnd, "Ptr", 0, "Int", 0, "Int", 0, "Int", 0, "Int", 0, "UInt", 0x0053)

; --- Lightweight Timers ---
SetTimer(() => FetchWeather(), -250)
SetTimer(FetchWeather, 900000)      ; Refresh weather every 15 min
SetTimer(TickFast, 1500)            ; Telemetry update every 1.5s
SetTimer(KeepTaskbarPillOnTop, 50)  ; Keep pill visible in taskbar Z-order
SetTimer(CheckOutsideClick, 150)    ; Auto-close unpinned flyout on outside click
SetTimer(TrimMemory, 60000)         ; Keep RAM footprint minimal
TrimMemory()
return

; ==============================================================================
; CONFIGURATION & TRAY MENU
; ==============================================================================

Px(v) => Round(v * S)

TrimMemory() {
    try DllCall("SetProcessWorkingSetSize", "Ptr", DllCall("GetCurrentProcess", "Ptr"), "UPtr", -1, "UPtr", -1)
}

LoadConfig() {
    global cfg, INI_PATH
    if !FileExist(INI_PATH)
        return
    cfg["city"]        := IniRead(INI_PATH, "General", "city", cfg["city"])
    cfg["lat"]         := IniRead(INI_PATH, "General", "lat", cfg["lat"])
    cfg["lon"]         := IniRead(INI_PATH, "General", "lon", cfg["lon"])
    cfg["unit"]        := IniRead(INI_PATH, "General", "unit", cfg["unit"])
    cfg["pillOpacity"] := Integer(IniRead(INI_PATH, "General", "pillOpacity", cfg["pillOpacity"]))
    cfg["barMonitor"]  := IniRead(INI_PATH, "Bar", "barMonitor", cfg["barMonitor"])
    cfg["flyoutMon"]   := IniRead(INI_PATH, "Bar", "flyoutMon", cfg["flyoutMon"])
    cfg["showWeather"] := Integer(IniRead(INI_PATH, "Bar", "showWeather", cfg["showWeather"]))
    cfg["showCpu"]     := Integer(IniRead(INI_PATH, "Bar", "showCpu", cfg["showCpu"]))
    cfg["showGpu"]     := Integer(IniRead(INI_PATH, "Bar", "showGpu", cfg["showGpu"]))
    cfg["showRam"]     := Integer(IniRead(INI_PATH, "Bar", "showRam", cfg["showRam"]))
    cfg["showNet"]     := Integer(IniRead(INI_PATH, "Bar", "showNet", cfg["showNet"]))
    cfg["pinned"]         := Integer(IniRead(INI_PATH, "General", "pinned", cfg["pinned"]))
}

SaveConfig() {
    global cfg, INI_PATH
    try {
        IniWrite(cfg["city"], INI_PATH, "General", "city")
        IniWrite(cfg["lat"], INI_PATH, "General", "lat")
        IniWrite(cfg["lon"], INI_PATH, "General", "lon")
        IniWrite(cfg["unit"], INI_PATH, "General", "unit")
        IniWrite(cfg["pillOpacity"], INI_PATH, "General", "pillOpacity")
        IniWrite(cfg["pinned"], INI_PATH, "General", "pinned")
        IniWrite(cfg["barMonitor"], INI_PATH, "Bar", "barMonitor")
        IniWrite(cfg["flyoutMon"], INI_PATH, "Bar", "flyoutMon")
        IniWrite(cfg["showWeather"], INI_PATH, "Bar", "showWeather")
        IniWrite(cfg["showCpu"], INI_PATH, "Bar", "showCpu")
        IniWrite(cfg["showGpu"], INI_PATH, "Bar", "showGpu")
        IniWrite(cfg["showRam"], INI_PATH, "Bar", "showRam")
        IniWrite(cfg["showNet"], INI_PATH, "Bar", "showNet")
    }
}

IsStartupEnabled() {
    try {
        val := RegRead("HKCU\Software\Microsoft\Windows\CurrentVersion\Run", "SystemHubLite")
        return (val != "")
    }
    return false
}

ToggleStartup() {
    if (IsStartupEnabled()) {
        try RegDelete("HKCU\Software\Microsoft\Windows\CurrentVersion\Run", "SystemHubLite")
    } else {
        cmd := A_IsCompiled ? ('"' A_ScriptFullPath '"') : ('"' A_AhkPath '" "' A_ScriptFullPath '"')
        try RegWrite(cmd, "REG_SZ", "HKCU\Software\Microsoft\Windows\CurrentVersion\Run", "SystemHubLite")
    }
}

InitTrayMenu() {
    A_IconTip := "System Hub Lite (" APP_VER ")"
    A_TrayMenu.Delete()
    A_TrayMenu.Add("Open Monitor", (*) => ToggleFlyout())
    A_TrayMenu.Add("Refresh Weather", (*) => FetchWeather())
    A_TrayMenu.Add("Change City...", (*) => OpenCityPicker())
    A_TrayMenu.Add()
    A_TrayMenu.Add("Reload", (*) => Reload())
    A_TrayMenu.Add("Exit", (*) => (g_isExiting := true, ExitApp()))
    A_TrayMenu.Default := "Open Monitor"
}

; ==============================================================================
; LEFT-ONLY TASKBAR EMBEDDING & POSITIONING
; ==============================================================================

AttachToTaskbar() {
    global pillHwnd, pill2Hwnd, attachedTaskbar, attachedTaskbar2, cfg
    static reloadPending := false, lastTriedTb := 0, lastTriedTb2 := 0
    changed := false
    show1 := (cfg["barMonitor"] = "Main" || cfg["barMonitor"] = "Both")
    show2 := (cfg["barMonitor"] = "2nd" || cfg["barMonitor"] = "Both")

    ; Screen 1 (Primary Taskbar)
    hTb := WinExist("ahk_class Shell_TrayWnd")
    if (hTb && !reloadPending && !DllCall("user32\IsWindow", "Ptr", pillHwnd)) {
        reloadPending := true
        SetTimer(() => Reload(), -800)
        return false
    }
    if (!show1) {
        DllCall("ShowWindow", "Ptr", pillHwnd, "Int", 0)
    } else if (!hTb) {
        attachedTaskbar := 0, lastTriedTb := 0
    } else if (!(attachedTaskbar = hTb && DllCall("GetAncestor", "Ptr", pillHwnd, "UInt", 1, "Ptr") = hTb)) {
        if (!(lastTriedTb = hTb && attachedTaskbar = 0)) {
            lastTriedTb := hTb
            DllCall("SetParent", "Ptr", pillHwnd, "Ptr", hTb, "Ptr")
            attachedTaskbar := (DllCall("GetAncestor", "Ptr", pillHwnd, "UInt", 1, "Ptr") = hTb) ? hTb : 0
            changed := true
        }
    }

    ; Screen 2 (Secondary Taskbar)
    hTb2 := WinExist("ahk_class Shell_SecondaryTrayWnd")
    if (!show2 || !hTb2) {
        DllCall("ShowWindow", "Ptr", pill2Hwnd, "Int", 0)
        if (!hTb2)
            attachedTaskbar2 := 0, lastTriedTb2 := 0
    } else if (!(attachedTaskbar2 = hTb2 && DllCall("GetAncestor", "Ptr", pill2Hwnd, "UInt", 1, "Ptr") = hTb2)) {
        if (!(lastTriedTb2 = hTb2 && attachedTaskbar2 = 0)) {
            lastTriedTb2 := hTb2
            DllCall("SetParent", "Ptr", pill2Hwnd, "Ptr", hTb2, "Ptr")
            attachedTaskbar2 := (DllCall("GetAncestor", "Ptr", pill2Hwnd, "UInt", 1, "Ptr") = hTb2) ? hTb2 : 0
            changed := true
        }
    }
    return changed
}

CalcPillWidth() {
    global cfg, sysData
    w := 14 ; left + right padding
    cnt := 0
    if (cfg["showWeather"]) {
        w += 108, cnt++
    }
    if (cfg["showCpu"]) {
        w += 84, cnt++
    }
    if (cfg["showGpu"] && sysData["gpuReady"]) {
        w += 84, cnt++
    }
    if (cfg["showRam"]) {
        w += 92, cnt++
    }
    if (cfg["showNet"]) {
        w += 72, cnt++
    }
    if (cnt = 0)
        return 90
    w += (cnt - 1) * 14 ; dividers & gaps
    return w
}

PositionPill(force := false) {
    global pillHwnd, pill2Hwnd, pillW, pillH, lastPillX, lastPillY, lastPillW, lastPill2X, lastPill2Y, lastPill2W, cfg
    pillW := CalcPillWidth()
    physW := Px(pillW), physH := Px(pillH)
    show1 := (cfg["barMonitor"] = "Main" || cfg["barMonitor"] = "Both")
    show2 := (cfg["barMonitor"] = "2nd" || cfg["barMonitor"] = "Both")

    ; Screen 1
    if (show1) {
        hTb := WinExist("ahk_class Shell_TrayWnd")
        tbLeft := 0, tbTop := A_ScreenHeight - Px(48), tbW := A_ScreenWidth, tbH := Px(48)
        if (hTb) {
            rc := Buffer(16, 0)
            if DllCall("GetWindowRect", "Ptr", hTb, "Ptr", rc) {
                tbLeft := NumGet(rc, 0, "Int"), tbTop := NumGet(rc, 4, "Int")
                tbW := NumGet(rc, 8, "Int") - tbLeft, tbH := NumGet(rc, 12, "Int") - tbTop
            }
        }
        isChild := (hTb && DllCall("GetAncestor", "Ptr", pillHwnd, "UInt", 1, "Ptr") = hTb)
        relX := Max(4, Min(tbW - physW - 4, Px(8)))
        relY := Max(0, Min(tbH - physH, Floor((tbH - physH) / 2)))
        finX := isChild ? relX : (tbLeft + relX)
        finY := isChild ? relY : (tbTop + relY)
        zIns := isChild ? 0 : -1
        if (force || finX != lastPillX || finY != lastPillY || physW != lastPillW) {
            DllCall("SetWindowPos", "Ptr", pillHwnd, "Ptr", zIns, "Int", finX, "Int", finY, "Int", physW, "Int", physH, "UInt", 0x0050)
            lastPillX := finX, lastPillY := finY, lastPillW := physW
        }
    } else {
        DllCall("ShowWindow", "Ptr", pillHwnd, "Int", 0)
    }

    ; Screen 2
    hTb2 := WinExist("ahk_class Shell_SecondaryTrayWnd")
    if (show2 && hTb2) {
        tbLeft2 := 0, tbTop2 := 0, tbW2 := A_ScreenWidth, tbH2 := Px(48)
        rc2 := Buffer(16, 0)
        if DllCall("GetWindowRect", "Ptr", hTb2, "Ptr", rc2) {
            tbLeft2 := NumGet(rc2, 0, "Int"), tbTop2 := NumGet(rc2, 4, "Int")
            tbW2 := NumGet(rc2, 8, "Int") - tbLeft2, tbH2 := NumGet(rc2, 12, "Int") - tbTop2
        }
        isChild2 := (DllCall("GetAncestor", "Ptr", pill2Hwnd, "UInt", 1, "Ptr") = hTb2)
        relX2 := Max(4, Min(tbW2 - physW - 4, Px(8)))
        relY2 := Max(0, Min(tbH2 - physH, Floor((tbH2 - physH) / 2)))
        finX2 := isChild2 ? relX2 : (tbLeft2 + relX2)
        finY2 := isChild2 ? relY2 : (tbTop2 + relY2)
        zIns2 := isChild2 ? 0 : -1
        if (force || finX2 != lastPill2X || finY2 != lastPill2Y || physW != lastPill2W) {
            DllCall("SetWindowPos", "Ptr", pill2Hwnd, "Ptr", zIns2, "Int", finX2, "Int", finY2, "Int", physW, "Int", physH, "UInt", 0x0050)
            lastPill2X := finX2, lastPill2Y := finY2, lastPill2W := physW
        }
    } else {
        DllCall("ShowWindow", "Ptr", pill2Hwnd, "Int", 0)
    }
}

KeepTaskbarPillOnTop() {
    global attachedTaskbar, attachedTaskbar2, pillHwnd, pill2Hwnd, cfg
    show1 := (cfg["barMonitor"] = "Main" || cfg["barMonitor"] = "Both")
    show2 := (cfg["barMonitor"] = "2nd" || cfg["barMonitor"] = "Both")
    if (show1 && attachedTaskbar && pillHwnd) {
        prev := DllCall("GetWindow", "Ptr", pillHwnd, "UInt", 3, "Ptr")
        if (prev != 0)
            DllCall("SetWindowPos", "Ptr", pillHwnd, "Ptr", 0, "Int", 0, "Int", 0, "Int", 0, "Int", 0, "UInt", 0x4013)
    }
    if (show2 && attachedTaskbar2 && pill2Hwnd) {
        prev2 := DllCall("GetWindow", "Ptr", pill2Hwnd, "UInt", 3, "Ptr")
        if (prev2 != 0)
            DllCall("SetWindowPos", "Ptr", pill2Hwnd, "Ptr", 0, "Int", 0, "Int", 0, "Int", 0, "Int", 0, "UInt", 0x4013)
    }
}

OnAhkManagerDirectIpc(wParam, lParam, msg, hwnd) {
    SetTimer(() => ShowFlyout(), -10)
    return 1
}

OnAhkManagerOpenGui(wParam, lParam, msg, hwnd) {
    cmdId := wParam & 0xFFFF
    if (cmdId = 65300 || cmdId = 65406) {
        SetTimer(() => ShowFlyout(), -10)
        return 0
    }
}

OnAhkTrayDblClick(wParam, lParam, msg, hwnd) {
    if (lParam = 0x0203) {
        SetTimer(() => ToggleFlyout(), -10)
        return 0
    }
}

OnAhkScriptShow(wParam, lParam, msg, hwnd) {
    global flyHwnd, flyVisible
    if (wParam = 1) {
        if (hwnd = A_ScriptHwnd) {
            SetTimer(() => (WinHide("ahk_id " A_ScriptHwnd), ShowFlyout()), -1)
            return 0
        }
        if (hwnd = flyHwnd && !flyVisible)
            SetTimer(() => ShowFlyout(), -1)
    }
}

TickFast() {
    global flyVisible
    if AttachToTaskbar()
        PositionPill(true)
    else
        PositionPill(false)
    UpdateSystemStats()
    DrawPill()
    if (flyVisible) {
        if (activeTab = 4 && (A_TickCount - lastAppsTick) >= 3000)
            RefreshLiveApps()
        DrawFlyout()
    }
}

; ==============================================================================
; FLYOUT SHOW / HIDE / INTERACTION
; ==============================================================================

ToggleFlyout(srcHwnd := 0) {
    global flyVisible
    if (flyVisible)
        HideFlyout()
    else
        ShowFlyout(0, srcHwnd)
}

GetSmartFlyoutY(monIdx, physH, pillY := 0, usePillRef := false) {
    MonitorGet(monIdx, &fL, &fT, &fR, &fB)
    MonitorGetWorkArea(monIdx, &wL, &wT, &wR, &wB)
    bottomEdge := wB

    ; Also check actual taskbar rect on this monitor (Win11 secondary taskbars may not shrink WorkArea)
    for cls in ["Shell_TrayWnd", "Shell_SecondaryTrayWnd"] {
        hTb := WinExist("ahk_class " cls)
        if (!hTb)
            continue
        rc := Buffer(16, 0)
        if DllCall("GetWindowRect", "Ptr", hTb, "Ptr", rc) {
            tbL := NumGet(rc, 0, "Int"), tbT := NumGet(rc, 4, "Int")
            tbR := NumGet(rc, 8, "Int"), tbB := NumGet(rc, 12, "Int")
            cx := (tbL + tbR) // 2, cy := (tbT + tbB) // 2
            if (cx >= fL && cx < fR && cy >= fT && cy < fB) {
                if (tbT > fT + ((fB - fT) // 2) && tbT < bottomEdge)
                    bottomEdge := tbT
            }
        }
    }

    if (usePillRef && pillY > fT && pillY < (fB - Px(28)) && pillY > (fB - Px(110)))
        bottomEdge := Min(bottomEdge, pillY)

    fy := bottomEdge - physH - Px(6)
    return Max(wT + Px(8), Min(bottomEdge - physH - Px(4), fy))
}

ShowFlyout(tab := 0, srcHwnd := 0) {
    global flyGui, flyHwnd, flyW, flyH, flyVisible, lastFlyoutOpenTick, activeTab, pillHwnd, pill2Hwnd, cfg
    lastFlyoutOpenTick := A_TickCount
    if (tab >= 1 && tab <= 7)
        activeTab := tab

    physW := Px(flyW), physH := Px(flyH)
    fMonMode := cfg.Has("flyoutMon") ? cfg["flyoutMon"] : "Auto"
    monIdx := MonitorGetPrimary()
    usePillRef := false
    py1 := 0

    if (fMonMode = "Main") {
        monIdx := MonitorGetPrimary()
    } else if (fMonMode = "2nd" && MonitorGetCount() >= 2) {
        Loop MonitorGetCount() {
            if (A_Index != monIdx) {
                monIdx := A_Index
                break
            }
        }
    } else {
        anchorHwnd := srcHwnd ? srcHwnd : ((cfg["barMonitor"] = "2nd" && WinExist("ahk_class Shell_SecondaryTrayWnd")) ? pill2Hwnd : pillHwnd)
        rc := Buffer(16, 0)
        if DllCall("GetWindowRect", "Ptr", anchorHwnd, "Ptr", rc) {
            px1 := NumGet(rc, 0, "Int"), py1 := NumGet(rc, 4, "Int")
            cx := px1 + 10, cy := py1 + 10
            Loop MonitorGetCount() {
                MonitorGet(A_Index, &l, &t, &r, &b)
                if (cx >= l && cx < r && cy >= t && cy < b) {
                    monIdx := A_Index
                    usePillRef := true
                    break
                }
            }
        }
    }

    MonitorGetWorkArea(monIdx, &mL, &mT, &mR, &mB)
    fx := Max(mL + Px(8), Min(mR - physW - Px(8), mL + Px(12)))
    fy := GetSmartFlyoutY(monIdx, physH, py1, usePillRef)

    wasVisible := flyVisible
    flyVisible := true
    if (activeTab = 3 && driveParts.Length = 0)
        RefreshDrivesList()
    if (activeTab = 4 && liveApps.Length = 0)
        SetTimer(() => (RefreshLiveApps(), flyVisible && activeTab = 4 ? DrawFlyout() : ""), -20)
    if (activeTab = 6 && !cleanData["scanned"])
        SetTimer(() => ScanCleanSizes(), -20)
    DrawFlyout()
    if (!wasVisible)
        flyGui.Show("NA x" fx " y" fy " w" physW " h" physH)
    else
        try flyGui.Move(fx, fy, physW, physH)
    DllCall("SetWindowPos", "Ptr", flyHwnd, "Ptr", -1, "Int", fx, "Int", fy, "Int", physW, "Int", physH, "UInt", 0x0050)
}

HideFlyout() {
    global flyGui, flyVisible, hoverHitIdx
    flyVisible := false
    hoverHitIdx := 0
    flyGui.Hide()
}

CheckOutsideClick() {
    global flyVisible, lastFlyoutOpenTick, flyHwnd, pillHwnd, pill2Hwnd, cfg, cityGui
    if (!flyVisible || cfg["pinned"] || (A_TickCount - lastFlyoutOpenTick) < 450)
        return
    if (IsObject(cityGui)) {
        try if WinExist("ahk_id " cityGui.Hwnd)
            return
    }
    if (GetKeyState("LButton", "P") || GetKeyState("RButton", "P")) {
        MouseGetPos(, , &mWin)
        if (mWin != flyHwnd && mWin != pillHwnd && mWin != pill2Hwnd)
            HideFlyout()
    }
}

OnLButtonDown(wParam, lParam, msg, hwnd) {
    global pillHwnd, pill2Hwnd, flyHwnd, flyHits, activeTab, cfg, S
    if (hwnd = pillHwnd || hwnd = pill2Hwnd) {
        ToggleFlyout(hwnd)
        return 0
    }
    if (hwnd != flyHwnd)
        return
    mx := (lParam & 0xFFFF) / S
    my := ((lParam >> 16) & 0xFFFF) / S
    for hit in flyHits {
        if (mx >= hit.x && mx <= hit.x + hit.w && my >= hit.y && my <= hit.y + hit.h) {
            HandleFlyoutAction(hit.action, hit.param)
            return 0
        }
    }
    return 0
}

OnRButtonDown(wParam, lParam, msg, hwnd) {
    global pillHwnd, pill2Hwnd
    if (hwnd = pillHwnd || hwnd = pill2Hwnd) {
        A_TrayMenu.Show()
        return 0
    }
}

OnMouseMove(wParam, lParam, msg, hwnd) {
    global pillHwnd, pill2Hwnd, flyHwnd, pillHover, flyHits, hoverHitIdx, S
    if (hwnd = pillHwnd || hwnd = pill2Hwnd) {
        if (!pillHover) {
            pillHover := true
            DrawPill()
            SetTimer(CheckPillLeave, 80)
        }
        return
    }
    if (hwnd = flyHwnd) {
        mx := (lParam & 0xFFFF) / S
        my := ((lParam >> 16) & 0xFFFF) / S
        newIdx := 0
        for idx, hit in flyHits {
            if (mx >= hit.x && mx <= hit.x + hit.w && my >= hit.y && my <= hit.y + hit.h) {
                newIdx := idx
                break
            }
        }
        if (newIdx != hoverHitIdx) {
            hoverHitIdx := newIdx
            DrawFlyout()
        }
    }
}

CheckPillLeave() {
    global pillHover, pillHwnd, pill2Hwnd
    MouseGetPos(, , &mWin)
    if (mWin != pillHwnd && mWin != pill2Hwnd) {
        pillHover := false
        SetTimer(CheckPillLeave, 0)
        DrawPill()
    }
}

OnSetCursor(wParam, lParam, msg, hwnd) {
    global pillHwnd, pill2Hwnd, flyHwnd, hoverHitIdx, S
    static hHand := DllCall("LoadCursor", "Ptr", 0, "Ptr", 32649, "Ptr")
    static hArrow := DllCall("LoadCursor", "Ptr", 0, "Ptr", 32512, "Ptr")
    if (hwnd = pillHwnd || hwnd = pill2Hwnd || (hwnd = flyHwnd && hoverHitIdx > 0)) {
        DllCall("SetCursor", "Ptr", hHand)
        return 1
    }
    if (hwnd = flyHwnd) {
        DllCall("SetCursor", "Ptr", hArrow)
        return 1
    }
}

OnMouseWheel(wParam, lParam, msg, hwnd) {
    global flyHwnd, flyVisible, activeTab, appsScroll, liveApps
    if (!flyVisible || activeTab != 4)
        return
    MouseGetPos(, , &mWin)
    if (mWin != flyHwnd)
        return
    delta := (wParam >> 16) & 0xFFFF
    if (delta > 32767)
        delta -= 65536
    maxSc := Max(0, liveApps.Length - 8)
    if (delta > 0 && appsScroll > 0) {
        appsScroll := Max(0, appsScroll - 1)
        DrawFlyout()
    } else if (delta < 0 && appsScroll < maxSc) {
        appsScroll := Min(maxSc, appsScroll + 1)
        DrawFlyout()
    }
    return 0
}

HandleFlyoutAction(action, param) {
    global activeTab, cfg, flyVisible, lastFlyoutOpenTick
    switch action {
        case "tab":
            activeTab := Integer(param)
            if (activeTab = 3)
                RefreshDrivesList()
            else if (activeTab = 4)
                SetTimer(() => (RefreshLiveApps(), flyVisible && activeTab = 4 ? DrawFlyout() : ""), -15)
            else if (activeTab = 6)
                SetTimer(() => ScanCleanSizes(), -15)
            DrawFlyout()
        case "appsSort":
            appsSort := (appsSort = param) ? "" : param
            appsScroll := 0
            SortLiveApps()
            DrawFlyout()
        case "appsUp":
            if (appsScroll > 0) {
                appsScroll := Max(0, appsScroll - 1)
                DrawFlyout()
            }
        case "appsDown":
            maxSc := Max(0, liveApps.Length - 8)
            if (appsScroll < maxSc) {
                appsScroll := Min(maxSc, appsScroll + 1)
                DrawFlyout()
            }
        case "killApp":
            KillAppGroup(param)
            SetTimer(() => (RefreshLiveApps(), flyVisible && activeTab = 4 ? DrawFlyout() : ""), -250)
        case "netSpeedTest":
            StartNetworkSpeedTest()
        case "driveSpeedTest":
            StartDriveSpeedTest(param)
        case "refreshDrives":
            RefreshDrivesList()
            ReadHWiNFOSensors()
            DrawFlyout()
        case "boostRam":
            RunRamBoost()
        case "cleanMode":
            RunCleanMode(param)
        case "cleanAll":
            RunCleanAll()
        case "setBarMon":
            cfg["barMonitor"] := param
            SaveConfig()
            AttachToTaskbar()
            PositionPill(true)
            DrawPill()
            DrawFlyout()
        case "setFlyoutMon":
            lastFlyoutOpenTick := A_TickCount
            cfg["flyoutMon"] := param
            DrawFlyout()
            SetTimer(() => (SaveConfig(), ShowFlyout(activeTab)), -15)
        case "pin":
            cfg["pinned"] := cfg["pinned"] ? 0 : 1
            SaveConfig()
            DrawFlyout()
        case "refresh":
            UpdateSystemStats()
            FetchWeather()
            if (activeTab = 3)
                RefreshDrivesList()
            else if (activeTab = 4)
                RefreshLiveApps()
            else if (activeTab = 6)
                ScanCleanSizes()
            DrawPill()
            DrawFlyout()
        case "close":
            HideFlyout()
        case "city":
            OpenCityPicker()
        case "toggle":
            cfg[param] := cfg[param] ? 0 : 1
            SaveConfig()
            PositionPill(true)
            DrawPill()
            DrawFlyout()
        case "unit":
            cfg["unit"] := (cfg["unit"] = "C") ? "F" : "C"
            SaveConfig()
            DrawPill()
            DrawFlyout()
        case "opDown":
            cfg["pillOpacity"] := Max(0, cfg["pillOpacity"] - 10)
            SaveConfig()
            DrawPill()
            DrawFlyout()
        case "opUp":
            cfg["pillOpacity"] := Min(100, cfg["pillOpacity"] + 10)
            SaveConfig()
            DrawPill()
            DrawFlyout()
        case "startup":
            ToggleStartup()
            DrawFlyout()
    }
}

; ==============================================================================
; SIMPLE DARK CITY PICKER (OPEN-METEO GEOCODING)
; ==============================================================================

OpenCityPicker() {
    global cityGui, cfg
    if (IsObject(cityGui)) {
        try cityGui.Destroy()
    }
    cityGui := Gui("+AlwaysOnTop -MinimizeBox -MaximizeBox", "Change City")
    cityGui.BackColor := "121216"
    cityGui.SetFont("s10 cE2E8F0", "Segoe UI")
    cityGui.Add("Text", "x14 y12 w260 c94A3B8", "Enter city name (e.g. Cairo, London, Dubai):")
    ed := cityGui.Add("Edit", "x14 y36 w200 h26 Background1C1E26 cF8FAFC -E0x200", "")
    btnSearch := cityGui.Add("Button", "x220 y35 w72 h28 Default", "Search")
    lb := cityGui.Add("ListBox", "x14 y74 w278 h140 Background181A22 cE2E8F0")
    statusTxt := cityGui.Add("Text", "x14 y220 w278 c64748B", "Pick a preset or search any city.")

    presets := [
        {name: "Cairo, Egypt", lat: "30.0444", lon: "31.2357"},
        {name: "Alexandria, Egypt", lat: "31.2001", lon: "29.9187"},
        {name: "Riyadh, Saudi Arabia", lat: "24.7136", lon: "46.6753"},
        {name: "Dubai, UAE", lat: "25.2048", lon: "55.2708"},
        {name: "London, UK", lat: "51.5074", lon: "-0.1278"},
        {name: "New York, USA", lat: "40.7128", lon: "-74.0060"}
    ]
    currentList := presets.Clone()
    for p in currentList
        lb.Add([p.name])

    btnSearch.OnEvent("Click", (*) => (
        q := Trim(ed.Value),
        q != "" ? DoCitySearch(q, lb, statusTxt, &currentList) : ""
    ))
    lb.OnEvent("DoubleClick", (*) => ApplyPickedCity(lb, currentList))
    btnApply := cityGui.Add("Button", "x14 y244 w134 h30", "Apply Selected")
    btnCancel := cityGui.Add("Button", "x158 y244 w134 h30", "Cancel")
    btnApply.OnEvent("Click", (*) => ApplyPickedCity(lb, currentList))
    btnCancel.OnEvent("Click", (*) => cityGui.Destroy())
    cityGui.Show("w306 h286")
}

DoCitySearch(query, lb, statusTxt, &currentList) {
    statusTxt.Value := "Searching..."
    url := "https://geocoding-api.open-meteo.com/v1/search?name=" UriEncode(query) "&count=6&language=en&format=json"
    txt := HttpGet(url)
    if (!txt) {
        statusTxt.Value := "Network error. Try again."
        return
    }
    try {
        d := JsonParse(txt)
        if (!d.Has("results") || d["results"].Length = 0) {
            statusTxt.Value := "No cities found."
            return
        }
        lb.Delete()
        currentList := []
        for item in d["results"] {
            nm := item.Has("name") ? item["name"] : query
            ct := item.Has("country") ? (", " item["country"]) : ""
            entry := {name: nm ct, lat: String(item["latitude"]), lon: String(item["longitude"])}
            currentList.Push(entry)
            lb.Add([entry.name])
        }
        lb.Choose(1)
        statusTxt.Value := "Double-click or click Apply."
    } catch {
        statusTxt.Value := "Could not parse results."
    }
}

ApplyPickedCity(lb, currentList) {
    global cfg, cityGui, wData, flyVisible
    idx := lb.Value
    if (idx < 1 || idx > currentList.Length)
        return
    sel := currentList[idx]
    cfg["city"] := sel.name
    cfg["lat"] := sel.lat
    cfg["lon"] := sel.lon
    SaveConfig()
    wData["loaded"] := false
    wData["desc"] := "Loading..."
    try cityGui.Destroy()
    DrawPill()
    if (flyVisible)
        DrawFlyout()
    SetTimer(() => FetchWeather(), -50)
}

; ==============================================================================
; NATIVE TELEMETRY ENGINE (CPU, RAM, GPU, NETWORK, OPTIONAL HWINFO64)
; ==============================================================================

UpdateSystemStats() {
    global sysData, sessionDownBytes, sessionUpBytes, peakCpu, peakRam, peakGpu

    sysData["cpu"] := GetCpuUsage()
    ram := GetRamInfo()
    sysData["ramPct"]   := ram.pct
    sysData["ramUsed"]  := ram.used
    sysData["ramTotal"] := ram.total

    net := GetNetworkSpeed()
    sysData["netDown"] := net.down
    sysData["netUp"]   := net.up
    sessionDownBytes += net.dIn
    sessionUpBytes   += net.dOut

    ReadNVML()
    ReadHWiNFOSensors()

    if (sysData["cpu"] > peakCpu)
        peakCpu := sysData["cpu"]
    if (sysData["ramPct"] > peakRam)
        peakRam := sysData["ramPct"]
    if (sysData["gpuReady"] && sysData["gpuLoad"] > peakGpu)
        peakGpu := sysData["gpuLoad"]

    sysData["cpuHist"].Push(sysData["cpu"])
    if (sysData["cpuHist"].Length > 40)
        sysData["cpuHist"].RemoveAt(1)

    sysData["gpuHist"].Push(sysData["gpuReady"] ? sysData["gpuLoad"] : 0)
    if (sysData["gpuHist"].Length > 40)
        sysData["gpuHist"].RemoveAt(1)
}

GetCpuUsage() {
    global prevIdle, prevKern, prevUser
    static idle := Buffer(8, 0), kern := Buffer(8, 0), user := Buffer(8, 0)
    if !DllCall("GetSystemTimes", "Ptr", idle, "Ptr", kern, "Ptr", user)
        return 0
    i := NumGet(idle, 0, "UInt64"), k := NumGet(kern, 0, "UInt64"), u := NumGet(user, 0, "UInt64")
    if (prevKern = 0) {
        prevIdle := i, prevKern := k, prevUser := u
        return 0
    }
    dIdle := i - prevIdle, dKern := k - prevKern, dUser := u - prevUser
    prevIdle := i, prevKern := k, prevUser := u
    total := dKern + dUser
    return total > 0 ? Max(0, Min(100, Round((total - dIdle) * 100 / total))) : 0
}

GetRamInfo() {
    static buf := Buffer(64, 0)
    NumPut("UInt", 64, buf, 0)
    DllCall("GlobalMemoryStatusEx", "Ptr", buf)
    pct := NumGet(buf, 4, "UInt")
    tot := NumGet(buf, 8, "UInt64") / (1024**3)
    avl := NumGet(buf, 16, "UInt64") / (1024**3)
    return {pct: pct, used: Round(tot - avl, 1), total: Round(tot, 1)}
}

GetNetworkSpeed() {
    global prevNetIn, prevNetOut, prevNetTick
    static netBuf := Buffer(0), netBufSz := 0
    sz := netBufSz
    res := DllCall("iphlpapi\GetIfTable", "Ptr", netBuf, "UInt*", &sz, "Int", 0)
    if (res = 122 || netBufSz = 0) {
        netBuf := Buffer(sz + 1024, 0)
        netBufSz := sz + 1024
        sz := netBufSz
        if (DllCall("iphlpapi\GetIfTable", "Ptr", netBuf, "UInt*", &sz, "Int", 0) != 0)
            return {down: 0.0, up: 0.0, dIn: 0, dOut: 0}
    } else if (res != 0) {
        return {down: 0.0, up: 0.0, dIn: 0, dOut: 0}
    }

    count := NumGet(netBuf, 0, "UInt")
    totIn := 0, totOut := 0
    seenMac := Map()
    Loop count {
        off := 4 + (A_Index - 1) * 860
        ifType := NumGet(netBuf, off + 516, "UInt")
        macLen := NumGet(netBuf, off + 528, "UInt")
        oper   := NumGet(netBuf, off + 544, "UInt")
        if ((ifType = 6 || ifType = 71) && oper >= 4 && macLen = 6) {
            macKey := Format("{:02X}{:02X}{:02X}{:02X}{:02X}{:02X}",
                NumGet(netBuf, off + 532, "UChar"), NumGet(netBuf, off + 533, "UChar"),
                NumGet(netBuf, off + 534, "UChar"), NumGet(netBuf, off + 535, "UChar"),
                NumGet(netBuf, off + 536, "UChar"), NumGet(netBuf, off + 537, "UChar"))
            if (macKey = "000000000000" || seenMac.Has(macKey))
                continue
            seenMac[macKey] := true
            totIn  += NumGet(netBuf, off + 552, "UInt")
            totOut += NumGet(netBuf, off + 576, "UInt")
        }
    }

    now := A_TickCount
    if (prevNetTick = 0 || totIn < prevNetIn || totOut < prevNetOut) {
        prevNetIn := totIn, prevNetOut := totOut, prevNetTick := now
        return {down: 0.0, up: 0.0, dIn: 0, dOut: 0}
    }
    dIn := totIn - prevNetIn
    dOut := totOut - prevNetOut
    if ((dIn + dOut) > 524288000) {
        prevNetIn := totIn, prevNetOut := totOut, prevNetTick := now
        return {down: 0.0, up: 0.0, dIn: 0, dOut: 0}
    }
    dt := Max(0.2, (now - prevNetTick) / 1000.0)
    downKB := dIn / 1024.0 / dt
    upKB   := dOut / 1024.0 / dt
    prevNetIn := totIn, prevNetOut := totOut, prevNetTick := now
    return {down: downKB, up: upKB, dIn: dIn, dOut: dOut}
}

InitNVML() {
    global hNvml, hGpuDev, sysData
    paths := [
        A_WinDir "\System32\nvml.dll",
        "C:\Program Files\NVIDIA Corporation\NVSMI\nvml.dll"
    ]
    for p in paths {
        if FileExist(p) {
            hNvml := DllCall("LoadLibrary", "Str", p, "Ptr")
            if (hNvml)
                break
        }
    }
    if (!hNvml)
        return
    if (DllCall("nvml\nvmlInit_v2", "Int") != 0) {
        hNvml := 0
        return
    }
    if (DllCall("nvml\nvmlDeviceGetHandleByIndex_v2", "UInt", 0, "Ptr*", &hGpuDev, "Int") = 0) {
        sysData["gpuReady"] := true
        sysData["gpuName"]  := "NVIDIA GPU (NVML Direct)"
    }
}

ReadNVML() {
    global hNvml, hGpuDev, sysData
    static util := Buffer(8, 0), mem := Buffer(24, 0)
    if (!hNvml || !hGpuDev)
        return
    temp := 0
    if (DllCall("nvml\nvmlDeviceGetTemperature", "Ptr", hGpuDev, "UInt", 0, "UInt*", &temp, "Int") = 0)
        sysData["gpuTemp"] := temp
    if (DllCall("nvml\nvmlDeviceGetUtilizationRates", "Ptr", hGpuDev, "Ptr", util, "Int") = 0)
        sysData["gpuLoad"] := NumGet(util, 0, "UInt")
    if (DllCall("nvml\nvmlDeviceGetMemoryInfo", "Ptr", hGpuDev, "Ptr", mem, "Int") = 0) {
        sysData["vramTotal"] := Round(NumGet(mem, 0, "UInt64") / (1024**3), 1)
        sysData["vramUsed"]  := Round(NumGet(mem, 16, "UInt64") / (1024**3), 1)
    }
    fan := 0
    if (DllCall("nvml\nvmlDeviceGetFanSpeed", "Ptr", hGpuDev, "UInt*", &fan, "Int") = 0)
        sysData["gpuFan"] := fan
    mw := 0
    if (DllCall("nvml\nvmlDeviceGetPowerUsage", "Ptr", hGpuDev, "UInt*", &mw, "Int") = 0)
        sysData["gpuWatts"] := Round(mw / 1000.0)
}

ReadHWiNFOSensors() {
    global sysData, hNvml, smartDrives
    hMap := DllCall("OpenFileMappingW", "UInt", 0x0004, "Int", 0, "WStr", "Global\HWiNFO_SENS_SM2", "Ptr")
    if (!hMap) {
        sysData["hwinfoActive"] := false
        sysData["cpuTemp"]   := -1
        sysData["cpuWatts"]  := -1
        sysData["cpuFanRpm"] := -1
        smartDrives := []
        return
    }
    pView := DllCall("MapViewOfFile", "Ptr", hMap, "UInt", 0x0004, "UInt", 0, "UInt", 0, "UPtr", 0, "Ptr")
    if (!pView) {
        DllCall("CloseHandle", "Ptr", hMap)
        return
    }
    sysData["hwinfoActive"] := true
    sensOff  := NumGet(pView, 20, "UInt")
    sensSize := NumGet(pView, 24, "UInt")
    sensCnt  := NumGet(pView, 28, "UInt")
    readOff  := NumGet(pView, 32, "UInt")
    readSize := NumGet(pView, 36, "UInt")
    readCnt  := NumGet(pView, 40, "UInt")

    drvMap := Map()
    Loop Min(sensCnt, 128) {
        sIdx := A_Index - 1
        sName := StrGet(pView + sensOff + sIdx * sensSize + 8, 128, "CP0")
        if (InStr(sName, "S.M.A.R.T.")) {
            cleanName := Trim(RegExReplace(sName, "^S\.M\.A\.R\.T\.:\s*", ""))
            if (cleanName != "")
                drvMap[sIdx] := {name: cleanName, temp: -1, life: -1, warn: 0}
        }
    }

    foundTemp := -1, foundWatts := -1, foundCpuFan := -1
    foundGpuLoad := -1, foundGpuTemp := -1

    Loop Min(readCnt, 650) {
        base  := pView + readOff + (A_Index - 1) * readSize
        rType := NumGet(base, 0, "UInt")
        sIdx  := NumGet(base, 4, "UInt")
        lbl   := StrGet(base + 12, 128, "CP0")
        val   := NumGet(base, 284, "Double")

        if (drvMap.Has(sIdx)) {
            dObj := drvMap[sIdx]
            if (rType = 1 && dObj.temp < 0 && InStr(lbl, "Temperature"))
                dObj.temp := Round(val)
            else if (InStr(lbl, "Remaining Life") || InStr(lbl, "Drive Life") || InStr(lbl, "Drive Health")) {
                v := Round(val)
                if (v >= 0 && v <= 100)
                    dObj.life := v
            } else if (InStr(lbl, "Percentage Used")) {
                v := Round(val)
                if (v >= 0 && v <= 100)
                    dObj.life := 100 - v
            } else if (InStr(lbl, "Failure") || InStr(lbl, "Warning")) {
                if (val > 0)
                    dObj.warn := 1
            }
            continue
        }

        if (rType = 1) {
            if (foundTemp < 0 && (InStr(lbl, "CPU Package") || InStr(lbl, "Core Max") || InStr(lbl, "Tctl/Tdie") || InStr(lbl, "Core Average")))
                foundTemp := Round(val)
            else if (!hNvml && foundGpuTemp < 0 && InStr(lbl, "GPU") && InStr(lbl, "Temp"))
                foundGpuTemp := Round(val)
        } else if (rType = 5) {
            if (InStr(lbl, "CPU Package Power") || InStr(lbl, "CPU PPT") || InStr(lbl, "Package Power"))
                foundWatts := Round(val)
        } else if (rType = 3) {
            rpm := Round(val)
            if (rpm > 50 && rpm < 15000 && InStr(lbl, "CPU") && foundCpuFan < 0)
                foundCpuFan := rpm
        } else if (rType = 7 && !hNvml) {
            if (foundGpuLoad < 0 && (InStr(lbl, "GPU Core Load") || InStr(lbl, "GPU D3D Usage") || InStr(lbl, "GPU Utilization")))
                foundGpuLoad := Max(0, Min(100, Round(val)))
        }
    }

    arrDrv := []
    for _, dObj in drvMap
        arrDrv.Push(dObj)
    smartDrives := arrDrv

    sysData["cpuTemp"]   := foundTemp
    sysData["cpuWatts"]  := foundWatts
    sysData["cpuFanRpm"] := foundCpuFan
    if (!hNvml && (foundGpuLoad >= 0 || foundGpuTemp > 0)) {
        sysData["gpuReady"] := true
        sysData["gpuName"]  := "GPU (HWiNFO)"
        if (foundGpuLoad >= 0)
            sysData["gpuLoad"] := foundGpuLoad
        if (foundGpuTemp > 0)
            sysData["gpuTemp"] := foundGpuTemp
    }

    DllCall("UnmapViewOfFile", "Ptr", pView)
    DllCall("CloseHandle", "Ptr", hMap)
}

; ==============================================================================
; WEATHER API (OPEN-METEO)
; ==============================================================================

SafeNum(val, def := 0) {
    try {
        if (val = "")
            return def
        return Number(val)
    }
    return def
}

FmtTemp(cVal) {
    global cfg
    if (cfg["unit"] = "F")
        return Round(cVal * 9 / 5 + 32) "°"
    return Round(cVal) "°"
}

FetchWeather() {
    global cfg, wData, flyVisible
    url := "https://api.open-meteo.com/v1/forecast?latitude=" cfg["lat"] "&longitude=" cfg["lon"]
        . "&current=temperature_2m,relative_humidity_2m,apparent_temperature,is_day,weather_code,wind_speed_10m"
        . "&daily=weather_code,temperature_2m_max,temperature_2m_min&timezone=auto&forecast_days=6"

    txt := HttpGet(url)
    if (!txt) {
        if (!wData["loaded"]) {
            wData["desc"] := "Offline"
            SetTimer(() => FetchWeather(), -15000)
        }
        DrawPill()
        return
    }
    try {
        d := JsonParse(txt)
        c := d["current"]
        wData["temp"]     := Round(SafeNum(c["temperature_2m"]))
        wData["feels"]    := Round(SafeNum(c["apparent_temperature"], wData["temp"]))
        wData["humidity"] := Round(SafeNum(c["relative_humidity_2m"]))
        wData["wind"]     := Round(SafeNum(c["wind_speed_10m"]))
        wData["code"]     := Integer(SafeNum(c["weather_code"]))
        wData["isDay"]    := c.Has("is_day") ? Integer(SafeNum(c["is_day"], 1)) : 1
        wData["desc"]     := WeatherCodeText(wData["code"])
        wData["updated"]  := FormatTime(A_Now, "hh:mm tt")
        wData["loaded"]   := true

        try {
            dy := d["daily"]
            wData["high"] := Round(SafeNum(dy["temperature_2m_max"][1]))
            wData["low"]  := Round(SafeNum(dy["temperature_2m_min"][1]))
            days := []
            Loop Min(6, dy["time"].Length) {
                if (A_Index = 1)
                    continue
                dt := StrReplace(dy["time"][A_Index], "-")
                days.Push({
                    day: FormatTime(dt, "ddd"),
                    code: Integer(SafeNum(dy["weather_code"][A_Index])),
                    hi: Round(SafeNum(dy["temperature_2m_max"][A_Index])),
                    lo: Round(SafeNum(dy["temperature_2m_min"][A_Index]))
                })
            }
            wData["days"] := days
        }
    }
    DrawPill()
    if (flyVisible)
        DrawFlyout()
}

WeatherCodeText(code) {
    switch code {
        case 0: return "Clear"
        case 1: return "Mostly Clear"
        case 2: return "Partly Cloudy"
        case 3: return "Overcast"
        case 45, 48: return "Foggy"
        case 51, 53, 55: return "Drizzle"
        case 61, 63, 65: return "Rain"
        case 71, 73, 75: return "Snow"
        case 80, 81, 82: return "Showers"
        case 95, 96, 99: return "Storm"
        default: return "Cloudy"
    }
}

; ==============================================================================
; GDI+ DRAWING: LEFT TASKBAR PILL
; ==============================================================================

DrawPill() {
    global pillHwnd, pill2Hwnd, pillW, pillH, pillHover, cfg, wData, sysData
    physW := Px(pillW), physH := Px(pillH)
    ctx := EnsurePillSurface(physW, physH)
    if (!IsObject(ctx))
        return
    g := ctx.g

    op := cfg["pillOpacity"]
    alpha := pillHover ? Max(Round(op * 2.55), 55) : Round(op * 2.55)
    if (alpha > 0) {
        bgCol  := (alpha << 24) | (pillHover ? 0x20232E : 0x13141A)
        bdrA   := pillHover ? 0xCC : Round(alpha * 0.85)
        bdrCol := (bdrA << 24) | (pillHover ? 0x42495E : 0x2A2E3B)
        GdipFillRoundRect(g, 1, 1, pillW - 2, pillH - 2, 10, bgCol)
        GdipDrawRoundRect(g, 1, 1, pillW - 2, pillH - 2, 10, bdrCol, 1.0)
    } else {
        GdipFillRoundRect(g, 1, 1, pillW - 2, pillH - 2, 10, 0x01000000)
    }

    curX := 7
    hasPrev := false

    ; 1. Weather
    if (cfg["showWeather"]) {
        DrawMiniWeatherIcon(g, curX, 10, 22, wData["code"], wData["isDay"])
        tStr := wData["loaded"] ? FmtTemp(wData["temp"]) : "--°"
        GdipDrawText(g, tStr, curX + 26, 3, 78, 19, 14.0, 0xFFF8FAFC, true, 0, 1)
        GdipDrawText(g, wData["desc"], curX + 26, 22, 82, 15, 9.6, 0xFFB0BCCF, false, 0, 1)
        curX += 108
        hasPrev := true
    }

    ; 2. CPU (Usage + Temp)
    if (cfg["showCpu"]) {
        if (hasPrev) {
            GdipDrawLine(g, curX + 6, 8, curX + 6, pillH - 8, 0xFF2E3342, 1.0)
            curX += 14
        }
        DrawIconCPU(g, curX, 12, 18, 0xFFFACC15)
        cPct := sysData["cpu"]
        cCol := cPct >= 85 ? 0xFFEF4444 : (cPct >= 65 ? 0xFFF59E0B : 0xFFFACC15)
        cTmp := (sysData["hwinfoActive"] && sysData["cpuTemp"] > 0) ? (sysData["cpuTemp"] "°") : ""
        cTmpCol := sysData["cpuTemp"] >= 82 ? 0xFFEF4444 : (sysData["cpuTemp"] >= 70 ? 0xFFF59E0B : 0xFFFACC15)
        DrawTaskbarMetric(g, curX + 22, 60, "CPU", cPct "%", cTmp, cCol, cTmpCol, cPct)
        curX += 84
        hasPrev := true
    }

    ; 3. GPU (Usage + Temp)
    if (cfg["showGpu"] && sysData["gpuReady"]) {
        if (hasPrev) {
            GdipDrawLine(g, curX + 6, 8, curX + 6, pillH - 8, 0xFF2E3342, 1.0)
            curX += 14
        }
        DrawIconGPU(g, curX, 12, 18, 0xFF34D399)
        gPct := sysData["gpuLoad"]
        gTmp := sysData["gpuTemp"]
        gCol := gPct >= 85 ? 0xFFEF4444 : (gPct >= 65 ? 0xFFF59E0B : 0xFF34D399)
        gTmpCol := gTmp >= 80 ? 0xFFEF4444 : (gTmp >= 68 ? 0xFFF59E0B : 0xFF34D399)
        DrawTaskbarMetric(g, curX + 22, 60, "GPU", gPct "%", gTmp > 0 ? (gTmp "°") : "", gCol, gTmpCol, gPct)
        curX += 84
        hasPrev := true
    }

    ; 4. RAM (Usage + GB)
    if (cfg["showRam"]) {
        if (hasPrev) {
            GdipDrawLine(g, curX + 6, 8, curX + 6, pillH - 8, 0xFF2E3342, 1.0)
            curX += 14
        }
        DrawIconRAM(g, curX, 12, 18, 0xFFA855F7)
        rPct := sysData["ramPct"]
        rCol := rPct >= 85 ? 0xFFEF4444 : (rPct >= 70 ? 0xFFF59E0B : 0xFFA855F7)
        ramStr := Format("{:.1f}G", sysData["ramUsed"])
        DrawTaskbarMetric(g, curX + 22, 68, "RAM", rPct "%", ramStr, rCol, 0xFFE2E8F0, rPct)
        curX += 92
        hasPrev := true
    }

    ; 5. Network Speed (Down / Up)
    if (cfg["showNet"]) {
        if (hasPrev) {
            GdipDrawLine(g, curX + 6, 8, curX + 6, pillH - 8, 0xFF2E3342, 1.0)
            curX += 14
        }
        DrawIconArrowDown(g, curX, 6, 11, 0xFF34D399)
        GdipDrawText(g, FormatSpeedCompact(sysData["netDown"]), curX + 13, 4, 58, 16, 10.2, 0xFFF8FAFC, true, 2, 1)
        DrawIconArrowUp(g, curX, 24, 11, 0xFF22D3EE)
        GdipDrawText(g, FormatSpeedCompact(sysData["netUp"]), curX + 13, 22, 58, 16, 10.2, 0xFFE2E8F0, true, 2, 1)
    }

    if (cfg["barMonitor"] = "Main" || cfg["barMonitor"] = "Both")
        PresentSurface(pillHwnd, ctx)
    if ((cfg["barMonitor"] = "2nd" || cfg["barMonitor"] = "Both") && WinExist("ahk_class Shell_SecondaryTrayWnd"))
        PresentSurface(pill2Hwnd, ctx)
}

DrawTaskbarMetric(g, x, w, label, mainVal, subVal, barCol, subCol, pct) {
    GdipDrawText(g, label, x, 3, 32, 14, 10.5, 0xFF94A3B8, true, 0, 1)
    if (subVal != "")
        GdipDrawText(g, subVal, x + 26, 3, w - 26, 14, 10.5, subCol, true, 2, 1)
    GdipDrawText(g, mainVal, x, 17, w, 16, 13.0, 0xFFF8FAFC, true, 0, 1)
    GdipFillRoundRect(g, x, 35, w, 3, 1.5, 0xFF282C3A)
    if (pct > 0)
        GdipFillRoundRect(g, x, 35, Max(3, Round((Min(100, pct) / 100.0) * w)), 3, 1.5, barCol)
}



; ==============================================================================
; GDI+ DRAWING: COMPACT BASIC FLYOUT
; ==============================================================================

AddHit(x, y, w, h, action, param := "") {
    global flyHits
    flyHits.Push({x: x, y: y, w: w, h: h, action: action, param: param})
}

DrawFlyout() {
    global flyHwnd, flyW, flyH, flyHits, hoverHitIdx, activeTab, cfg, wData
    physW := Px(flyW), physH := Px(flyH)
    ctx := EnsureFlyoutSurface(physW, physH)
    if (!IsObject(ctx))
        return
    g := ctx.g
    flyHits := []

    ; Background & border
    GdipFillRoundRect(g, 1, 1, flyW - 2, flyH - 2, 14, 0xF7121216)
    GdipDrawRoundRect(g, 1, 1, flyW - 2, flyH - 2, 14, 0xFF2A2E3B, 1.0)

    ; --- Header ---
    GdipFillEllipse(g, 18, 20, 8, 8, 0xFF38BDF8)
    GdipDrawText(g, cfg["city"] " ▾", 32, 14, 224, 22, 13.0, 0xFFF8FAFC, true, 0, 1)
    AddHit(16, 12, 224, 26, "city")

    ; Pin / Refresh / Close Buttons
    btnY := 12, btnSz := 26
    DrawHeaderBtn(g, flyW - 100, btnY, btnSz, "pin", cfg["pinned"] ? 0xFF38BDF8 : 0xFF94A3B8, cfg["pinned"])
    DrawHeaderBtn(g, flyW - 68,  btnY, btnSz, "refresh", 0xFFCBD5E1, false)
    DrawHeaderBtn(g, flyW - 36,  btnY, btnSz, "close", 0xFFCBD5E1, false)

    ; --- 7-Tab Bar ---
    tabBarX := 14, tabBarY := 48, tabBarW := flyW - 28, tabBarH := 32
    GdipFillRoundRect(g, tabBarX, tabBarY, tabBarW, tabBarH, 8, 0xFF191B23)
    tabs := ["Weather", "Resources", "Drives", "Apps", "Stats", "Clean", "Settings"]
    tw := (tabBarW - 8) / 7.0
    Loop 7 {
        tx := tabBarX + 4 + (A_Index - 1) * tw
        isAct := (activeTab = A_Index)
        if (isAct)
            GdipFillRoundRect(g, tx, tabBarY + 3, tw, tabBarH - 6, 6, 0xFF282C3B)
        GdipDrawText(g, tabs[A_Index], tx, tabBarY, tw, tabBarH, 9.0, isAct ? 0xFFF8FAFC : 0xFF94A3B8, isAct, 1, 1)
        AddHit(tx, tabBarY, tw, tabBarH, "tab", A_Index)
    }

    ; --- Active Tab Content ---
    if (activeTab = 1)
        DrawWeatherTab(g)
    else if (activeTab = 2)
        DrawResourcesTab(g)
    else if (activeTab = 3)
        DrawDrivesTab(g)
    else if (activeTab = 4)
        DrawAppsTab(g)
    else if (activeTab = 5)
        DrawStatsTab(g)
    else if (activeTab = 6)
        DrawCleanTab(g)
    else
        DrawSettingsTab(g)

    ; --- Footer ---
    updTxt := "Updated " wData["updated"] " • " APP_VER " • Open-Meteo + Native Telemetry"
    GdipDrawText(g, updTxt, 14, flyH - 26, flyW - 28, 18, 9.0, 0xFF64748B, false, 1, 1)

    PresentSurface(flyHwnd, ctx)
}

DrawHeaderBtn(g, x, y, sz, kind, icoCol, active := false) {
    global flyHits, hoverHitIdx
    AddHit(x, y, sz, sz, kind)
    isHov := (hoverHitIdx = flyHits.Length)
    bg := active ? 0xFF1E2D3D : (isHov ? 0xFF262A38 : 0xFF1A1C25)
    GdipFillRoundRect(g, x, y, sz, sz, 6, bg)
    if (kind = "pin")
        DrawVectorPin(g, x + 6, y + 5, icoCol)
    else if (kind = "refresh")
        DrawVectorRefresh(g, x + 6, y + 6, 14, icoCol)
    else if (kind = "close")
        DrawVectorClose(g, x + 8, y + 8, 10, icoCol)
}

DrawResourcesTab(g) {
    global flyW, sysData, netTest, flyHits, hoverHitIdx
    pad := 14
    cardW := (flyW - pad * 3) / 2.0

    ; --- Card 1: CPU ---
    y1 := 94, h1 := 112
    GdipFillRoundRect(g, pad, y1, cardW, h1, 10, 0xFF181A22)
    DrawIconCPU(g, pad + 12, y1 + 11, 15, 0xFFFACC15)
    GdipDrawText(g, "CPU", pad + 32, y1 + 10, 80, 18, 11.0, 0xFFCBD5E1, true, 0, 1)

    cPct := sysData["cpu"]
    GdipDrawRing(g, pad + 14, y1 + 38, 56, 56, cPct, 0xFF262A38, 0xFF38BDF8, 4.5)
    GdipDrawText(g, cPct "%", pad + 14, y1 + 38, 56, 56, 12.5, 0xFFF8FAFC, true, 1, 1)

    cTmpStr := (sysData["hwinfoActive"] && sysData["cpuTemp"] > 0) ? (sysData["cpuTemp"] "°C") : "--"
    cWStr   := (sysData["hwinfoActive"] && sysData["cpuWatts"] > 0) ? (sysData["cpuWatts"] " W") : "--"
    cFanStr := (sysData["hwinfoActive"] && sysData["cpuFanRpm"] > 0) ? (sysData["cpuFanRpm"] " RPM") : "--"

    GdipDrawText(g, "Temp", pad + 80, y1 + 36, 46, 14, 9.0, 0xFF64748B, false, 0, 1)
    GdipDrawText(g, cTmpStr, pad + 80, y1 + 50, 48, 16, 11.5, 0xFF34D399, true, 0, 1)
    GdipDrawText(g, "Power", pad + 128, y1 + 36, 48, 14, 9.0, 0xFF64748B, false, 0, 1)
    GdipDrawText(g, cWStr, pad + 128, y1 + 50, 50, 16, 11.5, 0xFFF59E0B, true, 0, 1)
    GdipDrawText(g, "Fan Speed", pad + 80, y1 + 72, 92, 14, 9.0, 0xFF64748B, false, 0, 1)
    GdipDrawText(g, cFanStr, pad + 80, y1 + 86, 92, 16, 11.0, 0xFF38BDF8, true, 0, 1)

    ; --- Card 2: Memory (RAM) ---
    rx := pad * 2 + cardW
    GdipFillRoundRect(g, rx, y1, cardW, h1, 10, 0xFF181A22)
    DrawIconRAM(g, rx + 12, y1 + 11, 15, 0xFFA855F7)
    GdipDrawText(g, "Memory (RAM)", rx + 32, y1 + 10, 120, 18, 11.0, 0xFFCBD5E1, true, 0, 1)

    rPct := sysData["ramPct"]
    GdipDrawRing(g, rx + 14, y1 + 38, 56, 56, rPct, 0xFF262A38, 0xFFA855F7, 4.5)
    GdipDrawText(g, rPct "%", rx + 14, y1 + 38, 56, 56, 12.5, 0xFFF8FAFC, true, 1, 1)

    GdipDrawText(g, Format("{:.1f} GB", sysData["ramUsed"]), rx + 80, y1 + 46, 95, 20, 13.0, 0xFFF8FAFC, true, 0, 1)
    GdipDrawText(g, "of " Format("{:.1f} GB", sysData["ramTotal"]), rx + 80, y1 + 66, 95, 16, 9.8, 0xFF94A3B8, false, 0, 1)

    ; --- Card 3: GPU ---
    y2 := y1 + h1 + 10, h2 := 102, fullW := flyW - pad * 2
    GdipFillRoundRect(g, pad, y2, fullW, h2, 10, 0xFF181A22)
    DrawIconGPU(g, pad + 12, y2 + 11, 15, 0xFF34D399)
    gpuTitle := sysData["gpuReady"] ? sysData["gpuName"] : "GPU (Not Detected)"
    GdipDrawText(g, gpuTitle, pad + 32, y2 + 10, fullW - 44, 18, 11.0, 0xFF34D399, true, 0, 1)

    gPct := sysData["gpuReady"] ? sysData["gpuLoad"] : 0
    GdipDrawRing(g, pad + 14, y2 + 34, 54, 54, gPct, 0xFF262A38, 0xFF34D399, 4.5)
    GdipDrawText(g, sysData["gpuReady"] ? (gPct "%") : "N/A", pad + 14, y2 + 34, 54, 54, 12.0, 0xFFF8FAFC, true, 1, 1)

    gTmpStr  := (sysData["gpuReady"] && sysData["gpuTemp"] > 0) ? (sysData["gpuTemp"] "°C") : "--"
    vramStr  := (sysData["gpuReady"] && sysData["vramTotal"] > 0) ? (Format("{:.1f}/{:.1f}G", sysData["vramUsed"], sysData["vramTotal"])) : "--"
    gFanStr  := (sysData["gpuReady"] && sysData["gpuFan"] >= 0) ? (sysData["gpuFan"] "%") : "--"
    gWattStr := (sysData["gpuReady"] && sysData["gpuWatts"] > 0) ? (sysData["gpuWatts"] " W") : "--"

    GdipDrawText(g, "Temp",  pad + 86,  y2 + 38, 60, 14, 9.0, 0xFF64748B, false, 0, 1)
    GdipDrawText(g, gTmpStr, pad + 86,  y2 + 54, 60, 18, 12.0, 0xFF34D399, true, 0, 1)
    GdipDrawText(g, "VRAM",  pad + 154, y2 + 38, 72, 14, 9.0, 0xFF64748B, false, 0, 1)
    GdipDrawText(g, vramStr, pad + 154, y2 + 54, 76, 18, 11.5, 0xFFF8FAFC, true, 0, 1)
    GdipDrawText(g, "Fan",   pad + 236, y2 + 38, 56, 14, 9.0, 0xFF64748B, false, 0, 1)
    GdipDrawText(g, gFanStr, pad + 236, y2 + 54, 56, 18, 12.0, 0xFF38BDF8, true, 0, 1)
    GdipDrawText(g, "Power", pad + 298, y2 + 38, 60, 14, 9.0, 0xFF64748B, false, 0, 1)
    GdipDrawText(g, gWattStr,pad + 298, y2 + 54, 62, 18, 12.0, 0xFFF59E0B, true, 0, 1)

    ; --- Card 4: Network Speed + Speed Test ---
    y3 := y2 + h2 + 10, h3 := (netTest["status"] != "") ? 76 : 60
    GdipFillRoundRect(g, pad, y3, fullW, h3, 10, 0xFF181A22)
    GdipDrawText(g, "Network Speed", pad + 14, y3 + 8, 140, 18, 10.2, 0xFF94A3B8, false, 0, 1)

    btnW := 78, btnH := 22, btnX := flyW - pad - btnW - 10, btnY := y3 + 6
    if (!netTest["busy"])
        AddHit(btnX, btnY, btnW, btnH, "netSpeedTest")
    isNtHov := (!netTest["busy"] && hoverHitIdx = flyHits.Length)
    ntBg := netTest["busy"] ? 0xFF374151 : (isNtHov ? 0xFF2563EB : 0xFF1E3A5F)
    GdipFillRoundRect(g, btnX, btnY, btnW, btnH, 6, ntBg)
    GdipDrawText(g, netTest["busy"] ? "Testing..." : "Speed Test", btnX, btnY, btnW, btnH, 9.5, 0xFFF8FAFC, true, 1, 1)

    DrawIconArrowDown(g, pad + 14, y3 + 33, 13, 0xFF34D399)
    GdipDrawText(g, FormatSpeed(sysData["netDown"]), pad + 32, y3 + 30, 140, 20, 12.5, 0xFFF8FAFC, true, 0, 1)
    DrawIconArrowUp(g, pad + 188, y3 + 33, 13, 0xFF22D3EE)
    GdipDrawText(g, FormatSpeed(sysData["netUp"]), pad + 206, y3 + 30, 140, 20, 12.5, 0xFFF8FAFC, true, 0, 1)

    if (netTest["status"] != "")
        GdipDrawText(g, netTest["status"], pad + 14, y3 + 54, fullW - 28, 16, 9.5, 0xFF34D399, true, 0, 1)

    ; --- Card 5: Live Activity History ---
    y4 := y3 + h3 + 10, h4 := (netTest["status"] != "") ? 96 : 112
    GdipFillRoundRect(g, pad, y4, fullW, h4, 10, 0xFF181A22)
    GdipDrawText(g, "Live Activity History", pad + 14, y4 + 10, 170, 16, 10.5, 0xFF94A3B8, false, 0, 1)
    ; Legend
    GdipFillRoundRect(g, flyW - 118, y4 + 14, 8, 8, 2, 0xFF38BDF8)
    GdipDrawText(g, "CPU", flyW - 106, y4 + 10, 34, 16, 9.5, 0xFF94A3B8, false, 0, 1)
    GdipFillRoundRect(g, flyW - 68, y4 + 14, 8, 8, 2, 0xFF34D399)
    GdipDrawText(g, "GPU", flyW - 56, y4 + 10, 36, 16, 9.5, 0xFF94A3B8, false, 0, 1)

    ; Chart baseline + lines
    gx := pad + 14, gy := y4 + 32, gw := fullW - 28, gh := h4 - 44
    GdipDrawLine(g, gx, gy + gh, gx + gw, gy + gh, 0xFF282C3A, 1.0)
    DrawSparkline(g, sysData["cpuHist"], gx, gy, gw, gh, 0xFF38BDF8)
    if (sysData["gpuReady"])
        DrawSparkline(g, sysData["gpuHist"], gx, gy, gw, gh, 0xFF34D399)
}

StartNetworkSpeedTest() {
    global netTest
    if (netTest["busy"])
        return
    netTest["busy"] := true
    netTest["status"] := "Testing Ping & Download..."
    DrawFlyout()
    SetTimer(RunNetworkSpeedTest, -30)
}

RunNetworkSpeedTest() {
    global netTest, flyVisible, activeTab
    tmpOut := A_Temp "\syshub_nettest_" A_TickCount ".txt"
    tmpUp  := A_Temp "\syshub_netup_" A_TickCount ".bin"
    pingMs := -1, downMbps := -1.0, upMbps := -1.0
    try {
        cmd := 'curl.exe -sL --max-time 12 -o NUL -w "%{time_connect}|%{speed_download}" "https://speed.cloudflare.com/__down?bytes=10000000" > "' tmpOut '"'
        RunWait(A_ComSpec ' /c ' cmd, , "Hide")
        if FileExist(tmpOut) {
            txt := Trim(FileRead(tmpOut, "UTF-8"))
            try FileDelete(tmpOut)
            parts := StrSplit(txt, "|")
            if (parts.Length >= 2) {
                pingMs := Round(SafeNum(parts[1], 0) * 1000)
                bps := SafeNum(parts[2], 0)
                if (bps > 0)
                    downMbps := Round((bps * 8) / 1000000.0, 1)
            }
        }
        if (downMbps > 0) {
            netTest["status"] := "↓ " downMbps " Mbps  •  Testing Upload..."
            if (flyVisible && activeTab = 2)
                DrawFlyout()
            fUp := FileOpen(tmpUp, "w")
            if (fUp) {
                buf := Buffer(65536, 0x5A)
                Loop 32
                    fUp.RawWrite(buf)
                fUp.Close()
                cmdUp := 'curl.exe -sL --max-time 15 -o NUL -w "%{speed_upload}" --data-binary @"' tmpUp '" "https://speed.cloudflare.com/__up" > "' tmpOut '"'
                RunWait(A_ComSpec ' /c ' cmdUp, , "Hide")
                try FileDelete(tmpUp)
                if FileExist(tmpOut) {
                    upBps := SafeNum(Trim(FileRead(tmpOut, "UTF-8")), 0)
                    try FileDelete(tmpOut)
                    if (upBps > 0)
                        upMbps := Round((upBps * 8) / 1000000.0, 1)
                }
            }
        }
    }
    try FileDelete(tmpUp)
    try FileDelete(tmpOut)

    netTest["pingMs"] := pingMs
    netTest["downMbps"] := downMbps
    netTest["upMbps"] := upMbps
    netTest["busy"] := false
    if (downMbps > 0 && upMbps > 0)
        netTest["status"] := pingMs "ms • ↓ " downMbps " • ↑ " upMbps " Mbps"
    else if (downMbps > 0)
        netTest["status"] := pingMs "ms • ↓ " downMbps " Mbps"
    else
        netTest["status"] := "Speed test failed (check connection)"
    if (flyVisible && activeTab = 2)
        DrawFlyout()
}

DrawSparkline(g, arr, x, y, w, h, col) {
    cnt := arr.Length
    if (cnt < 2)
        return
    step := w / 39.0
    Loop cnt - 1 {
        v1 := Max(0, Min(100, arr[A_Index]))
        v2 := Max(0, Min(100, arr[A_Index + 1]))
        x1 := x + (A_Index - 1) * step
        y1 := y + h - (v1 / 100.0) * h
        x2 := x + A_Index * step
        y2 := y + h - (v2 / 100.0) * h
        GdipDrawLine(g, x1, y1, x2, y2, col, 1.8)
    }
}

DrawWeatherTab(g) {
    global flyW, wData
    pad := 14, fullW := flyW - pad * 2

    ; Hero Card
    y1 := 94, h1 := 124
    GdipFillRoundRect(g, pad, y1, fullW, h1, 10, 0xFF181A22)
    DrawMiniWeatherIcon(g, pad + 20, y1 + 26, 66, wData["code"], wData["isDay"])
    tStr := wData["loaded"] ? FmtTemp(wData["temp"]) : "--°"
    GdipDrawText(g, tStr, pad + 104, y1 + 18, 120, 46, 32.0, 0xFFF8FAFC, true, 0, 1)
    GdipDrawText(g, wData["desc"], pad + 106, y1 + 68, 220, 22, 13.0, 0xFFCBD5E1, false, 0, 1)
    hlStr := wData["loaded"] ? ("H: " FmtTemp(wData["high"]) "   L: " FmtTemp(wData["low"])) : ""
    GdipDrawText(g, hlStr, pad + 106, y1 + 92, 220, 18, 10.0, 0xFF94A3B8, false, 0, 1)

    ; 3 Compact Metrics
    y2 := y1 + h1 + 10, h2 := 68
    mw := (fullW - 16) / 3.0
    metrics := [
        ["Feels Like", wData["loaded"] ? FmtTemp(wData["feels"]) : "--"],
        ["Humidity", wData["loaded"] ? (wData["humidity"] "%") : "--"],
        ["Wind", wData["loaded"] ? (wData["wind"] " km/h") : "--"]
    ]
    for idx, m in metrics {
        mx := pad + (idx - 1) * (mw + 8)
        GdipFillRoundRect(g, mx, y2, mw, h2, 10, 0xFF181A22)
        GdipDrawText(g, m[1], mx, y2 + 12, mw, 16, 9.5, 0xFF64748B, false, 1, 1)
        GdipDrawText(g, m[2], mx, y2 + 34, mw, 22, 13.0, 0xFFF8FAFC, true, 1, 1)
    }

    ; 5-Day Forecast
    y3 := y2 + h2 + 10, h3 := 184
    GdipFillRoundRect(g, pad, y3, fullW, h3, 10, 0xFF181A22)
    GdipDrawText(g, "5-Day Forecast", pad + 14, y3 + 10, 160, 18, 10.5, 0xFF94A3B8, true, 0, 1)
    if (wData["days"].Length = 0) {
        GdipDrawText(g, "Waiting for forecast data...", pad, y3 + 75, fullW, 24, 10.5, 0xFF64748B, false, 1, 1)
        return
    }
    for idx, d in wData["days"] {
        if (idx > 5)
            break
        ry := y3 + 34 + (idx - 1) * 29
        GdipDrawText(g, d.day, pad + 16, ry, 52, 22, 10.5, 0xFFE2E8F0, true, 0, 1)
        DrawMiniWeatherIcon(g, pad + 80, ry + 1, 20, d.code, 1)
        GdipDrawText(g, WeatherCodeText(d.code), pad + 112, ry, 140, 22, 10.0, 0xFF94A3B8, false, 0, 1)
        GdipDrawText(g, FmtTemp(d.hi) " / " FmtTemp(d.lo), flyW - pad - 96, ry, 82, 22, 10.5, 0xFFF8FAFC, true, 2, 1)
    }
}

RefreshDrivesList() {
    global driveParts
    parts := []
    try {
        drvStr := DriveGetList("FIXED")
        Loop Parse drvStr {
            ltr := A_LoopField ":"
            try {
                totMB := DriveGetCapacity(ltr "\")
                freeMB := DriveGetSpaceFree(ltr "\")
                if (totMB <= 0)
                    continue
                lbl := ""
                try lbl := Trim(DriveGetLabel(ltr "\"))
                if (lbl = "")
                    lbl := (StrUpper(ltr) = "C:") ? "System" : "Local Disk"
                totGB := Round(totMB / 1024.0, 1)
                freeGB := Round(freeMB / 1024.0, 1)
                usedGB := Round(Max(0.0, totGB - freeGB), 1)
                pct := Min(100, Max(0, Round((usedGB / Max(0.1, totGB)) * 100)))
                parts.Push({letter: ltr, label: lbl, totGB: totGB, usedGB: usedGB, freeGB: freeGB, pct: pct})
            }
        }
    }
    driveParts := parts
}

StartDriveSpeedTest(ltr) {
    global benchResults
    if (benchResults.Has(ltr) && benchResults[ltr].busy)
        return
    benchResults[ltr] := {readMB: 0, writeMB: 0, busy: true}
    DrawFlyout()
    SetTimer(() => RunDriveSpeedTest(ltr), -40)
}

RunDriveSpeedTest(ltr) {
    global benchResults, flyVisible, activeTab
    if (StrUpper(ltr) = StrUpper(SubStr(A_Temp, 1, 2)))
        tmpPath := A_Temp "\_syshub_speedtest_" A_TickCount ".tmp"
    else
        tmpPath := ltr "\_syshub_speedtest_" A_TickCount ".tmp"

    chunkSz := 1048576 ; 1 MB page-aligned
    chunks  := 64      ; 64 MB Direct I/O sequential test

    pBuf := DllCall("VirtualAlloc", "Ptr", 0, "UPtr", chunkSz, "UInt", 0x3000, "UInt", 0x04, "Ptr")
    if (!pBuf) {
        benchResults[ltr] := {readMB: -1, writeMB: -1, busy: false}
        if (flyVisible && activeTab = 3)
            DrawFlyout()
        return
    }
    seed := 0x13579BDF
    Loop 4096 {
        seed := (seed * 1664525 + 1013904223) & 0xFFFFFFFF
        NumPut("UInt", seed, pBuf, (A_Index - 1) * 4)
    }
    Loop 63
        DllCall("ntdll\RtlMoveMemory", "Ptr", pBuf + A_Index * 16384, "Ptr", pBuf, "UPtr", 16384)

    freq := 0, t1 := 0, t2 := 0
    DllCall("QueryPerformanceFrequency", "Int64*", &freq)
    writeMB := -1, readMB := -1

    hFile := DllCall("CreateFileW", "WStr", tmpPath, "UInt", 0x40000000, "UInt", 0, "Ptr", 0, "UInt", 2, "UInt", 0xA0000000, "Ptr", 0, "Ptr")
    if (hFile != -1) {
        DllCall("QueryPerformanceCounter", "Int64*", &t1)
        written := 0, ok := true
        Loop chunks {
            if !DllCall("WriteFile", "Ptr", hFile, "Ptr", pBuf, "UInt", chunkSz, "UInt*", &written, "Ptr", 0) {
                ok := false
                break
            }
        }
        DllCall("FlushFileBuffers", "Ptr", hFile)
        DllCall("QueryPerformanceCounter", "Int64*", &t2)
        DllCall("CloseHandle", "Ptr", hFile)
        if (ok && t2 > t1)
            writeMB := Round(chunks / ((t2 - t1) / freq))
    }

    Sleep 100

    if (writeMB > 0) {
        hFile := DllCall("CreateFileW", "WStr", tmpPath, "UInt", 0x80000000, "UInt", 1, "Ptr", 0, "UInt", 3, "UInt", 0x28000000, "Ptr", 0, "Ptr")
        if (hFile != -1) {
            DllCall("QueryPerformanceCounter", "Int64*", &t1)
            readCnt := 0, ok := true
            Loop chunks {
                if !DllCall("ReadFile", "Ptr", hFile, "Ptr", pBuf, "UInt", chunkSz, "UInt*", &readCnt, "Ptr", 0) {
                    ok := false
                    break
                }
            }
            DllCall("QueryPerformanceCounter", "Int64*", &t2)
            DllCall("CloseHandle", "Ptr", hFile)
            if (ok && t2 > t1)
                readMB := Round(chunks / ((t2 - t1) / freq))
        }
    }

    try FileDelete(tmpPath)
    DllCall("VirtualFree", "Ptr", pBuf, "UPtr", 0, "UInt", 0x8000)

    benchResults[ltr] := {readMB: readMB, writeMB: writeMB, busy: false}
    if (flyVisible && activeTab = 3)
        DrawFlyout()
}

DrawIconDrive(g, x, y, sz, col := 0xFF38BDF8) {
    GdipDrawRoundRect(g, x + sz*0.10, y + sz*0.18, sz*0.80, sz*0.64, sz*0.14, col, 1.5)
    GdipDrawLine(g, x + sz*0.14, y + sz*0.60, x + sz*0.86, y + sz*0.60, col, 1.3)
    GdipFillEllipse(g, x + sz*0.68, y + sz*0.67, sz*0.11, sz*0.11, col)
}

DrawDrivesTab(g) {
    global flyW, flyH, driveParts, smartDrives, benchResults, flyHits, hoverHitIdx
    if (driveParts.Length = 0)
        RefreshDrivesList()

    pad := 14, fullW := flyW - pad * 2
    ry := 90

    ; --- Section 1: Physical Drives (S.M.A.R.T. via HWiNFO) ---
    GdipDrawText(g, "PHYSICAL DRIVES  (S.M.A.R.T. via HWiNFO)", pad + 2, ry, fullW, 16, 8.8, 0xFF94A3B8, true, 0, 1)
    ry += 20

    if (smartDrives.Length = 0) {
        GdipFillRoundRect(g, pad, ry, fullW, 38, 8, 0xFF181A22)
        GdipDrawText(g, "Run HWiNFO64 (Shared Memory) for S.M.A.R.T. health & temps", pad + 12, ry, fullW - 24, 38, 9.2, 0xFF64748B, false, 0, 1)
        ry += 46
    } else {
        Loop Min(3, smartDrives.Length) {
            sd := smartDrives[A_Index]
            GdipFillRoundRect(g, pad, ry, fullW, 40, 8, 0xFF181A22)
            DrawIconDrive(g, pad + 10, ry + 12, 18, 0xFF38BDF8)
            nm := (StrLen(sd.name) > 28) ? (SubStr(sd.name, 1, 26) "..") : sd.name
            GdipDrawText(g, nm, pad + 36, ry + 5, fullW - 102, 17, 10.0, 0xFFF8FAFC, true, 0, 1)

            if (sd.warn > 0) {
                hTxt := "Bad", hCol := 0xFFEF4444
            } else if (sd.life >= 0) {
                hTxt := (sd.life >= 70) ? "Good" : ((sd.life >= 40) ? "Fair" : "Bad")
                hCol := (sd.life >= 70) ? 0xFF34D399 : ((sd.life >= 40) ? 0xFFF59E0B : 0xFFEF4444)
            } else {
                hTxt := "Good", hCol := 0xFF34D399
            }
            GdipDrawText(g, hTxt, pad + 36, ry + 22, fullW - 102, 16, 9.2, hCol, true, 0, 1)

            ; Temp pill on right
            tStr := (sd.temp > 0) ? (sd.temp "°C") : "--"
            tCol := (sd.temp >= 55) ? 0xFFEF4444 : ((sd.temp >= 45) ? 0xFFF59E0B : 0xFF34D399)
            GdipFillRoundRect(g, flyW - pad - 52, ry + 9, 44, 24, 6, 0xFF232634)
            GdipDrawText(g, tStr, flyW - pad - 52, ry + 9, 44, 24, 9.8, tCol, true, 1, 1)
            ry += 45
        }
        ry += 4
    }

    ; --- Section 2: Storage Partitions & Speed Test ---
    GdipDrawText(g, "STORAGE PARTITIONS & SPEED TEST  (64 MB Direct I/O)", pad + 2, ry, fullW, 16, 8.8, 0xFF94A3B8, true, 0, 1)
    ry += 20

    maxParts := Min(3, driveParts.Length)
    Loop maxParts {
        dp := driveParts[A_Index]
        hasRes := benchResults.Has(dp.letter)
        isBusy := hasRes && benchResults[dp.letter].busy
        showResRow := hasRes && !isBusy
        cardH := showResRow ? 72 : 60

        GdipFillRoundRect(g, pad, ry, fullW, cardH, 8, 0xFF181A22)
        barCol := (dp.pct >= 85) ? 0xFFEF4444 : ((dp.pct >= 70) ? 0xFFF59E0B : 0xFF38BDF8)
        DrawIconDrive(g, pad + 10, ry + 10, 18, barCol)
        GdipDrawText(g, dp.letter "  " dp.label, pad + 34, ry + 6, fullW - 130, 17, 10.5, 0xFFF8FAFC, true, 0, 1)
        GdipDrawText(g, Format("{:.1f} / {:.1f} GB  ({:.1f} GB free)", dp.usedGB, dp.totGB, dp.freeGB), pad + 34, ry + 23, fullW - 130, 15, 8.8, 0xFF94A3B8, false, 0, 1)

        ; Speed Test Button
        bx := flyW - pad - 82, by := ry + 9, bw := 72, bh := 24
        if (!isBusy)
            AddHit(bx, by, bw, bh, "driveSpeedTest", dp.letter)
        isHov := (!isBusy && hoverHitIdx = flyHits.Length)
        btnBg := isBusy ? 0xFF374151 : (isHov ? 0xFF2563EB : 0xFF1E3A5F)
        GdipFillRoundRect(g, bx, by, bw, bh, 6, btnBg)
        GdipDrawText(g, isBusy ? "Testing..." : "Speed Test", bx, by, bw, bh, 9.2, 0xFFF8FAFC, true, 1, 1)

        ; Usage progress bar + %
        barX := pad + 12, barY := ry + 45, barW := fullW - 58
        GdipFillRoundRect(g, barX, barY, barW, 5, 2.5, 0xFF262A38)
        if (dp.pct > 0)
            GdipFillRoundRect(g, barX, barY, Max(4, Round((dp.pct / 100.0) * barW)), 5, 2.5, barCol)
        GdipDrawText(g, dp.pct "%", flyW - pad - 42, barY - 5, 34, 15, 9.2, barCol, true, 2, 1)

        if (showResRow) {
            br := benchResults[dp.letter]
            if (br.readMB > 0 && br.writeMB > 0)
                GdipDrawText(g, "Read: " br.readMB " MB/s  •  Write: " br.writeMB " MB/s", pad + 12, ry + 54, fullW - 24, 16, 9.0, 0xFF34D399, true, 0, 1)
            else
                GdipDrawText(g, "Speed test blocked (run as Admin or check drive permissions)", pad + 12, ry + 54, fullW - 24, 16, 8.6, 0xFFF59E0B, false, 0, 1)
        }
        ry += cardH + 6
    }

    ; --- Bottom Refresh Button ---
    refY := flyH - 60
    AddHit(pad, refY, fullW, 28, "refreshDrives")
    isRefHov := (hoverHitIdx = flyHits.Length)
    GdipFillRoundRect(g, pad, refY, fullW, 28, 7, isRefHov ? 0xFF262A38 : 0xFF181A22)
    GdipDrawText(g, "Refresh Drives & S.M.A.R.T. Sensors", pad, refY, fullW, 28, 9.8, 0xFFE2E8F0, true, 1, 1)
}

RefreshLiveApps() {
    global liveApps, lastAppsTick, appsScroll
    lastAppsTick := A_TickCount
    grouped := Map()
    cpuCores := Max(1, Integer(EnvGet("NUMBER_OF_PROCESSORS") || 1))
    try {
        wmi := ComObjGet("winmgmts:")
        procs := wmi.ExecQuery("SELECT Name, PercentProcessorTime, WorkingSetPrivate, IOReadBytesPersec, IOWriteBytesPersec, IOOtherBytesPersec FROM Win32_PerfFormattedData_PerfProc_Process")
        for p in procs {
            try {
                nm := p.Name
                if (nm = "" || nm = "_Total" || nm = "Idle" || nm = "System" || nm = "Registry" || nm = "Memory Compression")
                    continue
                if (idx := InStr(nm, "#"))
                    nm := SubStr(nm, 1, idx - 1)
                cpuVal := SafeNum(p.PercentProcessorTime) / cpuCores
                ramMB  := SafeNum(p.WorkingSetPrivate) / (1024.0 * 1024.0)
                ioKB   := (SafeNum(p.IOReadBytesPersec) + SafeNum(p.IOWriteBytesPersec) + SafeNum(p.IOOtherBytesPersec)) / 1024.0
                if (!grouped.Has(nm))
                    grouped[nm] := {name: nm, cpu: 0.0, ram: 0.0, io: 0.0, cnt: 0}
                grouped[nm].cpu += cpuVal
                grouped[nm].ram += ramMB
                grouped[nm].io  += ioKB
                grouped[nm].cnt += 1
            }
        }
    }
    arr := []
    for _, obj in grouped {
        obj.cpu := Min(100.0, Round(obj.cpu, 1))
        obj.ram := Round(obj.ram, 1)
        obj.io  := Round(obj.io, 1)
        if (obj.ram >= 5.0 || obj.cpu >= 0.5 || obj.io >= 1.0)
            arr.Push(obj)
    }
    liveApps := arr
    SortLiveApps()
    maxSc := Max(0, liveApps.Length - 8)
    if (appsScroll > maxSc)
        appsScroll := maxSc
}

SortLiveApps() {
    global liveApps, appsSort
    Loop liveApps.Length {
        i := A_Index
        Loop liveApps.Length - i {
            j := i + A_Index
            vi := (appsSort = "cpu") ? liveApps[i].cpu : ((appsSort = "io") ? liveApps[i].io : liveApps[i].ram)
            vj := (appsSort = "cpu") ? liveApps[j].cpu : ((appsSort = "io") ? liveApps[j].io : liveApps[j].ram)
            if (vj > vi) {
                tmp := liveApps[i]
                liveApps[i] := liveApps[j]
                liveApps[j] := tmp
            }
        }
    }
}

KillAppGroup(appName) {
    exe := appName ".exe"
    Loop 40 {
        pid := ProcessExist(exe)
        if (!pid)
            break
        try ProcessClose(pid)
    }
}

DrawAppsTab(g) {
    global flyW, liveApps, appsSort, appsScroll
    pad := 14, fullW := flyW - pad * 2

    ; --- Top 3 Sort Pills ---
    sy := 90, sh := 26
    sw := (fullW - 12) / 3.0
    sorts := [
        ["Sort: CPU", "cpu", 0xFFFACC15],
        ["Sort: RAM", "ram", 0xFFA855F7],
        ["Sort: Net / I/O", "io", 0xFF38BDF8]
    ]
    for idx, st in sorts {
        sx := pad + (idx - 1) * (sw + 6)
        isAct := (appsSort = st[2])
        if (isAct) {
            GdipFillRoundRect(g, sx, sy, sw, sh, 7, 0xFF282C3A)
            GdipDrawText(g, st[1], sx, sy, sw, sh, 9.8, 0xFFF8FAFC, true, 1, 1)
        } else {
            GdipFillRoundRect(g, sx, sy, sw, sh, 7, 0xFF181A22)
            GdipDrawText(g, st[1], sx, sy, sw, sh, 9.8, 0xFF94A3B8, false, 1, 1)
        }
        AddHit(sx, sy, sw, sh, "appsSort", st[2])
    }

    ; --- Column Headers ---
    hy := 124
    GdipDrawText(g, "Program", pad + 8, hy, 145, 16, 9.5, 0xFF94A3B8, false, 0, 1)
    GdipDrawText(g, "CPU", pad + 150, hy, 48, 16, 9.5, 0xFFFACC15, true, 2, 1)
    GdipDrawText(g, "RAM", pad + 202, hy, 64, 16, 9.5, 0xFFA855F7, true, 2, 1)
    GdipDrawText(g, "Net / I/O", pad + 270, hy, 62, 16, 9.5, 0xFF38BDF8, true, 2, 1)

    ; --- 8 App Rows ---
    rowStart := 146, rowH := 33, rowGap := 5
    tot := liveApps.Length
    if (tot = 0) {
        GdipFillRoundRect(g, pad, rowStart, fullW, 290, 10, 0xFF181A22)
        GdipDrawText(g, "Scanning running apps...", pad, rowStart + 125, fullW, 24, 11.0, 0xFF94A3B8, false, 1, 1)
        return
    }

    visCnt := Min(8, tot - appsScroll)
    Loop visCnt {
        app := liveApps[appsScroll + A_Index]
        ry := rowStart + (A_Index - 1) * (rowH + rowGap)
        GdipFillRoundRect(g, pad, ry, fullW, rowH, 8, 0xFF181A22)

        dispName := (app.cnt > 1) ? (app.name " (" app.cnt ")") : app.name
        if (StrLen(dispName) > 20)
            dispName := SubStr(dispName, 1, 18) " .."
        ramStr := (app.ram >= 1024.0) ? Format("{:.2f} GB", app.ram / 1024.0) : (Round(app.ram) " MB")
        ioStr  := FormatSpeedCompact(app.io)

        GdipDrawText(g, dispName, pad + 10, ry, 142, rowH, 10.2, 0xFFF8FAFC, true, 0, 1)
        GdipDrawText(g, Format("{:.1f}%", app.cpu), pad + 150, ry, 48, rowH, 9.8, 0xFFE2E8F0, true, 2, 1)
        GdipDrawText(g, ramStr, pad + 202, ry, 64, rowH, 9.8, 0xFFE2E8F0, true, 2, 1)
        GdipDrawText(g, ioStr, pad + 270, ry, 62, rowH, 9.6, 0xFF94A3B8, false, 2, 1)

        ; Close/Kill X button
        kx := flyW - pad - 28, ky := ry + 6, ksz := 21
        GdipFillRoundRect(g, kx, ky, ksz, ksz, 5, 0xFF232634)
        DrawVectorClose(g, kx + 6.5, ky + 6.5, 8, 0xFFCBD5E1)
        AddHit(kx, ky, ksz, ksz, "killApp", app.name)
    }

    ; --- Pagination Bar ---
    py := flyH - 66, ph := 32
    GdipFillRoundRect(g, pad, py, fullW, ph, 8, 0xFF181A22)
    sFrom := appsScroll + 1
    sTo := Min(tot, appsScroll + 8)
    GdipDrawText(g, "Showing " sFrom "-" sTo " of " tot " apps  (Scroll wheel supported)", pad + 10, py, fullW - 80, ph, 9.0, 0xFF94A3B8, false, 0, 1)

    ; Up / Down buttons
    ux := flyW - pad - 66, dx := flyW - pad - 34, by := py + 4, bw := 28, bh := 24
    GdipFillRoundRect(g, ux, by, bw, bh, 6, 0xFF232634)
    GdipDrawText(g, "▲", ux, by, bw, bh, 8.5, appsScroll > 0 ? 0xFFF8FAFC : 0xFF475569, true, 1, 1)
    AddHit(ux, by, bw, bh, "appsUp")

    GdipFillRoundRect(g, dx, by, bw, bh, 6, 0xFF232634)
    GdipDrawText(g, "▼", dx, by, bw, bh, 8.5, (appsScroll + 8 < tot) ? 0xFFF8FAFC : 0xFF475569, true, 1, 1)
    AddHit(dx, by, bw, bh, "appsDown")
}

DrawStatsTab(g) {
    global flyW, sessionDownBytes, sessionUpBytes, peakCpu, peakRam, peakGpu, sysData
    pad := 14, fullW := flyW - pad * 2
    y := 94

    rows := [
        ["Session Downloaded", FormatBytes(sessionDownBytes), 0xFF34D399],
        ["Session Uploaded", FormatBytes(sessionUpBytes), 0xFF22D3EE],
        ["Peak CPU Usage", peakCpu "%", 0xFFFACC15],
        ["Peak RAM Usage", peakRam "%", 0xFFA855F7],
        ["Peak GPU Usage", sysData["gpuReady"] ? (peakGpu "%") : "N/A", 0xFF34D399]
    ]

    GdipFillRoundRect(g, pad, y, fullW, 294, 10, 0xFF181A22)
    GdipDrawText(g, "Current Session Summary (In-Memory)", pad + 14, y + 12, fullW - 28, 18, 10.5, 0xFF94A3B8, true, 0, 1)
    for idx, r in rows {
        ry := y + 44 + (idx - 1) * 46
        if (idx > 1)
            GdipDrawLine(g, pad + 14, ry - 6, flyW - pad - 14, ry - 6, 0xFF242836, 1.0)
        GdipDrawText(g, r[1], pad + 16, ry, 200, 32, 11.0, 0xFFCBD5E1, false, 0, 1)
        GdipDrawText(g, r[2], flyW - pad - 140, ry, 124, 32, 12.5, r[3], true, 2, 1)
    }
}

GetFolderSizeMB(dirPath) {
    if (!DirExist(dirPath))
        return 0.0
    tot := 0
    try {
        Loop Files, dirPath "\*", "FR"
            tot += A_LoopFileSize
    }
    return Round(tot / 1048576.0, 1)
}

CleanFolderSafe(dirPath) {
    if (!DirExist(dirPath))
        return 0.0
    freed := 0
    try {
        Loop Files, dirPath "\*", "FR" {
            sz := A_LoopFileSize
            try {
                FileDelete(A_LoopFileFullPath)
                freed += sz
            }
        }
        Loop Files, dirPath "\*", "DR" {
            try DirDelete(A_LoopFileFullPath, false)
        }
    }
    return Round(freed / 1048576.0, 1)
}

FormatMB(mb) {
    if (mb >= 1024)
        return Format("{:.2f} GB", mb / 1024.0)
    return Format("{:.1f} MB", mb)
}

ScanCleanSizes() {
    global cleanData, flyVisible, activeTab
    la := EnvGet("LOCALAPPDATA")
    cleanData["userTemp"] := GetFolderSizeMB(A_Temp) + GetFolderSizeMB(la "\CrashDumps")
    cleanData["winTemp"]  := GetFolderSizeMB(A_WinDir "\Temp")
    cleanData["shader"]   := GetFolderSizeMB(la "\D3DSCache") + GetFolderSizeMB(la "\NVIDIA\DXCache") + GetFolderSizeMB(la "\NVIDIA\GLCache")
    cleanData["scanned"]  := true
    if (flyVisible && activeTab = 6)
        DrawFlyout()
}

BoostWorkingSets() {
    before := GetRamInfo().used
    hPsapi := DllCall("LoadLibrary", "Str", "psapi.dll", "Ptr")
    try {
        for p in ComObjGet("winmgmts:").ExecQuery("SELECT ProcessId FROM Win32_Process") {
            pid := p.ProcessId
            if (pid <= 4)
                continue
            hProc := DllCall("OpenProcess", "UInt", 0x0500, "Int", 0, "UInt", pid, "Ptr")
            if (hProc) {
                try DllCall("psapi\EmptyWorkingSet", "Ptr", hProc)
                DllCall("CloseHandle", "Ptr", hProc)
            }
        }
    }
    if (hPsapi)
        DllCall("FreeLibrary", "Ptr", hPsapi)
    after := GetRamInfo().used
    return Max(0.0, Round((before - after) * 1024.0))
}

RunRamBoost() {
    global cleanData, flyVisible, activeTab
    freedMB := BoostWorkingSets()
    UpdateSystemStats()
    DrawPill()
    cleanData["status"] := (freedMB > 0) ? ("Boosted RAM • Freed ~" Round(freedMB) " MB") : "RAM working sets trimmed"
    if (flyVisible && activeTab = 6)
        DrawFlyout()
}

RunCleanMode(mode) {
    global cleanData, flyVisible, activeTab
    la := EnvGet("LOCALAPPDATA")
    if (mode = "userTemp") {
        f := CleanFolderSafe(A_Temp) + CleanFolderSafe(la "\CrashDumps")
        cleanData["status"] := "Cleared User Temp (" FormatMB(f) " freed)"
    } else if (mode = "winTemp") {
        f := CleanFolderSafe(A_WinDir "\Temp")
        cleanData["status"] := "Cleared Windows Temp (" FormatMB(f) " freed)"
    } else if (mode = "shader") {
        f := CleanFolderSafe(la "\D3DSCache") + CleanFolderSafe(la "\NVIDIA\DXCache") + CleanFolderSafe(la "\NVIDIA\GLCache")
        cleanData["status"] := "Cleared Shader Cache (" FormatMB(f) " freed)"
    } else if (mode = "recycle") {
        try DllCall("shell32\SHEmptyRecycleBinW", "Ptr", 0, "Ptr", 0, "UInt", 0x7)
        cleanData["status"] := "Recycle Bin emptied"
    } else if (mode = "dns") {
        try RunWait("ipconfig /flushdns", , "Hide")
        cleanData["status"] := "DNS cache flushed"
    }
    ScanCleanSizes()
    if (flyVisible && activeTab = 6)
        DrawFlyout()
}

RunCleanAll() {
    global cleanData, flyVisible, activeTab
    la := EnvGet("LOCALAPPDATA")
    f := CleanFolderSafe(A_Temp) + CleanFolderSafe(la "\CrashDumps")
        + CleanFolderSafe(A_WinDir "\Temp")
        + CleanFolderSafe(la "\D3DSCache") + CleanFolderSafe(la "\NVIDIA\DXCache") + CleanFolderSafe(la "\NVIDIA\GLCache")
    try DllCall("shell32\SHEmptyRecycleBinW", "Ptr", 0, "Ptr", 0, "UInt", 0x7)
    try RunWait("ipconfig /flushdns", , "Hide")
    freedRam := BoostWorkingSets()
    UpdateSystemStats()
    DrawPill()
    cleanData["status"] := "Cleaned " FormatMB(f) " cache" (freedRam > 0 ? (" + ~" Round(freedRam) " MB RAM freed") : " + RAM trimmed")
    ScanCleanSizes()
    if (flyVisible && activeTab = 6)
        DrawFlyout()
}

DrawCleanTab(g) {
    global flyW, flyH, sysData, cleanData, flyHits, hoverHitIdx
    pad := 14, fullW := flyW - pad * 2
    y := 92

    ; --- Hero Card: RAM Optimizer ---
    GdipFillRoundRect(g, pad, y, fullW, 88, 10, 0xFF181A22)
    GdipDrawText(g, "RAM Optimizer", pad + 14, y + 10, 180, 18, 11.5, 0xFFF8FAFC, true, 0, 1)
    GdipDrawText(g, "Trim background process memory & standby load", pad + 14, y + 29, 240, 15, 8.8, 0xFF94A3B8, false, 0, 1)

    rPct := sysData["ramPct"]
    rCol := rPct >= 85 ? 0xFFEF4444 : (rPct >= 70 ? 0xFFF59E0B : 0xFFA855F7)
    GdipDrawText(g, rPct "%  (" Format("{:.1f} / {:.1f} GB", sysData["ramUsed"], sysData["ramTotal"]) ")", pad + 14, y + 52, 220, 22, 12.0, rCol, true, 0, 1)

    bx := flyW - pad - 108, by := y + 26, bw := 94, bh := 34
    AddHit(bx, by, bw, bh, "boostRam")
    isBHov := (hoverHitIdx = flyHits.Length)
    GdipFillRoundRect(g, bx, by, bw, bh, 8, isBHov ? 0xFF0284C7 : 0xFF0369A1)
    GdipDrawText(g, "Boost RAM", bx, by, bw, bh, 10.2, 0xFFF8FAFC, true, 1, 1)

    ; --- Generic Cache Cleanup Rows ---
    y += 98
    GdipDrawText(g, "SYSTEM CACHE CLEANUP", pad + 2, y, fullW, 16, 8.8, 0xFF94A3B8, true, 0, 1)
    y += 20

    rows := [
        ["User Temp & Crash Dumps", cleanData["scanned"] ? FormatMB(cleanData["userTemp"]) : "...", "userTemp", "Clean"],
        ["Windows Temp Files",      cleanData["scanned"] ? FormatMB(cleanData["winTemp"])  : "...", "winTemp",  "Clean"],
        ["GPU & DirectX Shader Cache", cleanData["scanned"] ? FormatMB(cleanData["shader"]) : "...", "shader", "Clean"],
        ["Recycle Bin",             "System Trash", "recycle", "Empty"],
        ["DNS Resolver Cache",      "Network Cache", "dns", "Flush"]
    ]
    for idx, r in rows {
        ry := y + (idx - 1) * 44
        GdipFillRoundRect(g, pad, ry, fullW, 38, 8, 0xFF181A22)
        GdipDrawText(g, r[1], pad + 12, ry + 4, 210, 16, 10.0, 0xFFF8FAFC, true, 0, 1)
        GdipDrawText(g, r[2], pad + 12, ry + 20, 210, 14, 8.8, 0xFF94A3B8, false, 0, 1)

        cbx := flyW - pad - 76, cby := ry + 7, cbw := 64, cbh := 24
        AddHit(cbx, cby, cbw, cbh, "cleanMode", r[3])
        isCHov := (hoverHitIdx = flyHits.Length)
        GdipFillRoundRect(g, cbx, cby, cbw, cbh, 6, isCHov ? 0xFF2D3347 : 0xFF232634)
        GdipDrawText(g, r[4], cbx, cby, cbw, cbh, 9.2, 0xFFE2E8F0, true, 1, 1)
    }

    ; --- Status + Clean All Button ---
    stY := y + 224
    GdipDrawText(g, cleanData["status"], pad + 4, stY, fullW - 8, 18, 9.0, 0xFF34D399, true, 1, 1)

    allY := flyH - 64
    AddHit(pad, allY, fullW, 30, "cleanAll")
    isAHov := (hoverHitIdx = flyHits.Length)
    GdipFillRoundRect(g, pad, allY, fullW, 30, 8, isAHov ? 0xFF059669 : 0xFF065F46)
    GdipDrawText(g, "Clean All Cache & Boost RAM", pad, allY, fullW, 30, 10.2, 0xFFFFFFFF, true, 1, 1)
}

DrawSettingsTab(g) {
    global flyW, cfg
    pad := 14, fullW := flyW - pad * 2
    y := 94

    ; Taskbar Modules Card
    GdipFillRoundRect(g, pad, y, fullW, 212, 10, 0xFF181A22)
    GdipDrawText(g, "Taskbar Pill Modules (Left Dock)", pad + 14, y + 10, fullW - 28, 18, 10.5, 0xFF94A3B8, true, 0, 1)
    toggles := [
        ["Show Weather", "showWeather"],
        ["Show CPU Usage & Temp", "showCpu"],
        ["Show GPU Usage & Temp", "showGpu"],
        ["Show Memory (RAM)", "showRam"],
        ["Show Network Speed", "showNet"]
    ]
    for idx, t in toggles {
        ry := y + 36 + (idx - 1) * 34
        GdipDrawText(g, t[1], pad + 16, ry, 240, 26, 10.8, 0xFFE2E8F0, false, 0, 1)
        DrawToggleSwitch(g, flyW - pad - 54, ry + 3, cfg[t[2]], "toggle", t[2])
    }

    ; Preferences Card
    y2 := y + 220
    GdipFillRoundRect(g, pad, y2, fullW, 232, 10, 0xFF181A22)
    GdipDrawText(g, "Preferences", pad + 14, y2 + 10, fullW - 28, 18, 10.5, 0xFF94A3B8, true, 0, 1)

    ; Taskbar Screen (Screen 1 | Screen 2 | Both)
    GdipDrawText(g, "Taskbar Screen", pad + 16, y2 + 34, 130, 26, 10.5, 0xFFE2E8F0, false, 0, 1)
    monBtns := [["Screen 1", "Main", 64], ["Screen 2", "2nd", 64], ["Both", "Both", 48]]
    bx := flyW - pad - 14 - (64 + 64 + 48 + 12)
    for mb in monBtns {
        act := (cfg["barMonitor"] = mb[2])
        GdipFillRoundRect(g, bx, y2 + 35, mb[3], 23, 6, act ? 0xFF1E3A5F : 0xFF262A38)
        if (act)
            GdipDrawRoundRect(g, bx, y2 + 35, mb[3], 23, 6, 0xFF38BDF8, 1.0)
        GdipDrawText(g, mb[1], bx, y2 + 35, mb[3], 23, 9.3, act ? 0xFF38BDF8 : 0xFF94A3B8, true, 1, 1)
        AddHit(bx, y2 + 35, mb[3], 23, "setBarMon", mb[2])
        bx += mb[3] + 6
    }

    ; Hub Window Screen (Auto | Screen 1 | Screen 2)
    GdipDrawText(g, "Hub Window Screen", pad + 16, y2 + 67, 145, 26, 10.5, 0xFFE2E8F0, false, 0, 1)
    hubBtns := [["Auto", "Auto", 48], ["Screen 1", "Main", 64], ["Screen 2", "2nd", 64]]
    hx := flyW - pad - 14 - (48 + 64 + 64 + 12)
    for hb in hubBtns {
        act := (cfg["flyoutMon"] = hb[2])
        GdipFillRoundRect(g, hx, y2 + 68, hb[3], 23, 6, act ? 0xFF1E3A5F : 0xFF262A38)
        if (act)
            GdipDrawRoundRect(g, hx, y2 + 68, hb[3], 23, 6, 0xFF38BDF8, 1.0)
        GdipDrawText(g, hb[1], hx, y2 + 68, hb[3], 23, 9.3, act ? 0xFF38BDF8 : 0xFF94A3B8, true, 1, 1)
        AddHit(hx, y2 + 68, hb[3], 23, "setFlyoutMon", hb[2])
        hx += hb[3] + 6
    }

    ; Temperature Unit
    GdipDrawText(g, "Temperature Unit", pad + 16, y2 + 100, 180, 26, 10.5, 0xFFE2E8F0, false, 0, 1)
    GdipFillRoundRect(g, flyW - pad - 68, y2 + 101, 54, 23, 6, 0xFF262A38)
    GdipDrawText(g, "°" cfg["unit"], flyW - pad - 68, y2 + 101, 54, 23, 10.3, 0xFF38BDF8, true, 1, 1)
    AddHit(flyW - pad - 68, y2 + 101, 54, 23, "unit")

    ; Pill Opacity
    GdipDrawText(g, "Pill Opacity", pad + 16, y2 + 133, 160, 26, 10.5, 0xFFE2E8F0, false, 0, 1)
    GdipFillRoundRect(g, flyW - pad - 108, y2 + 134, 24, 23, 6, 0xFF262A38)
    GdipDrawText(g, "-", flyW - pad - 108, y2 + 134, 24, 23, 12.0, 0xFFF8FAFC, true, 1, 1)
    AddHit(flyW - pad - 108, y2 + 134, 24, 23, "opDown")
    GdipDrawText(g, cfg["pillOpacity"] "%", flyW - pad - 82, y2 + 134, 42, 23, 10.3, 0xFFF8FAFC, true, 1, 1)
    GdipFillRoundRect(g, flyW - pad - 38, y2 + 134, 24, 23, 6, 0xFF262A38)
    GdipDrawText(g, "+", flyW - pad - 38, y2 + 134, 24, 23, 12.0, 0xFFF8FAFC, true, 1, 1)
    AddHit(flyW - pad - 38, y2 + 134, 24, 23, "opUp")

    ; Start with Windows
    GdipDrawText(g, "Run on Windows Startup", pad + 16, y2 + 166, 220, 26, 10.5, 0xFFE2E8F0, false, 0, 1)
    DrawToggleSwitch(g, flyW - pad - 54, y2 + 169, IsStartupEnabled(), "startup", "")

    ; Note
    GdipDrawText(g, "Tip: Run HWiNFO64 with Shared Memory for CPU Temp/Fan.", pad + 16, y2 + 202, fullW - 32, 18, 8.8, 0xFF64748B, false, 0, 1)
}

DrawToggleSwitch(g, x, y, on, action, param) {
    bg := on ? 0xFF38BDF8 : 0xFF2D3244
    GdipFillRoundRect(g, x, y, 38, 20, 10, bg)
    knobX := on ? (x + 20) : (x + 2)
    GdipFillEllipse(g, knobX, y + 2, 16, 16, 0xFFF8FAFC)
    AddHit(x - 4, y - 4, 46, 28, action, param)
}

; ==============================================================================
; VECTOR ICONS & FORMATTERS
; ==============================================================================

DrawMiniWeatherIcon(g, x, y, sz, code, isDay := 1) {
    if (code <= 1) {
        if (isDay = 0)
            DrawRadiantMoon(g, x, y, sz)
        else
            DrawRadiantSun(g, x, y, sz, 0xFFFACC15)
    } else if (code = 2) {
        DrawRadiantSun(g, x - sz*0.04, y - sz*0.04, sz*0.64, 0xFFFACC15)
        GdipFillEllipse(g, x + sz*0.26, y + sz*0.34, sz*0.42, sz*0.42, 0xFFCBD5E1)
        GdipFillRoundRect(g, x + sz*0.16, y + sz*0.48, sz*0.72, sz*0.32, sz*0.16, 0xFFE2E8F0)
    } else {
        GdipFillEllipse(g, x + sz*0.22, y + sz*0.20, sz*0.44, sz*0.44, 0xFF94A3B8)
        GdipFillRoundRect(g, x + sz*0.12, y + sz*0.38, sz*0.76, sz*0.36, sz*0.18, 0xFFCBD5E1)
        if (code >= 51) {
            GdipDrawLine(g, x + sz*0.32, y + sz*0.80, x + sz*0.26, y + sz*0.94, 0xFF38BDF8, 1.8)
            GdipDrawLine(g, x + sz*0.54, y + sz*0.80, x + sz*0.48, y + sz*0.94, 0xFF38BDF8, 1.8)
        }
    }
}

DrawRadiantSun(g, x, y, sz, col := 0xFFFACC15) {
    cx := x + sz / 2.0, cy := y + sz / 2.0
    GdipFillEllipse(g, cx - sz*0.34, cy - sz*0.34, sz*0.68, sz*0.68, 0x28FBBF24)
    r1 := sz * 0.30, r2 := sz * 0.46, sw := Max(1.2, sz * 0.055)
    Loop 8 {
        ang := (A_Index - 1) * 45.0 * 3.14159265 / 180.0
        GdipDrawLine(g, cx + r1*Cos(ang), cy + r1*Sin(ang), cx + r2*Cos(ang), cy + r2*Sin(ang), col, sw)
    }
    GdipFillEllipse(g, cx - sz*0.24, cy - sz*0.24, sz*0.48, sz*0.48, col)
    GdipFillEllipse(g, cx - sz*0.16, cy - sz*0.16, sz*0.30, sz*0.30, 0x88FEF08A)
}

DrawRadiantMoon(g, x, y, sz) {
    cx := x + sz / 2.0, cy := y + sz / 2.0
    GdipFillEllipse(g, cx - sz*0.38, cy - sz*0.38, sz*0.76, sz*0.76, 0x2493C5FD)
    GdipFillEllipse(g, cx - sz*0.28, cy - sz*0.28, sz*0.56, sz*0.56, 0xFFE2E8F0)
    GdipFillEllipse(g, cx - sz*0.09, cy - sz*0.32, sz*0.46, sz*0.46, 0xFF13141A)
}

DrawVectorPin(g, x, y, col) {
    GdipFillRoundRect(g, x + 3, y + 1, 8, 2.5, 1.2, col)
    GdipFillRoundRect(g, x + 4.5, y + 3, 5, 5, 1.0, col)
    GdipFillRoundRect(g, x + 2, y + 7.5, 10, 2.2, 1.0, col)
    GdipDrawLine(g, x + 7, y + 9.5, x + 7, y + 14.5, col, 1.7)
}

DrawVectorRefresh(g, x, y, sz, col) {
    r := (sz - 3) / 2.0, cx := x + sz / 2.0, cy := y + sz / 2.0
    GdipDrawArc(g, cx - r, cy - r, r * 2, r * 2, 35, 280, col, 1.7)
    ex := cx + r * 0.7071, ey := cy - r * 0.7071
    GdipDrawLine(g, ex, ey, ex - 3.8, ey, col, 1.7)
    GdipDrawLine(g, ex, ey, ex, ey - 3.8, col, 1.7)
}

DrawVectorClose(g, x, y, sz, col) {
    GdipDrawLine(g, x, y, x + sz, y + sz, col, 1.8)
    GdipDrawLine(g, x + sz, y, x, y + sz, col, 1.8)
}

DrawIconCPU(g, x, y, sz, col := 0xFFFACC15) {
    for i in [0.30, 0.50, 0.70] {
        GdipDrawLine(g, x + sz*i, y + sz*0.04, x + sz*i, y + sz*0.20, col, 1.4)
        GdipDrawLine(g, x + sz*i, y + sz*0.80, x + sz*i, y + sz*0.96, col, 1.4)
        GdipDrawLine(g, x + sz*0.04, y + sz*i, x + sz*0.20, y + sz*i, col, 1.4)
        GdipDrawLine(g, x + sz*0.80, y + sz*i, x + sz*0.96, y + sz*i, col, 1.4)
    }
    GdipDrawRoundRect(g, x + sz*0.20, y + sz*0.20, sz*0.60, sz*0.60, sz*0.12, col, 1.6)
    GdipFillRoundRect(g, x + sz*0.36, y + sz*0.36, sz*0.28, sz*0.28, sz*0.06, col)
}

DrawIconGPU(g, x, y, sz, col := 0xFF34D399) {
    GdipDrawLine(g, x + sz*0.10, y + sz*0.18, x + sz*0.10, y + sz*0.82, col, 1.6)
    GdipDrawRoundRect(g, x + sz*0.12, y + sz*0.24, sz*0.80, sz*0.50, sz*0.10, col, 1.5)
    GdipDrawArc(g, x + sz*0.22, y + sz*0.34, sz*0.26, sz*0.26, 0, 360, col, 1.4)
    GdipDrawArc(g, x + sz*0.56, y + sz*0.34, sz*0.26, sz*0.26, 0, 360, col, 1.4)
    GdipDrawLine(g, x + sz*0.28, y + sz*0.82, x + sz*0.76, y + sz*0.82, col, 1.5)
}

DrawIconRAM(g, x, y, sz, col := 0xFFA855F7) {
    GdipFillRoundRect(g, x + sz*0.06, y + sz*0.24, sz*0.88, sz*0.44, sz*0.10, col)
    GdipFillRoundRect(g, x + sz*0.15, y + sz*0.33, sz*0.18, sz*0.24, 1.0, 0xFF14151A)
    GdipFillRoundRect(g, x + sz*0.41, y + sz*0.33, sz*0.18, sz*0.24, 1.0, 0xFF14151A)
    GdipFillRoundRect(g, x + sz*0.67, y + sz*0.33, sz*0.18, sz*0.24, 1.0, 0xFF14151A)
    for i in [0.18, 0.34, 0.50, 0.66, 0.82]
        GdipDrawLine(g, x + sz*i, y + sz*0.70, x + sz*i, y + sz*0.86, col, 1.5)
}

DrawIconArrowUp(g, x, y, sz, col := 0xFF22D3EE) {
    cx := x + sz*0.50
    GdipDrawLine(g, cx, y + sz*0.12, cx, y + sz*0.92, col, 1.8)
    GdipDrawLine(g, cx, y + sz*0.12, x + sz*0.16, y + sz*0.46, col, 1.8)
    GdipDrawLine(g, cx, y + sz*0.12, x + sz*0.84, y + sz*0.46, col, 1.8)
}

DrawIconArrowDown(g, x, y, sz, col := 0xFF34D399) {
    cx := x + sz*0.50
    GdipDrawLine(g, cx, y + sz*0.08, cx, y + sz*0.88, col, 1.8)
    GdipDrawLine(g, cx, y + sz*0.88, x + sz*0.16, y + sz*0.54, col, 1.8)
    GdipDrawLine(g, cx, y + sz*0.88, x + sz*0.84, y + sz*0.54, col, 1.8)
}

FormatSpeed(kb) {
    if (kb >= 1024)
        return Format("{:.2f} MB/s", kb / 1024.0)
    return Format("{:.1f} KB/s", kb)
}

FormatSpeedCompact(kb) {
    if (kb >= 1024)
        return Format("{:.1f} MB/s", kb / 1024.0)
    return Round(kb) " KB/s"
}

FormatBytes(b) {
    if (b >= 1073741824)
        return Format("{:.2f} GB", b / 1073741824.0)
    if (b >= 1048576)
        return Format("{:.1f} MB", b / 1048576.0)
    return Round(b / 1024.0) " KB"
}

; ==============================================================================
; CACHED HiDPI GDI+ CORE
; ==============================================================================

InitGDIPlus() {
    global gdiToken, famRegular, famSemi
    DllCall("LoadLibrary", "Str", "gdiplus")
    si := Buffer(24, 0)
    NumPut("UInt", 1, si, 0)
    DllCall("gdiplus\GdiplusStartup", "Ptr*", &gdiToken, "Ptr", si, "Ptr", 0)
    DllCall("gdiplus\GdipCreateFontFamilyFromName", "WStr", "Segoe UI", "Ptr", 0, "Ptr*", &famRegular)
    DllCall("gdiplus\GdipCreateFontFamilyFromName", "WStr", "Segoe UI Semibold", "Ptr", 0, "Ptr*", &famSemi)
    if (!famSemi)
        famSemi := famRegular
}

CreateSurface(physW, physH) {
    hdc := DllCall("CreateCompatibleDC", "Ptr", 0, "Ptr")
    bi := Buffer(40, 0)
    NumPut("UInt", 40, bi, 0), NumPut("Int", physW, bi, 4), NumPut("Int", -physH, bi, 8)
    NumPut("UShort", 1, bi, 12), NumPut("UShort", 32, bi, 14)
    hbm := DllCall("CreateDIBSection", "Ptr", hdc, "Ptr", bi, "UInt", 0, "Ptr*", 0, "Ptr", 0, "UInt", 0, "Ptr")
    obm := DllCall("SelectObject", "Ptr", hdc, "Ptr", hbm, "Ptr")
    DllCall("gdiplus\GdipCreateFromHDC", "Ptr", hdc, "Ptr*", &g := 0)
    DllCall("gdiplus\GdipSetSmoothingMode", "Ptr", g, "Int", 4)
    DllCall("gdiplus\GdipSetPixelOffsetMode", "Ptr", g, "Int", 4)
    DllCall("gdiplus\GdipSetCompositingQuality", "Ptr", g, "Int", 2)
    DllCall("gdiplus\GdipSetTextRenderingHint", "Ptr", g, "Int", 3)
    DllCall("gdiplus\GdipSetTextContrast", "Ptr", g, "UInt", 1)
    return {hdc: hdc, hbm: hbm, obm: obm, g: g, w: physW, h: physH}
}

EnsurePillSurface(physW, physH) {
    global pillSurface, g_isExiting
    if (g_isExiting || physW <= 0 || physH <= 0)
        return 0
    if (IsObject(pillSurface) && pillSurface.w = physW && pillSurface.h = physH) {
        DllCall("gdiplus\GdipGraphicsClear", "Ptr", pillSurface.g, "UInt", 0)
        return pillSurface
    }
    if (IsObject(pillSurface))
        FreeSurface(pillSurface)
    pillSurface := CreateSurface(physW, physH)
    return pillSurface
}

EnsureFlyoutSurface(physW, physH) {
    global flySurface, g_isExiting
    if (g_isExiting || physW <= 0 || physH <= 0)
        return 0
    if (IsObject(flySurface) && flySurface.w = physW && flySurface.h = physH) {
        DllCall("gdiplus\GdipGraphicsClear", "Ptr", flySurface.g, "UInt", 0)
        return flySurface
    }
    if (IsObject(flySurface))
        FreeSurface(flySurface)
    flySurface := CreateSurface(physW, physH)
    return flySurface
}

PresentSurface(hwnd, ctx) {
    static ptSrc := Buffer(8, 0), sz := Buffer(8, 0)
    NumPut("Int", ctx.w, sz, 0), NumPut("Int", ctx.h, sz, 4)
    blend := 0x01FF0000
    DllCall("UpdateLayeredWindow", "Ptr", hwnd, "Ptr", 0, "Ptr", 0, "Ptr", sz, "Ptr", ctx.hdc, "Ptr", ptSrc, "UInt", 0, "UInt*", blend, "UInt", 2)
}

FreeSurface(ctx) {
    try DllCall("gdiplus\GdipDeleteGraphics", "Ptr", ctx.g)
    try DllCall("SelectObject", "Ptr", ctx.hdc, "Ptr", ctx.obm)
    try DllCall("DeleteObject", "Ptr", ctx.hbm)
    try DllCall("DeleteDC", "Ptr", ctx.hdc)
}

GetCachedFont(pxSize, semi := false) {
    global fontCache, famRegular, famSemi, S
    key := (semi ? "S_" : "R_") Round(pxSize * 10)
    if (fontCache.Has(key))
        return fontCache[key]
    fam := semi ? famSemi : famRegular
    style := (semi && famSemi = famRegular) ? 1 : 0
    DllCall("gdiplus\GdipCreateFont", "Ptr", fam, "Float", pxSize * S, "Int", style, "Int", 2, "Ptr*", &fnt := 0)
    fontCache[key] := fnt
    return fnt
}

GetCachedFormat(alignH, alignV) {
    global fmtCache
    key := alignH "_" alignV
    if (fmtCache.Has(key))
        return fmtCache[key]
    DllCall("gdiplus\GdipCreateStringFormat", "Int", 0x00001000, "UShort", 0, "Ptr*", &fmt := 0)
    DllCall("gdiplus\GdipSetStringFormatAlign", "Ptr", fmt, "Int", alignH)
    DllCall("gdiplus\GdipSetStringFormatLineAlign", "Ptr", fmt, "Int", alignV)
    fmtCache[key] := fmt
    return fmt
}

GetCachedBrush(argb) {
    global brushCache
    if (brushCache.Has(argb))
        return brushCache[argb]
    DllCall("gdiplus\GdipCreateSolidFill", "UInt", argb, "Ptr*", &br := 0)
    brushCache[argb] := br
    return br
}

GetCachedPen(argb, sw, rounded := false) {
    global penCache, S
    key := argb "_" Round(sw * 10) "_" (rounded ? 1 : 0)
    if (penCache.Has(key))
        return penCache[key]
    DllCall("gdiplus\GdipCreatePen1", "UInt", argb, "Float", sw * S, "Int", 2, "Ptr*", &pen := 0)
    if (rounded) {
        DllCall("gdiplus\GdipSetPenStartCap", "Ptr", pen, "Int", 2)
        DllCall("gdiplus\GdipSetPenEndCap", "Ptr", pen, "Int", 2)
    }
    penCache[key] := pen
    return pen
}

CreateRoundRectPath(x, y, w, h, r) {
    global S
    sx := x * S, sy := y * S, sw := w * S, sh := h * S, sr := r * S
    DllCall("gdiplus\GdipCreatePath", "Int", 0, "Ptr*", &p := 0)
    d := Min(sr * 2, Min(sw, sh))
    DllCall("gdiplus\GdipAddPathArc", "Ptr", p, "Float", sx, "Float", sy, "Float", d, "Float", d, "Float", 180, "Float", 90)
    DllCall("gdiplus\GdipAddPathArc", "Ptr", p, "Float", sx + sw - d, "Float", sy, "Float", d, "Float", d, "Float", 270, "Float", 90)
    DllCall("gdiplus\GdipAddPathArc", "Ptr", p, "Float", sx + sw - d, "Float", sy + sh - d, "Float", d, "Float", d, "Float", 0, "Float", 90)
    DllCall("gdiplus\GdipAddPathArc", "Ptr", p, "Float", sx, "Float", sy + sh - d, "Float", d, "Float", d, "Float", 90, "Float", 90)
    DllCall("gdiplus\GdipClosePathFigure", "Ptr", p)
    return p
}

GdipFillRoundRect(g, x, y, w, h, r, argb) {
    p := CreateRoundRectPath(x, y, w, h, r)
    DllCall("gdiplus\GdipFillPath", "Ptr", g, "Ptr", GetCachedBrush(argb), "Ptr", p)
    DllCall("gdiplus\GdipDeletePath", "Ptr", p)
}

GdipDrawRoundRect(g, x, y, w, h, r, argb, sw := 1.0) {
    p := CreateRoundRectPath(x, y, w, h, r)
    DllCall("gdiplus\GdipDrawPath", "Ptr", g, "Ptr", GetCachedPen(argb, sw), "Ptr", p)
    DllCall("gdiplus\GdipDeletePath", "Ptr", p)
}

GdipFillEllipse(g, x, y, w, h, argb) {
    global S
    DllCall("gdiplus\GdipFillEllipse", "Ptr", g, "Ptr", GetCachedBrush(argb), "Float", x * S, "Float", y * S, "Float", w * S, "Float", h * S)
}

GdipDrawLine(g, x1, y1, x2, y2, argb, sw := 1.0) {
    global S
    DllCall("gdiplus\GdipDrawLine", "Ptr", g, "Ptr", GetCachedPen(argb, sw), "Float", x1 * S, "Float", y1 * S, "Float", x2 * S, "Float", y2 * S)
}

GdipDrawArc(g, x, y, w, h, startAng, sweepAng, argb, sw := 2.0) {
    global S
    DllCall("gdiplus\GdipDrawArc", "Ptr", g, "Ptr", GetCachedPen(argb, sw, true), "Float", x * S, "Float", y * S, "Float", w * S, "Float", h * S, "Float", startAng, "Float", sweepAng)
}

GdipDrawRing(g, x, y, w, h, pct, bgCol, fgCol, sw := 3.0) {
    GdipDrawArc(g, x, y, w, h, 0, 360, bgCol, sw)
    if (pct > 0)
        GdipDrawArc(g, x, y, w, h, -90, (Min(100, pct) / 100.0) * 360.0, fgCol, sw)
}

GdipDrawText(g, txt, x, y, w, h, pxSize, argb, semi := false, alignH := 0, alignV := 0) {
    global S
    static rc := Buffer(16, 0)
    fnt := GetCachedFont(pxSize, semi)
    fmt := GetCachedFormat(alignH, alignV)
    NumPut("Float", Round(x * S), rc, 0), NumPut("Float", Round(y * S), rc, 4)
    NumPut("Float", w * S, rc, 8), NumPut("Float", h * S, rc, 12)
    DllCall("gdiplus\GdipDrawString", "Ptr", g, "WStr", txt, "Int", -1, "Ptr", fnt, "Ptr", rc, "Ptr", fmt, "Ptr", GetCachedBrush(argb))
}

; ==============================================================================
; HTTP & MINIMAL JSON PARSER
; ==============================================================================

HttpGet(url) {
    try {
        tmp := A_Temp "\syshub_lite_" A_TickCount ".json"
        RunWait('curl.exe -sL --max-time 6 -o "' tmp '" "' url '"', , "Hide")
        if FileExist(tmp) {
            content := FileRead(tmp, "UTF-8")
            try FileDelete(tmp)
            if (StrLen(content) > 10)
                return content
        }
    }
    try {
        req := ComObject("WinHttp.WinHttpRequest.5.1")
        req.SetTimeouts(4000, 4000, 5000, 6000)
        req.Open("GET", url, false)
        req.SetRequestHeader("User-Agent", "SystemHubLite/1.0")
        req.Send()
        if (req.Status = 200)
            return req.ResponseText
    }
    return ""
}

UriEncode(str) {
    out := ""
    buf := Buffer(StrPut(str, "UTF-8"))
    StrPut(str, buf, "UTF-8")
    Loop buf.Size - 1 {
        b := NumGet(buf, A_Index - 1, "UChar")
        if ((b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b = 45 || b = 95 || b = 46 || b = 126)
            out .= Chr(b)
        else
            out .= Format("%{:02X}", b)
    }
    return out
}

JsonParse(str) {
    pos := 1, len := StrLen(str)
    return ParseVal()

    SkipWS() {
        while (pos <= len && InStr(" `t`r`n", SubStr(str, pos, 1)))
            pos++
    }
    ParseVal() {
        SkipWS()
        ch := SubStr(str, pos, 1)
        if (ch = "{")
            return ParseObj()
        if (ch = "[")
            return ParseArr()
        if (ch = '"')
            return ParseStr()
        if (ch = "t") {
            pos += 4
            return true
        }
        if (ch = "f") {
            pos += 5
            return false
        }
        if (ch = "n") {
            pos += 4
            return ""
        }
        start := pos
        while (pos <= len && InStr("-0123456789.eE+", SubStr(str, pos, 1)))
            pos++
        return Number(SubStr(str, start, pos - start))
    }
    ParseObj() {
        obj := Map(), pos++
        SkipWS()
        if (SubStr(str, pos, 1) = "}") {
            pos++
            return obj
        }
        loop {
            SkipWS()
            k := ParseStr()
            SkipWS(), pos++
            obj[k] := ParseVal()
            SkipWS()
            ch := SubStr(str, pos, 1)
            pos++
            if (ch = "}")
                break
        }
        return obj
    }
    ParseArr() {
        arr := [], pos++
        SkipWS()
        if (SubStr(str, pos, 1) = "]") {
            pos++
            return arr
        }
        loop {
            arr.Push(ParseVal())
            SkipWS()
            ch := SubStr(str, pos, 1)
            pos++
            if (ch = "]")
                break
        }
        return arr
    }
    ParseStr() {
        pos++, out := ""
        while (pos <= len) {
            ch := SubStr(str, pos, 1)
            if (ch = '"') {
                pos++
                return out
            }
            if (ch = "\") {
                pos++
                esc := SubStr(str, pos, 1)
                if (esc = "n")
                    out .= "`n"
                else if (esc = "r")
                    out .= "`r"
                else if (esc = "t")
                    out .= "`t"
                else if (esc = "u") {
                    hex := SubStr(str, pos + 1, 4)
                    out .= Chr(Integer("0x" hex))
                    pos += 4
                } else {
                    out .= esc
                }
            } else {
                out .= ch
            }
            pos++
        }
        return out
    }
}


; ==============================================================================
; CLEANUP
; ==============================================================================

CleanupAndExit(*) {
    global g_isExiting, pillSurface, flySurface, fontCache, fmtCache, brushCache, penCache
    global famRegular, famSemi, gdiToken, hNvml
    g_isExiting := true
    if (IsObject(pillSurface))
        FreeSurface(pillSurface)
    if (IsObject(flySurface))
        FreeSurface(flySurface)
    for _, f in fontCache
        try DllCall("gdiplus\GdipDeleteFont", "Ptr", f)
    for _, fmt in fmtCache
        try DllCall("gdiplus\GdipDeleteStringFormat", "Ptr", fmt)
    for _, br in brushCache
        try DllCall("gdiplus\GdipDeleteBrush", "Ptr", br)
    for _, p in penCache
        try DllCall("gdiplus\GdipDeletePen", "Ptr", p)
    if (famSemi && famSemi != famRegular)
        try DllCall("gdiplus\GdipDeleteFontFamily", "Ptr", famSemi)
    if (famRegular)
        try DllCall("gdiplus\GdipDeleteFontFamily", "Ptr", famRegular)
    if (gdiToken)
        try DllCall("gdiplus\GdiplusShutdown", "Ptr", gdiToken)
    if (hNvml)
        try DllCall("nvml\nvmlShutdown")
}
