#Requires AutoHotkey v2.0
#SingleInstance Force
#Include ../#lib/descolada-AHK-v2-libraries/Lib/WinEvent.ahk
#Include ../#lib/Functions.ahk

/** Full path of the user-editable button configuration (created on first run). */
global CONFIG_FILE_PATH := A_ScriptDir "\Explobar.ini"
/** Full path of the persisted recent-folder list. */
global RECENT_FOLDERS_FILE_PATH := A_ScriptDir "\Explobar.recent.txt"
/** Maximum number of folders remembered in the Recent menu. */
global MAX_RECENT_FOLDERS := 15

/** The currently open toolbar, or `0` when none is shown. */
global activeToolbar := 0
/** Recently visited filesystem folders, newest first. */
global recentFolderPaths := LoadRecentFolders()

if !FileExist(CONFIG_FILE_PATH)
  CreateDefaultConfig()

/** `true` when Windows is set to use the dark theme for applications. */
global isDarkTheme := !RegRead("HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme",
  1)
if isDarkTheme
  EnableDarkMenus()

CoordMode "Mouse", "Screen"
HotIfWinActive "ahk_class CabinetWClass"
Hotkey IniRead(CONFIG_FILE_PATH, "Settings", "Hotkey", "^+Space"), ShowToolbar
HotIf

GroupAddWrapper("WhenToShow", "ahk_class CabinetWClass", "Explobar MainWindow")
WinEvent.Active((*) => ShowToolbar(), "ahk_class CabinetWClass")
WinEvent.NotActive(HandleCloseToolbar, "ahk_group WhenToShow")

SetTimer TrackCurrentFolder, 1000
A_TrayMenu.Add "Edit Explobar config", (*) => Run('notepad.exe "' CONFIG_FILE_PATH '"')

; ───────────────────────────── Explorer context ─────────────────────────────

/**
 * Finds the Shell COM object for an Explorer window's **active tab**.
 * 
 * @param {Integer} explorerHwnd - Handle of a `CabinetWClass` window.
 * @returns {ComObject|Integer} The `IWebBrowser2` object, or `0` if not found.
 */
GetActiveExplorerTab(explorerHwnd) {
  static IID_SHELL_BROWSER := "{000214E2-0000-0000-C000-000000000046}"
  activeTabHwnd := 0
  try activeTabHwnd := ControlGetHwnd("ShellTabWindowClass1", explorerHwnd)
  for shellWindow in ComObject("Shell.Application").Windows {
    try {
      if shellWindow.HWND != explorerHwnd
        continue
      if activeTabHwnd {
        shellBrowser := ComObjQuery(shellWindow, IID_SHELL_BROWSER, IID_SHELL_BROWSER)
        ComCall(3, shellBrowser, "uint*", &tabHwnd := 0)  ; IOleWindow::GetWindow
        if tabHwnd != activeTabHwnd
          continue
      }
      return shellWindow
    }
  }
  return 0
}

/**
 * Captures the folder and selection of an Explorer window.
 * 
 * @param {Integer} explorerHwnd - Handle of a `CabinetWClass` window.
 * @returns {Object} `{hwnd, shellWindow, folderPath, selectedPaths}`.
 *   `folderPath` is empty for virtual folders such as This PC.
 */
GetExplorerContext(explorerHwnd) {
  explorerContext := { hwnd: explorerHwnd, shellWindow: 0, folderPath: "", selectedPaths: [] }
  try {
    explorerContext.shellWindow := GetActiveExplorerTab(explorerHwnd)
    folderView := explorerContext.shellWindow.Document
    folderPath := folderView.Folder.Self.Path
    if DirExist(folderPath)
      explorerContext.folderPath := folderPath
    for selectedItem in folderView.SelectedItems()
      if FileExist(selectedItem.Path)
        explorerContext.selectedPaths.Push(selectedItem.Path)
  }
  return explorerContext
}

; ───────────────────────────────── Toolbar ──────────────────────────────────

/**
 * Builds and shows the floating toolbar at configured coordinates or the mouse pointer.
 * 
 * @param {String} [hotkeyName] - Supplied by `Hotkey`; unused.
 * @example
 * ```ini
 * ShowInMonitor=2
 * ShowAtCoords=625,97
 * ```
 */
ShowToolbar(hotkeyName := "") {
  global activeToolbar
  CloseToolbar()
  explorerContext := GetExplorerContext(WinExist("A"))
  showWithoutSelection := IniRead(CONFIG_FILE_PATH, "Settings", "ShowWithoutSelection", "1") = "1"
  if !explorerContext.selectedPaths.Length && !showWithoutSelection
    return

  monitorSetting := IniRead(CONFIG_FILE_PATH, "Settings", "ShowInMonitor", "__MISSING__")
  coordinateSetting := IniRead(CONFIG_FILE_PATH, "Settings", "ShowAtCoords", "__MISSING__")
  useConfiguredPosition := monitorSetting != "__MISSING__" && coordinateSetting != "__MISSING__"
  if useConfiguredPosition {
    monitorNumber := Integer(monitorSetting)
    if monitorNumber < 1 || monitorNumber > MonitorGetCount()
      throw ValueError("ShowInMonitor must be a valid monitor number.")
    if !RegExMatch(coordinateSetting, "^\s*(-?\d+)\s*,\s*(-?\d+)\s*$", &coordinateMatch)
      throw ValueError("ShowAtCoords must contain X,Y coordinates.")
    configuredX := Integer(coordinateMatch[1])
    configuredY := Integer(coordinateMatch[2])
    MonitorGetWorkArea(monitorNumber, &workAreaLeft, &workAreaTop, &workAreaRight, &workAreaBottom)
    workArea := { left: workAreaLeft, top: workAreaTop, right: workAreaRight, bottom: workAreaBottom }
  }

  toolbar := Gui("+AlwaysOnTop -Caption +ToolWindow +Border", "Explobar MainWindow")
  toolbar.MarginX := 4, toolbar.MarginY := 4
  toolbar.SetFont("s9" (isDarkTheme ? " cWhite" : ""), "Segoe UI")
  if isDarkTheme
    toolbar.BackColor := "202020"

  buttonsPerRow := Integer(IniRead(CONFIG_FILE_PATH, "Settings", "ButtonsPerRow", "6"))
  buttonCount := 0
  for sectionName in StrSplit(IniRead(CONFIG_FILE_PATH), "`n", "`r") {
    if InStr(sectionName, "Button.") != 1
      continue
    buttonConfig := ReadButtonConfig(sectionName)
    acceleratorPrefix := buttonCount < 9 ? "&" (buttonCount + 1) " " : ""
    positionOptions := buttonCount = 0 ? "xm ym"
      : Mod(buttonCount, buttonsPerRow) = 0 ? "xm y+4" : "x+4 yp"
    toolbarButton := toolbar.AddButton(positionOptions " w120 h30", acceleratorPrefix buttonConfig.label)
    if isDarkTheme
      DllCall("uxtheme\SetWindowTheme", "ptr", toolbarButton.Hwnd, "str", "DarkMode_Explorer", "ptr", 0)
    SetButtonIcon(toolbarButton, buttonConfig.icon)
    toolbarButton.Enabled := IsButtonAvailable(buttonConfig, explorerContext)
    toolbarButton.OnEvent("Click", RunButtonAction.Bind(buttonConfig, explorerContext))
    buttonCount += 1
  }
  if !buttonCount
    return

  toolbar.OnEvent("Escape", (*) => CloseToolbar())
  activeToolbar := toolbar

  ; Measure while hidden, then keep the toolbar inside the selected work area.
  toolbar.Show("Hide AutoSize")
  WinGetPos(, , &toolbarWidth, &toolbarHeight, toolbar)
  if useConfiguredPosition {
    toolbarX := Max(workArea.left, Min(workArea.left + configuredX, workArea.right - toolbarWidth))
    toolbarY := Max(workArea.top, Min(workArea.top + configuredY, workArea.bottom - toolbarHeight))
  } else {
    MouseGetPos(&mouseX, &mouseY)
    workArea := GetWorkAreaAt(mouseX, mouseY)
    toolbarX := Max(workArea.left, Min(mouseX, workArea.right - toolbarWidth))
    toolbarY := Max(workArea.top, Min(mouseY + 12, workArea.bottom - toolbarHeight))
  }
  toolbar.Show(Join(" ", , ["NoActivate", "x" toolbarX, "y" toolbarY]))
}

/**
 * Closes the toolbar after focus leaves both Explorer and the toolbar.
 * 
 * @param {Integer} hWnd - Window handle that lost the active state.
 * @param {Object} eventObj - WinEvent hook that detected the state change.
 * @param {Integer} dwmsEventTime - Event time in milliseconds.
 * @example
 * ```ahk
 * WinEvent.NotActive(HandleCloseToolbar, "ahk_group WhenToShow")
 * ```
 */
HandleCloseToolbar(hWnd, eventObj, dwmsEventTime) {
  if (WinActive("ahk_group WhenToShow"))
    return
  CloseToolbar()
}

/**
 * Destroys the current toolbar, if one is open.
 * 
 * @example
 * ```ahk
 * CloseToolbar()
 * ```
 */
CloseToolbar() {
  global activeToolbar
  toolbarToDestroy := activeToolbar
  if !IsObject(toolbarToDestroy)
    return
  activeToolbar := 0
  toolbarToDestroy.Destroy()
}

/**
 * Returns the usable area of the monitor containing a screen point.
 * 
 * @param {Integer} pointX - Screen X coordinate.
 * @param {Integer} pointY - Screen Y coordinate.
 * @returns {Object} `{left, top, right, bottom}`.
 */
GetWorkAreaAt(pointX, pointY) {
  loop MonitorGetCount() {
    MonitorGetWorkArea(A_Index, &left, &top, &right, &bottom)
    if pointX >= left && pointX < right && pointY >= top && pointY < bottom
      return { left: left, top: top, right: right, bottom: bottom }
  }
  MonitorGetWorkArea(, &left, &top, &right, &bottom)
  return { left: left, top: top, right: right, bottom: bottom }
}

/**
 * Places a small icon beside a button's caption.
 * 
 * @param {Gui.Button} toolbarButton - Target button.
 * @param {String} iconSpec - `"file"` or `"file,iconNumber"`; empty for none.
 */
SetButtonIcon(toolbarButton, iconSpec) {
  if iconSpec = ""
    return
  iconParts := StrSplit(iconSpec, ",", " ")
  iconNumber := iconParts.Length > 1 ? iconParts[2] : 1
  try {
    iconHandle := LoadPicture(iconParts[1], "w16 h16 Icon" iconNumber, &imageType)
    if iconHandle && imageType = 1
      SendMessage(0x00F7, 1, iconHandle, toolbarButton)  ; BM_SETIMAGE
  }
}

/** Opts this process into dark native menus (undocumented uxtheme exports). */
EnableDarkMenus() {
  try {
    themeModule := DllCall("GetModuleHandle", "str", "uxtheme", "ptr")
    setPreferredAppMode := DllCall("GetProcAddress", "ptr", themeModule, "ptr", 135, "ptr")
    flushMenuThemes := DllCall("GetProcAddress", "ptr", themeModule, "ptr", 136, "ptr")
    DllCall(setPreferredAppMode, "int", 2)
    DllCall(flushMenuThemes)
  }
}

; ────────────────────────────── Configuration ───────────────────────────────

/**
 * Reads one `[Button.*]` section.
 * 
 * @param {String} sectionName - INI section name.
 * @returns {Object} `{label, icon, builtin, target, arguments, workingDir, hidden, forEach}`.
 */
ReadButtonConfig(sectionName) {
  readValue := (keyName, fallback := "") => IniRead(CONFIG_FILE_PATH, sectionName, keyName, fallback)
  return {
    label: readValue("Label", sectionName),
    icon: readValue("Icon"),
    builtin: readValue("Builtin"),
    target: readValue("Run"),
    arguments: readValue("Arguments"),
    workingDir: readValue("WorkingDir"),
    hidden: readValue("Hidden", "0") = "1",
    forEach: readValue("ForEach", "0") = "1"
  }
}

/**
 * Decides whether a button can act on the current context.
 * 
 * @param {Object} buttonConfig - From `ReadButtonConfig`.
 * @param {Object} explorerContext - From `GetExplorerContext`.
 * @returns {Boolean} `false` if a required path or selection is missing.
 */
IsButtonAvailable(buttonConfig, explorerContext) {
  hasSelection := explorerContext.selectedPaths.Length > 0
  hasFolder := explorerContext.folderPath != ""
  switch buttonConfig.builtin {
    case "CopyPath", "Properties": return hasSelection || hasFolder
    case "CopyName": return hasSelection
    case "NewFile", "NewFolder": return hasFolder
  }
  commandTemplate := buttonConfig.target " " buttonConfig.arguments " " buttonConfig.workingDir
  if (InStr(commandTemplate, "%f%") || InStr(commandTemplate, "%files%")) && !hasSelection
    return false
  return !InStr(commandTemplate, "%c%") || hasFolder
}

/** Writes a starter configuration (UTF-16 so `IniRead` handles Unicode). */
CreateDefaultConfig() {
  defaultConfig := "
    (
; Hotkey uses AutoHotkey syntax: ^ Ctrl, + Shift, ! Alt, # Win
; Placeholders: %c% current folder, %f% first selected item,
;   %files% all selected items (each quoted), %ahk% AutoHotkey exe,
;   %scripts% folder containing Explobar.ahk
; Put quotes around %c%, %f%, %ahk% and %scripts% yourself.
; ForEach=1 runs the command once per selected item.

[Settings]
Hotkey=^+Space
ShowWithoutSelection=1
ButtonsPerRow=6
; Optional fixed position: set both keys; coordinates are offsets from the monitor work area.
; ShowInMonitor=2
; ShowAtCoords=625,97

[Button.Terminal]
Label=Terminal
Icon=cmd.exe
Run=wt.exe
Arguments=-d "%c%"

[Button.Notepad]
Label=Notepad
Icon=notepad.exe
Run=notepad.exe
Arguments="%f%"
ForEach=1

[Button.VSCode]
Label=VS Code
Run=code.cmd
Arguments="%c%"
Hidden=1

[Button.CopyPath]
Label=Copy path
Builtin=CopyPath

[Button.CopyName]
Label=Copy name
Builtin=CopyName

[Button.NewFile]
Label=New file
Builtin=NewFile

[Button.NewFolder]
Label=New folder
Builtin=NewFolder

[Button.Recent]
Label=Recent ▾
Builtin=Recent

[Button.Windows]
Label=Windows ▾
Builtin=Windows

[Button.Properties]
Label=Properties
Builtin=Properties

[Button.Config]
Label=Config
Builtin=EditConfig
    )"
  FileAppend defaultConfig, CONFIG_FILE_PATH, "UTF-16"
}

; ───────────────────────────────── Actions ──────────────────────────────────

/**
 * Click handler: closes the toolbar, then runs the button's action.
 * 
 * @param {Object} buttonConfig - From `ReadButtonConfig`.
 * @param {Object} explorerContext - Snapshot taken when the toolbar opened.
 * @param {...Any} eventArgs - Click event arguments; unused.
 */
RunButtonAction(buttonConfig, explorerContext, eventArgs*) {
  CloseToolbar()
  try {
    switch buttonConfig.builtin {
      case "": RunCustomCommand(buttonConfig, explorerContext)
      case "CopyPath": CopySelection(explorerContext, false)
      case "CopyName": CopySelection(explorerContext, true)
      case "NewFile": CreateNewItem(explorerContext, false)
      case "NewFolder": CreateNewItem(explorerContext, true)
      case "Recent": ShowRecentMenu(explorerContext)
      case "Windows": ShowWindowsMenu()
      case "Properties": ShowProperties(explorerContext)
      case "EditConfig": Run('notepad.exe "' CONFIG_FILE_PATH '"')
      default: throw ValueError("Unknown Builtin: " buttonConfig.builtin)
    }
  } catch Error as actionError {
    MsgBox actionError.Message, "Explobar: " buttonConfig.label, "Iconx"
  }
}

/**
 * Makes a path safe to place inside double quotes (`C:\` would escape the quote).
 * 
 * @param {String} path - Filesystem path.
 * @returns {String} The path, with `.` appended if it ends in a backslash.
 */
ToQuotablePath(path) => SubStr(path, -1) = "\" ? path "." : path

/**
 * Substitutes placeholders in a command template.
 * 
 * @param {String} template - Text containing placeholders.
 * @param {Object} explorerContext - From `GetExplorerContext`.
 * @param {String} currentItemPath - Value used for `%f%`.
 * @returns {String} The expanded text.
 */
ExpandPlaceholders(template, explorerContext, currentItemPath) {
  quotedSelection := ""
  for selectedPath in explorerContext.selectedPaths
    quotedSelection .= '"' ToQuotablePath(selectedPath) '" '
  replacements := Map(
    "%ahk%", A_AhkPath,
    "%scripts%", A_ScriptDir,
    "%files%", RTrim(quotedSelection),
    "%c%", ToQuotablePath(explorerContext.folderPath),
    "%f%", ToQuotablePath(currentItemPath)
  )
  ; Single pass, so placeholder-like text inside a file name is never re-expanded.
  expandedText := "", searchStart := 1
  while foundPosition := RegExMatch(template, "i)%(ahk|scripts|files|c|f)%", &placeholderMatch, searchStart) {
    expandedText .= SubStr(template, searchStart, foundPosition - searchStart)
    . replacements[StrLower(placeholderMatch[0])]
    searchStart := foundPosition + placeholderMatch.Len
  }
  return expandedText SubStr(template, searchStart)
}

/**
 * Launches a user-defined command.
 * 
 * @param {Object} buttonConfig - From `ReadButtonConfig`.
 * @param {Object} explorerContext - From `GetExplorerContext`.
 */
RunCustomCommand(buttonConfig, explorerContext) {
  selectedPaths := explorerContext.selectedPaths
  firstPath := selectedPaths.Length ? selectedPaths[1] : ""
  itemPaths := buttonConfig.forEach && selectedPaths.Length ? selectedPaths : [firstPath]
  for itemPath in itemPaths {
    target := ExpandPlaceholders(buttonConfig.target, explorerContext, itemPath)
    arguments := ExpandPlaceholders(buttonConfig.arguments, explorerContext, itemPath)
    workingDir := ExpandPlaceholders(buttonConfig.workingDir, explorerContext, itemPath)
    if workingDir = ""
      workingDir := explorerContext.folderPath
    Run('"' target '" ' arguments, workingDir, buttonConfig.hidden ? "Hide" : "")
  }
}

/**
 * Copies selected paths (or the current folder) to the clipboard.
 * 
 * @param {Object} explorerContext - From `GetExplorerContext`.
 * @param {Boolean} namesOnly - Copy file names instead of full paths.
 */
CopySelection(explorerContext, namesOnly) {
  sourcePaths := explorerContext.selectedPaths.Length
    ? explorerContext.selectedPaths : [explorerContext.folderPath]
  clipboardText := ""
  for sourcePath in sourcePaths {
    if namesOnly
      SplitPath(sourcePath, &itemName)
    clipboardText .= (A_Index > 1 ? "`r`n" : "") (namesOnly ? itemName : sourcePath)
  }
  A_Clipboard := clipboardText
}

/**
 * Prompts for a name and creates an empty file or folder in the current folder.
 * 
 * @param {Object} explorerContext - From `GetExplorerContext`.
 * @param {Boolean} isFolder - `true` for a folder, `false` for a file.
 */
CreateNewItem(explorerContext, isFolder) {
  namePrompt := InputBox("Name:", isFolder ? "New folder" : "New file", "w320 h100")
  itemName := Trim(namePrompt.Value)
  if namePrompt.Result != "OK" || itemName = ""
    return
  if RegExMatch(itemName, '[\\/:*?"<>|]')
    throw ValueError("The name contains characters Windows does not allow.")
  newItemPath := RTrim(explorerContext.folderPath, "\") "\" itemName
  if FileExist(newItemPath)
    throw Error("An item with that name already exists.")
  if isFolder
    DirCreate(newItemPath)
  else
    FileAppend("", newItemPath)
}

/**
 * Opens the shell Properties dialog for the first selected item or the folder.
 * 
 * @param {Object} explorerContext - From `GetExplorerContext`.
 */
ShowProperties(explorerContext) {
  itemPath := explorerContext.selectedPaths.Length
    ? explorerContext.selectedPaths[1] : explorerContext.folderPath
  DllCall("shell32\SHObjectProperties", "ptr", 0, "uint", 2, "wstr", itemPath, "ptr", 0)
}

; ─────────────────────────── Recent folders/windows ─────────────────────────

/**
 * Shows a popup menu of recently visited folders.
 * 
 * @param {Object} explorerContext - Window to navigate.
 */
ShowRecentMenu(explorerContext) {
  recentMenu := Menu()
  for folderPath in recentFolderPaths
    recentMenu.Add(StrReplace(folderPath, "&", "&&"), NavigateTo.Bind(explorerContext, folderPath))
  if !recentFolderPaths.Length {
    recentMenu.Add("(nothing yet)", (*) => 0)
    recentMenu.Disable("(nothing yet)")
  }
  recentMenu.Show()
}

/**
 * Navigates the originating tab to a folder, or opens a new window if that fails.
 * 
 * @param {Object} explorerContext - From `GetExplorerContext`.
 * @param {String} folderPath - Destination folder.
 * @param {...Any} eventArgs - Menu event arguments; unused.
 */
NavigateTo(explorerContext, folderPath, eventArgs*) {
  try explorerContext.shellWindow.Navigate(folderPath)
  catch
    Run('explorer.exe "' folderPath '"')
}

/** Shows a popup menu for switching between open Explorer windows. */
ShowWindowsMenu() {
  windowsMenu := Menu()
  for explorerHwnd in WinGetList("ahk_class CabinetWClass")
    windowsMenu.Add(
      "&" A_Index "  " StrReplace(WinGetTitle(explorerHwnd), "&", "&&"),
      ActivateWindow.Bind(explorerHwnd))
  windowsMenu.Show()
}

/**
 * Brings a window to the foreground.
 * 
 * @param {Integer} windowHwnd - Window handle.
 * @param {...Any} eventArgs - Menu event arguments; unused.
 */
ActivateWindow(windowHwnd, eventArgs*) {
  try WinActivate(windowHwnd)
}

/**
 * Loads the persisted recent-folder list.
 * 
 * @returns {Array} Folder paths, newest first.
 */
LoadRecentFolders() {
  folderPaths := []
  if FileExist(RECENT_FOLDERS_FILE_PATH)
    for folderPath in StrSplit(FileRead(RECENT_FOLDERS_FILE_PATH, "UTF-8"), "`n", "`r")
      if folderPath != ""
        folderPaths.Push(folderPath)
  return folderPaths
}

/** Timer callback: records the folder shown in the active Explorer tab. */
TrackCurrentFolder() {
  static previousFolderPath := ""
  explorerHwnd := WinActive("ahk_class CabinetWClass")
  if !explorerHwnd
    return
  folderPath := ""
  try folderPath := GetActiveExplorerTab(explorerHwnd).Document.Folder.Self.Path
  if folderPath = previousFolderPath || !DirExist(folderPath)
    return
  previousFolderPath := folderPath

  for existingPath in recentFolderPaths
    if existingPath = folderPath {
      recentFolderPaths.RemoveAt(A_Index)
      break
    }
  recentFolderPaths.InsertAt(1, folderPath)
  if recentFolderPaths.Length > MAX_RECENT_FOLDERS
    recentFolderPaths.Pop()

  fileContents := ""
  for recentPath in recentFolderPaths
    fileContents .= recentPath "`n"
  try {
    recentFile := FileOpen(RECENT_FOLDERS_FILE_PATH, "w", "UTF-8")
    recentFile.Write(fileContents)
    recentFile.Close()
  }
}
