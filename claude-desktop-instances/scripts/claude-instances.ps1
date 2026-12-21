<#
.SYNOPSIS
  Create, label and manage side-by-side Claude Desktop instances on Windows.

.DESCRIPTION
  Each instance is the normal Claude Desktop app started with its own data
  folder (--user-data-dir), so it keeps its own sign-in, chats cache and
  desktop settings. This script keeps a small registry of instances and
  builds badged icons and shortcuts for them.

  Commands: detect | list | create | edit | remove | launch | help
  Works in Windows PowerShell 5.1 and PowerShell 7.

.EXAMPLE
  .\claude-instances.ps1 create -Id work -Label 'Work account' -Badge W -Color blue -Launch
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('detect', 'list', 'create', 'edit', 'remove', 'launch', 'help')]
    [string]$Command = 'help',

    [string]$Id,
    [string]$Label,
    [string]$ShortcutName,
    [string]$Badge,
    [string]$Color,
    [ValidateSet('auto', 'installer', 'store')]
    [string]$App = 'auto',
    [switch]$Default,
    [string]$DataDir,
    [ValidateSet('on', 'off', '')]
    [string]$Isolated = '',
    [string[]]$SeedCode = @(),
    [string]$CopyMcpFrom,
    [ValidateSet('on', 'off', '')]
    [string]$Desktop = '',
    [ValidateSet('on', 'off', '')]
    [string]$StartMenu = '',
    [string]$Notes,
    [switch]$Launch,
    [switch]$DeleteData,
    [switch]$Permanent,
    [switch]$Json,
    [string]$Root
)

$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------- constants
$INSTALLER_FAMILY = 'Claude_pzs8sxrjxfjjc'
$STORE_FAMILY = 'AnthropicPBC.Claude_fnn82j28hfe8t'
$EXIT_SANDBOXED = 20

$aliasRoot = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps'
$defaultDataDir = Join-Path $env:APPDATA 'Claude'
$desktopDir = [Environment]::GetFolderPath('Desktop')
$programsDir = [Environment]::GetFolderPath('Programs')

if ($Root) { $rootDir = $Root }
elseif ($env:CLAUDE_INSTANCES_ROOT) { $rootDir = $env:CLAUDE_INSTANCES_ROOT }
else { $rootDir = Join-Path $env:USERPROFILE '.claude-desktop-instances' }
$regFile = Join-Path $rootDir 'instances.json'
$iconDir = Join-Path $rootDir 'icons'
$launcherDir = Join-Path $rootDir 'launchers'
$profilesDir = Join-Path $rootDir 'profiles'
$codeConfigRoot = Join-Path $rootDir 'code-config'

$COLOR_NAMES = @{
    black = '#202020'; gray = '#6B7280'; grey = '#6B7280'; blue = '#2563EB'; green = '#16A34A'
    red = '#DC2626'; purple = '#7C3AED'; pink = '#DB2777'; teal = '#0D9488'; orange = '#EA580C'
    yellow = '#EAB308'; white = '#F5F5F5'
}

# ------------------------------------------------------------------ helpers
function Fail([string]$Message, [int]$Code = 1) {
    Write-Output ('ERROR: ' + $Message)
    exit $Code
}

function Get-NormPath([string]$Path) {
    if (-not $Path) { return '' }
    try { $full = [IO.Path]::GetFullPath($Path) } catch { $full = $Path }
    return $full.TrimEnd('\').ToLowerInvariant()
}

function ConvertTo-Hash($Object) {
    $h = [ordered]@{}
    foreach ($p in $Object.PSObject.Properties) { $h[$p.Name] = $p.Value }
    return $h
}

function Read-Registry {
    $list = New-Object System.Collections.ArrayList
    if (Test-Path -LiteralPath $regFile) {
        $raw = [IO.File]::ReadAllText($regFile)
        if ($raw.Trim()) {
            $data = $raw | ConvertFrom-Json
            foreach ($i in @($data.instances)) { if ($i) { [void]$list.Add((ConvertTo-Hash $i)) } }
        }
    }
    return , $list
}

function Write-Registry($List) {
    if (-not (Test-Path -LiteralPath $rootDir)) { New-Item -ItemType Directory -Force $rootDir | Out-Null }
    $doc = [ordered]@{ version = 1; instances = @($List) }
    $text = $doc | ConvertTo-Json -Depth 8
    [IO.File]::WriteAllText($regFile, $text, (New-Object System.Text.UTF8Encoding $false))
}

function Find-Instance($List, [string]$WantedId) {
    foreach ($i in $List) { if ($i.id -eq $WantedId) { return $i } }
    return $null
}

# Sessions started by the Claude desktop app can have their AppData writes
# silently redirected into the app's private package folder. Shortcuts written
# to the Start menu from such a session never show up for the user. Detect it
# by writing a probe file and looking for it in a package folder.
function Test-Sandboxed {
    $probe = 'claude-instances-probe-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.tmp'
    $probePath = Join-Path $env:APPDATA $probe
    try { [IO.File]::WriteAllText($probePath, 'probe') } catch { return $false }
    $redirected = $false
    try {
        $pkgRoot = Join-Path $env:LOCALAPPDATA 'Packages'
        if (Test-Path -LiteralPath $pkgRoot) {
            foreach ($d in (Get-ChildItem -LiteralPath $pkgRoot -Directory -ErrorAction SilentlyContinue)) {
                if (Test-Path -LiteralPath (Join-Path $d.FullName ('LocalCache\Roaming\' + $probe))) { $redirected = $true; break }
            }
        }
    }
    finally { Remove-Item -LiteralPath $probePath -Force -ErrorAction SilentlyContinue }
    return $redirected
}

function Assert-RealShell {
    if (Test-Sandboxed) {
        Write-Output 'SANDBOXED: this shell runs inside the Claude desktop app sandbox, so files it writes under AppData (the Start menu included) would be invisible to Windows.'
        Write-Output 'Nothing was changed. Run the same command in the user''s own terminal instead (the Terminal panel / run_in_terminal tool, or have the user paste it into PowerShell).'
        exit $EXIT_SANDBOXED
    }
}

function Get-ClaudeApps {
    $defs = @(
        @{ Kind = 'installer'; Family = $INSTALLER_FAMILY; Alias = 'claude-desktop.exe' },
        @{ Kind = 'store'; Family = $STORE_FAMILY; Alias = 'claude-desktop-msstore.exe' }
    )
    $repo = 'HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\Repository\Packages'
    $apps = @()
    foreach ($d in $defs) {
        $parts = $d.Family -split '_'
        $pattern = $parts[0] + '_*__' + $parts[1]
        $rootFolder = $null; $version = $null
        if (Test-Path $repo) {
            foreach ($k in (Get-ChildItem $repo -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -like $pattern })) {
                $p = (Get-ItemProperty $k.PSPath -ErrorAction SilentlyContinue).PackageRootFolder
                if ($p -and (Test-Path -LiteralPath $p)) {
                    $rootFolder = $p
                    if ($k.PSChildName -match '_(\d+(\.\d+)+)_') { $version = $Matches[1] }
                }
            }
        }
        $aliasPath = Join-Path $aliasRoot $d.Alias
        $apps += [ordered]@{
            kind      = $d.Kind
            installed = [bool](Test-Path -LiteralPath $aliasPath)
            alias     = $d.Alias
            aliasPath = $aliasPath
            version   = $version
            folder    = $rootFolder
        }
    }
    return $apps
}

function Get-RunningInstances {
    $found = @()
    $procs = Get-CimInstance Win32_Process -Filter "Name='Claude.exe'" -ErrorAction SilentlyContinue
    foreach ($p in $procs) {
        if (-not $p.ExecutablePath -or $p.ExecutablePath -notlike '*\WindowsApps\*') { continue }
        if ($p.CommandLine -match '--type=') { continue }
        $dir = $null
        if ($p.CommandLine -match '--user-data-dir=(?:"([^"]+)"|(\S+))') {
            if ($Matches[1]) { $dir = $Matches[1] } else { $dir = $Matches[2] }
        }
        $kind = 'installer'
        if ($p.ExecutablePath -like '*AnthropicPBC.Claude_*') { $kind = 'store' }
        $found += [ordered]@{ pid = [int]$p.ProcessId; app = $kind; dataDir = $dir }
    }
    return $found
}

function Get-RunningPid($Instance, $Running) {
    foreach ($r in $Running) {
        if ($Instance.isDefault) { if (-not $r.dataDir) { return $r.pid } }
        elseif ($r.dataDir -and ((Get-NormPath $r.dataDir) -eq (Get-NormPath $Instance.dataDir))) { return $r.pid }
    }
    return $null
}

function Resolve-Color([string]$Value) {
    if (-not $Value) { return $null }
    $v = $Value.Trim()
    if ($COLOR_NAMES.ContainsKey($v.ToLowerInvariant())) { return $COLOR_NAMES[$v.ToLowerInvariant()] }
    if ($v -match '^#?([0-9A-Fa-f]{6})$') { return ('#' + $Matches[1].ToUpperInvariant()) }
    Fail ("Unknown color '" + $Value + "'. Use a name (" + (($COLOR_NAMES.Keys | Sort-Object) -join ', ') + ') or a hex value like #2563EB.')
}

function Get-SafeFileName([string]$Name) {
    $invalid = [IO.Path]::GetInvalidFileNameChars()
    $clean = -join ($Name.ToCharArray() | Where-Object { $invalid -notcontains $_ })
    return $clean.Trim().TrimEnd('.')
}

function Get-LnkPaths($Instance) {
    $n = (Get-SafeFileName $Instance.shortcutName) + '.lnk'
    return @{ desktop = (Join-Path $desktopDir $n); startMenu = (Join-Path $programsDir $n) }
}

# ------------------------------------------------------------------- icons
function New-BadgeIcon($Instance) {
    Add-Type -AssemblyName System.Drawing
    if (-not (Test-Path -LiteralPath $iconDir)) { New-Item -ItemType Directory -Force $iconDir | Out-Null }

    $basePng = $null
    foreach ($a in (Get-ClaudeApps)) {
        if ($a.folder) {
            $candidate = Join-Path $a.folder 'assets\Square44x44Logo.targetsize-256.png'
            if (Test-Path -LiteralPath $candidate) { $basePng = $candidate; break }
        }
    }
    $base = $null
    if ($basePng) { try { $base = [System.Drawing.Image]::FromFile($basePng) } catch { $base = $null } }

    $badgeColor = [System.Drawing.ColorTranslator]::FromHtml($Instance.color)
    $lum = (0.299 * $badgeColor.R + 0.587 * $badgeColor.G + 0.114 * $badgeColor.B) / 255
    if ($lum -gt 0.62) { $textColor = [System.Drawing.Color]::FromArgb(255, 32, 32, 32) } else { $textColor = [System.Drawing.Color]::White }
    $text = [string]$Instance.badge
    if ($text.Length -ge 2) { $fontScale = 0.46 } else { $fontScale = 0.62 }

    $sizes = 256, 64, 48, 32, 24, 16
    $pngs = @()
    foreach ($s in $sizes) {
        $bmp = New-Object System.Drawing.Bitmap $s, $s, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.SmoothingMode = 'AntiAlias'
        $g.InterpolationMode = 'HighQualityBicubic'
        $g.PixelOffsetMode = 'HighQuality'
        $g.TextRenderingHint = 'AntiAlias'
        $g.Clear([System.Drawing.Color]::Transparent)
        if ($base) { $g.DrawImage($base, 0, 0, $s, $s) }
        else {
            # No Claude logo found: plain rounded tile so the badge still has a backdrop.
            $tile = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 217, 119, 87))
            $g.FillEllipse($tile, 0, 0, $s - 1, $s - 1)
            $tile.Dispose()
        }
        if ($text) {
            $d = [float]($s * 0.58)
            $x = [float]($s - $d); $y = [float]($s - $d)
            $ring = [float][Math]::Max(1, $s * 0.035)
            $white = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::White)
            $fill = New-Object System.Drawing.SolidBrush $badgeColor
            $ink = New-Object System.Drawing.SolidBrush $textColor
            $g.FillEllipse($white, $x, $y, $d, $d)
            $g.FillEllipse($fill, $x + $ring, $y + $ring, $d - 2 * $ring, $d - 2 * $ring)
            $font = New-Object System.Drawing.Font 'Segoe UI', ([float]($d * $fontScale)), ([System.Drawing.FontStyle]::Bold), ([System.Drawing.GraphicsUnit]::Pixel)
            $fmt = New-Object System.Drawing.StringFormat
            $fmt.Alignment = 'Center'; $fmt.LineAlignment = 'Center'
            $rect = New-Object System.Drawing.RectangleF $x, ($y + $d * 0.02), $d, $d
            $g.DrawString($text, $font, $ink, $rect, $fmt)
            $font.Dispose(); $white.Dispose(); $fill.Dispose(); $ink.Dispose()
        }
        $g.Dispose()
        $ms = New-Object System.IO.MemoryStream
        $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
        $pngs += , $ms.ToArray()
        $bmp.Dispose()
    }
    if ($base) { $base.Dispose() }

    # ICO container with PNG-encoded entries.
    $out = New-Object System.IO.MemoryStream
    $w = New-Object System.IO.BinaryWriter $out
    $w.Write([uint16]0); $w.Write([uint16]1); $w.Write([uint16]$sizes.Count)
    $offset = 6 + 16 * $sizes.Count
    for ($i = 0; $i -lt $sizes.Count; $i++) {
        $s = $sizes[$i]
        if ($s -ge 256) { $dim = 0 } else { $dim = $s }
        $w.Write([byte]$dim); $w.Write([byte]$dim); $w.Write([byte]0); $w.Write([byte]0)
        $w.Write([uint16]1); $w.Write([uint16]32)
        $w.Write([uint32]$pngs[$i].Length); $w.Write([uint32]$offset)
        $offset += $pngs[$i].Length
    }
    foreach ($p in $pngs) { $w.Write($p) }
    $w.Flush()

    # A fresh file name per change: Windows caches icons by path, so reusing
    # the old name would keep showing the old badge.
    Get-ChildItem -LiteralPath $iconDir -Filter ($Instance.id + '__*.ico') -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    $icoPath = Join-Path $iconDir ($Instance.id + '__' + (Get-Date).ToString('yyyyMMddHHmmss') + '.ico')
    [IO.File]::WriteAllBytes($icoPath, $out.ToArray())
    return $icoPath
}

# --------------------------------------------------------- launch + shortcuts
function Get-LaunchSpec($Instance) {
    $aliasPath = Join-Path $aliasRoot $Instance.alias
    $appArgs = ''
    if ($Instance.dataDir) { $appArgs = '--user-data-dir="' + $Instance.dataDir + '"' }
    if ($Instance.codeConfigDir) {
        $launcher = Join-Path $launcherDir ($Instance.id + '.cmd')
        return @{
            target = (Join-Path $env:SystemRoot 'System32\cmd.exe'); args = ('/c ""' + $launcher + '""'); window = 7
            launcher = $launcher; aliasPath = $aliasPath; appArgs = $appArgs
        }
    }
    return @{ target = $aliasPath; args = $appArgs; window = 1; launcher = $null; aliasPath = $aliasPath; appArgs = $appArgs }
}

function Sync-Shortcuts($Instance) {
    $spec = Get-LaunchSpec $Instance
    $staleLauncher = Join-Path $launcherDir ($Instance.id + '.cmd')
    if ($spec.launcher) {
        if (-not (Test-Path -LiteralPath $launcherDir)) { New-Item -ItemType Directory -Force $launcherDir | Out-Null }
        # The launcher exists only to hand the instance its own Claude Code
        # config folder; a shortcut cannot set an environment variable itself.
        $lines = @(
            '@echo off',
            'chcp 65001 >nul',
            ('set "CLAUDE_CONFIG_DIR=' + $Instance.codeConfigDir.Replace('%', '%%') + '"'),
            ('start "" "' + $spec.aliasPath.Replace('%', '%%') + '" ' + $spec.appArgs.Replace('%', '%%'))
        )
        [IO.File]::WriteAllText($spec.launcher, (($lines -join "`r`n") + "`r`n"), (New-Object System.Text.UTF8Encoding $false))
    }
    elseif (Test-Path -LiteralPath $staleLauncher) { Remove-Item -LiteralPath $staleLauncher -Force }

    $paths = Get-LnkPaths $Instance
    $shell = New-Object -ComObject WScript.Shell
    foreach ($where in @('desktop', 'startMenu')) {
        $p = $paths[$where]
        if ($Instance[$where]) {
            $lnk = $shell.CreateShortcut($p)
            $lnk.TargetPath = $spec.target
            $lnk.Arguments = $spec.args
            $lnk.IconLocation = $Instance.icon + ',0'
            $lnk.Description = 'Claude Desktop - ' + $Instance.label
            $lnk.WorkingDirectory = $env:USERPROFILE
            $lnk.WindowStyle = $spec.window
            $lnk.Save()
        }
        elseif (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force }
    }
}

function Remove-Shortcuts($Instance) {
    $paths = Get-LnkPaths $Instance
    foreach ($p in $paths.Values) { if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force } }
}

function Start-Instance($Instance) {
    $spec = Get-LaunchSpec $Instance
    if (-not (Test-Path -LiteralPath $spec.aliasPath)) { Fail ('Claude app command not found: ' + $spec.aliasPath) }
    if ($spec.launcher) { Start-Process -FilePath $spec.launcher -WindowStyle Hidden }
    elseif ($spec.appArgs) { Start-Process -FilePath $spec.aliasPath -ArgumentList $spec.appArgs }
    else { Start-Process -FilePath $spec.aliasPath }
}

# --------------------------------------------------------------- seeding
function Get-McpConfigPath([string]$Source, $List) {
    if ($Source -eq 'default') { return (Join-Path $defaultDataDir 'claude_desktop_config.json') }
    $src = Find-Instance $List $Source
    if (-not $src) { Fail ("-CopyMcpFrom: no instance with id '" + $Source + "' (use an id from 'list', or 'default').") }
    if ($src.isDefault) { return (Join-Path $defaultDataDir 'claude_desktop_config.json') }
    return (Join-Path $src.dataDir 'claude_desktop_config.json')
}

function Copy-McpServers([string]$SourceFile, [string]$TargetDir) {
    if (-not (Test-Path -LiteralPath $SourceFile)) { return 'source has no claude_desktop_config.json; nothing copied' }
    $src = [IO.File]::ReadAllText($SourceFile) | ConvertFrom-Json
    if (-not $src.mcpServers -or -not @($src.mcpServers.PSObject.Properties).Count) { return 'source has no local MCP servers; nothing copied' }
    if (-not (Test-Path -LiteralPath $TargetDir)) { New-Item -ItemType Directory -Force $TargetDir | Out-Null }
    $targetFile = Join-Path $TargetDir 'claude_desktop_config.json'
    if (Test-Path -LiteralPath $targetFile) { $dst = [IO.File]::ReadAllText($targetFile) | ConvertFrom-Json } else { $dst = New-Object psobject }
    if (-not $dst.mcpServers) { $dst | Add-Member -NotePropertyName mcpServers -NotePropertyValue (New-Object psobject) -Force }
    $added = @()
    foreach ($p in $src.mcpServers.PSObject.Properties) {
        if (-not ($dst.mcpServers.PSObject.Properties.Name -contains $p.Name)) {
            $dst.mcpServers | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value
            $added += $p.Name
        }
    }
    [IO.File]::WriteAllText($targetFile, ($dst | ConvertTo-Json -Depth 30), (New-Object System.Text.UTF8Encoding $false))
    if ($added.Count) { return ('copied local MCP servers: ' + ($added -join ', ')) }
    return 'all local MCP servers were already present'
}

function Copy-CodeSetup([string[]]$Items, [string]$TargetDir) {
    if ($env:CLAUDE_CONFIG_DIR) { $src = $env:CLAUDE_CONFIG_DIR } else { $src = Join-Path $env:USERPROFILE '.claude' }
    $map = @{ skills = 'skills'; settings = 'settings.json'; memory = 'CLAUDE.md' }
    $done = @()
    foreach ($item in $Items) {
        $key = $item.ToLowerInvariant()
        if (-not $map.ContainsKey($key)) { Fail ("-SeedCode: unknown item '" + $item + "'. Use any of: skills, settings, memory.") }
        $from = Join-Path $src $map[$key]
        if (Test-Path -LiteralPath $from) {
            Copy-Item -LiteralPath $from -Destination (Join-Path $TargetDir $map[$key]) -Recurse -Force
            $done += $key
        }
    }
    return $done
}

function Remove-Folder([string]$Path, [bool]$Forever) {
    if (-not (Test-Path -LiteralPath $Path)) { return 'already gone' }
    if ($Forever) { Remove-Item -LiteralPath $Path -Recurse -Force; return 'deleted permanently' }
    Add-Type -AssemblyName Microsoft.VisualBasic
    [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($Path, 'OnlyErrorDialogs', 'SendToRecycleBin')
    return 'moved to the Recycle Bin'
}

# A data folder is only ever deleted if it really looks like a Claude data
# folder and is not one of the shared locations every instance depends on.
function Test-SafeToDelete([string]$Path) {
    $n = Get-NormPath $Path
    $protected = @($defaultDataDir, (Join-Path $env:USERPROFILE '.claude'), $env:USERPROFILE, $env:APPDATA, $env:LOCALAPPDATA, $rootDir) | ForEach-Object { Get-NormPath $_ }
    if ($protected -contains $n) { return $false }
    if ($n.Length -lt 8 -or $n -match '^[a-z]:$') { return $false }
    if (-not (Test-Path -LiteralPath $Path)) { return $true }
    $entries = @(Get-ChildItem -LiteralPath $Path -Force -ErrorAction SilentlyContinue)
    if ($entries.Count -eq 0) { return $true }
    foreach ($marker in @('Local State', 'Preferences', 'claude_desktop_config.json', 'config.json')) {
        if (Test-Path -LiteralPath (Join-Path $Path $marker)) { return $true }
    }
    return $false
}

function Get-Status($List) {
    $running = @(Get-RunningInstances)
    $rows = @()
    foreach ($i in $List) {
        $paths = Get-LnkPaths $i
        $codeUsed = $null
        if ($i.codeConfigDir) { $codeUsed = [bool](@(Get-ChildItem -LiteralPath $i.codeConfigDir -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -in @('.claude.json', 'projects', 'sessions', 'plugins') }).Count) }
        if ($i.isDefault) { $dir = $defaultDataDir } else { $dir = $i.dataDir }
        $rows += [ordered]@{
            id = $i.id; label = $i.label; shortcutName = $i.shortcutName; badge = $i.badge; color = $i.color
            app = $i.app; isDefault = [bool]$i.isDefault; dataDir = $dir
            dataDirExists = [bool](Test-Path -LiteralPath $dir)
            runningPid = (Get-RunningPid $i $running)
            desktopShortcut = [bool](Test-Path -LiteralPath $paths.desktop)
            startMenuShortcut = [bool](Test-Path -LiteralPath $paths.startMenu)
            isolatedCodeConfig = $i.codeConfigDir; isolatedCodeConfigInUse = $codeUsed
            notes = $i.notes
        }
    }

    # Things that exist on the machine but are not in the registry yet.
    $unmanagedRunning = @()
    foreach ($r in $running) {
        $known = $false
        foreach ($i in $List) {
            if ($i.isDefault -and -not $r.dataDir) { $known = $true }
            elseif ($r.dataDir -and $i.dataDir -and ((Get-NormPath $r.dataDir) -eq (Get-NormPath $i.dataDir))) { $known = $true }
        }
        if (-not $known) { $unmanagedRunning += $r }
    }
    $managedLnks = @()
    foreach ($i in $List) { $lp = Get-LnkPaths $i; $managedLnks += (Get-NormPath $lp.desktop); $managedLnks += (Get-NormPath $lp.startMenu) }
    $unmanagedShortcuts = @()
    $shell = New-Object -ComObject WScript.Shell
    $candidates = @()
    $candidates += @(Get-ChildItem -LiteralPath $desktopDir -Filter '*.lnk' -ErrorAction SilentlyContinue)
    $candidates += @(Get-ChildItem -LiteralPath $programsDir -Filter '*.lnk' -Recurse -ErrorAction SilentlyContinue)
    foreach ($f in $candidates) {
        if ($managedLnks -contains (Get-NormPath $f.FullName)) { continue }
        try { $l = $shell.CreateShortcut($f.FullName) } catch { continue }
        if (($l.TargetPath -like '*\claude-desktop*.exe') -or ($l.Arguments -like '*claude-desktop*') -or ($l.Arguments -like '*--user-data-dir*')) {
            $unmanagedShortcuts += [ordered]@{ path = $f.FullName; target = $l.TargetPath; arguments = $l.Arguments }
        }
    }
    return [ordered]@{ instances = $rows; unmanagedRunning = $unmanagedRunning; unmanagedShortcuts = $unmanagedShortcuts }
}

function Show-Instance($Row) {
    if ($Row.runningPid) { $state = 'running' } else { $state = 'not running' }
    $where = @()
    if ($Row.desktopShortcut) { $where += 'Desktop' }
    if ($Row.startMenuShortcut) { $where += 'Start menu' }
    if (-not $where.Count) { $where = @('none') }
    Write-Output ('[' + $Row.id + '] ' + $Row.shortcutName)
    Write-Output ('    label: ' + $Row.label + ' | badge: ' + $Row.badge + ' ' + $Row.color + ' | app: ' + $Row.app + ' | ' + $state)
    if ($Row.isDefault) { Write-Output ('    data:  ' + $Row.dataDir + ' (the default Claude data folder)') }
    else { Write-Output ('    data:  ' + $Row.dataDir) }
    Write-Output ('    shortcuts: ' + ($where -join ', '))
    if ($Row.isolatedCodeConfig) {
        if ($Row.isolatedCodeConfigInUse) { $u = 'in use' } else { $u = 'not used yet - open a Code session there to confirm it takes effect' }
        Write-Output ('    own Code setup: ' + $Row.isolatedCodeConfig + ' (' + $u + ')')
    }
    if ($Row.notes) { Write-Output ('    notes: ' + $Row.notes) }
}

# ----------------------------------------------------------------- commands
switch ($Command) {

    'help' {
        Write-Output 'claude-instances.ps1 <command> [options]'
        Write-Output '  detect                     installed Claude apps, running instances, sandbox check'
        Write-Output '  list [-Json]               registered instances, plus unregistered shortcuts/instances found'
        Write-Output '  create -Id <slug> -Label <text> [-Default | -DataDir <path>] [-ShortcutName <text>]'
        Write-Output '         [-Badge <1-2 chars>] [-Color <name|#hex>] [-App auto|installer|store]'
        Write-Output '         [-Isolated on] [-SeedCode skills,settings,memory] [-CopyMcpFrom <id|default>]'
        Write-Output '         [-Desktop off] [-StartMenu off] [-Notes <text>] [-Launch]'
        Write-Output '  edit   -Id <slug> [-Label] [-ShortcutName] [-Badge] [-Color] [-Isolated on|off]'
        Write-Output '         [-Desktop on|off] [-StartMenu on|off] [-Notes]'
        Write-Output '  remove -Id <slug> [-DeleteData [-Permanent]]'
        Write-Output '  launch -Id <slug>'
        Write-Output ('Colors: ' + (($COLOR_NAMES.Keys | Sort-Object) -join ', ') + ', or #RRGGBB')
        Write-Output ('Registry: ' + $regFile)
    }

    'detect' {
        $info = [ordered]@{
            sandboxed = (Test-Sandboxed)
            registry  = $regFile
            apps      = @(Get-ClaudeApps)
            running   = @(Get-RunningInstances)
            legacyInstall = [bool](Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'AnthropicClaude'))
        }
        if ($Json) { $info | ConvertTo-Json -Depth 6; break }
        if ($info.sandboxed) { Write-Output 'Shell: SANDBOXED (inside the Claude desktop app). Read-only commands work here; run create/edit/remove in the user''s own terminal.' }
        else { Write-Output 'Shell: normal (changes made here are visible to Windows).' }
        foreach ($a in $info.apps) {
            if ($a.installed) { Write-Output ('App:   ' + $a.kind + ' copy installed, version ' + $a.version + ' (' + $a.alias + ')') }
            else { Write-Output ('App:   ' + $a.kind + ' copy not installed') }
        }
        if ($info.legacyInstall) { Write-Output 'App:   an old-style (non-MSIX) install also exists; this script does not manage it.' }
        if (-not $info.running.Count) { Write-Output 'Running: no Claude Desktop instance is open.' }
        foreach ($r in $info.running) {
            if ($r.dataDir) { Write-Output ('Running: pid ' + $r.pid + ' (' + $r.app + ' copy) data folder ' + $r.dataDir) }
            else { Write-Output ('Running: pid ' + $r.pid + ' (' + $r.app + ' copy) default data folder') }
        }
        Write-Output ('Registry: ' + $regFile)
    }

    'list' {
        $list = Read-Registry
        $status = Get-Status $list
        if ($Json) { $status | ConvertTo-Json -Depth 6; break }
        if (-not $status.instances.Count) { Write-Output 'No instances registered yet.' }
        foreach ($row in $status.instances) { Show-Instance $row }
        foreach ($r in $status.unmanagedRunning) {
            if ($r.dataDir) { Write-Output ('UNREGISTERED running instance: pid ' + $r.pid + ', ' + $r.app + ' copy, data folder ' + $r.dataDir) }
            else { Write-Output ('UNREGISTERED running instance: pid ' + $r.pid + ', ' + $r.app + ' copy, default data folder (register it with create -Default)') }
        }
        foreach ($s in $status.unmanagedShortcuts) { Write-Output ('UNREGISTERED shortcut: ' + $s.path + ' -> ' + $s.target + ' ' + $s.arguments) }
    }

    'create' {
        Assert-RealShell
        if (-not $Id) { Fail 'create needs -Id (a short slug such as work, personal, client-a).' }
        if ($Id -notmatch '^[a-z0-9][a-z0-9-]{0,30}$') { Fail '-Id must be lowercase letters, digits and dashes (max 31 characters).' }
        if (-not $Label) { Fail 'create needs -Label (what this instance is for, e.g. "Work account").' }
        if ($Default -and $DataDir) { Fail 'Use either -Default (label the normal Claude data folder) or -DataDir, not both.' }
        $list = Read-Registry
        if (Find-Instance $list $Id) { Fail ("An instance with id '" + $Id + "' already exists. Use edit, or pick another id.") }
        if ($Default) { foreach ($i in $list) { if ($i.isDefault) { Fail ("The default data folder is already registered as '" + $i.id + "'. Use edit to relabel it.") } } }

        $apps = @(Get-ClaudeApps)
        $installed = @($apps | Where-Object { $_.installed })
        if (-not $installed.Count) { Fail 'No supported Claude Desktop install found (expected the claude-desktop.exe or claude-desktop-msstore.exe app command).' }
        $kind = $App
        if ($kind -eq 'auto') {
            # The default instance keeps whichever copy the user normally opens;
            # extra instances prefer the Store copy when both are installed.
            if ($Default) { $prefer = @('installer', 'store') } else { $prefer = @('store', 'installer') }
            foreach ($k in $prefer) { if ($installed | Where-Object { $_.kind -eq $k }) { $kind = $k; break } }
        }
        $chosen = $installed | Where-Object { $_.kind -eq $kind } | Select-Object -First 1
        if (-not $chosen) { Fail ("The '" + $kind + "' copy of Claude Desktop is not installed.") }

        $dir = $null
        if (-not $Default) {
            if ($DataDir) { $dir = [IO.Path]::GetFullPath($DataDir) } else { $dir = Join-Path $profilesDir $Id }
            if ((Get-NormPath $dir) -eq (Get-NormPath $defaultDataDir)) { Fail 'That is the default Claude data folder. Use -Default to register it.' }
            if ((Get-NormPath $dir).StartsWith((Get-NormPath $env:APPDATA) + '\') -or (Get-NormPath $dir).StartsWith((Get-NormPath $env:LOCALAPPDATA) + '\')) {
                Fail 'Choose a data folder outside AppData. The packaged app treats AppData specially, which makes extra data folders there unreliable.'
            }
            foreach ($i in $list) { if ($i.dataDir -and ((Get-NormPath $i.dataDir) -eq (Get-NormPath $dir))) { Fail ("That data folder already belongs to instance '" + $i.id + "'.") } }
        }

        $hex = Resolve-Color $Color
        if (-not $hex) { $hex = $COLOR_NAMES['blue'] }
        if ($PSBoundParameters.ContainsKey('Badge')) { $badgeText = $Badge } else { $badgeText = $Label.Trim().Substring(0, 1).ToUpperInvariant() }
        if ($badgeText.Length -gt 2) { Fail '-Badge can be at most 2 characters (it has to fit in a small circle).' }
        if (-not $ShortcutName) { $ShortcutName = 'Claude - ' + $Label }
        foreach ($i in $list) { if ((Get-SafeFileName $i.shortcutName) -eq (Get-SafeFileName $ShortcutName)) { Fail ("Shortcut name '" + $ShortcutName + "' is already used by instance '" + $i.id + "'.") } }

        $inst = [ordered]@{
            id = $Id; label = $Label; shortcutName = $ShortcutName; badge = $badgeText; color = $hex
            app = $chosen.kind; alias = $chosen.alias; isDefault = [bool]$Default; dataDir = $dir
            codeConfigDir = $null; desktop = ($Desktop -ne 'off'); startMenu = ($StartMenu -ne 'off')
            icon = $null; notes = $Notes; created = (Get-Date).ToString('yyyy-MM-dd')
        }
        $messages = @()
        $reusing = ($dir -and (Test-Path -LiteralPath $dir) -and @(Get-ChildItem -LiteralPath $dir -Force -ErrorAction SilentlyContinue).Count)
        if ($Isolated -eq 'on') {
            $inst.codeConfigDir = Join-Path $codeConfigRoot $Id
            New-Item -ItemType Directory -Force $inst.codeConfigDir | Out-Null
            if ($SeedCode.Count) {
                $seeded = Copy-CodeSetup $SeedCode $inst.codeConfigDir
                if ($seeded.Count) { $messages += ('copied into its Code setup: ' + ($seeded -join ', ')) }
            }
        }
        elseif ($SeedCode.Count) { Fail '-SeedCode only applies together with -Isolated on (otherwise the instance already shares the normal Code setup).' }
        if ($CopyMcpFrom) {
            if ($Default) { Fail '-CopyMcpFrom does not apply to the default instance.' }
            $messages += (Copy-McpServers (Get-McpConfigPath $CopyMcpFrom $list) $dir)
        }

        $inst.icon = New-BadgeIcon $inst
        Sync-Shortcuts $inst
        [void]$list.Add($inst)
        Write-Registry $list

        Write-Output ('CREATED [' + $Id + '] ' + $ShortcutName)
        if ($Default) { Write-Output ('  data folder: ' + $defaultDataDir + ' (default, unchanged)') }
        elseif ($reusing) { Write-Output ('  data folder: ' + $dir + ' (already existed - its sign-in is kept)') }
        else { Write-Output ('  data folder: ' + $dir + ' (new - sign in on first start)') }
        Write-Output ('  app copy: ' + $chosen.kind + ' | badge: ' + $badgeText + ' ' + $hex)
        if ($inst.codeConfigDir) { Write-Output ('  own Code setup: ' + $inst.codeConfigDir) }
        foreach ($m in $messages) { Write-Output ('  ' + $m) }
        $paths = Get-LnkPaths $inst
        if ($inst.desktop) { Write-Output ('  shortcut: ' + $paths.desktop) }
        if ($inst.startMenu) { Write-Output ('  shortcut: ' + $paths.startMenu) }
        if ($Launch) { Start-Instance $inst; Write-Output '  started.' }
    }

    'edit' {
        Assert-RealShell
        if (-not $Id) { Fail 'edit needs -Id.' }
        $list = Read-Registry
        $inst = Find-Instance $list $Id
        if (-not $inst) { Fail ("No instance with id '" + $Id + "'. Run list to see the ids.") }
        $changes = @()
        $oldPaths = Get-LnkPaths $inst
        if ($PSBoundParameters.ContainsKey('Label')) { $inst.label = $Label; $changes += 'label' }
        if ($PSBoundParameters.ContainsKey('ShortcutName')) {
            foreach ($i in $list) { if ($i.id -ne $Id -and (Get-SafeFileName $i.shortcutName) -eq (Get-SafeFileName $ShortcutName)) { Fail ("Shortcut name '" + $ShortcutName + "' is already used by instance '" + $i.id + "'.") } }
            $inst.shortcutName = $ShortcutName; $changes += 'shortcut name'
        }
        if ($PSBoundParameters.ContainsKey('Badge')) {
            if ($Badge.Length -gt 2) { Fail '-Badge can be at most 2 characters.' }
            $inst.badge = $Badge; $changes += 'badge'
        }
        if ($PSBoundParameters.ContainsKey('Color')) { $inst.color = (Resolve-Color $Color); $changes += 'color' }
        if ($PSBoundParameters.ContainsKey('Notes')) { $inst.notes = $Notes; $changes += 'notes' }
        if ($Desktop) { $inst.desktop = ($Desktop -eq 'on'); $changes += 'desktop shortcut' }
        if ($StartMenu) { $inst.startMenu = ($StartMenu -eq 'on'); $changes += 'start menu shortcut' }
        if ($Isolated -eq 'on' -and -not $inst.codeConfigDir) {
            $inst.codeConfigDir = Join-Path $codeConfigRoot $Id
            New-Item -ItemType Directory -Force $inst.codeConfigDir | Out-Null
            if ($SeedCode.Count) { [void](Copy-CodeSetup $SeedCode $inst.codeConfigDir) }
            $changes += 'own Code setup on'
        }
        elseif ($Isolated -eq 'off' -and $inst.codeConfigDir) {
            # The folder is kept on disk; only the link to it is dropped.
            $inst.codeConfigDir = $null; $changes += 'own Code setup off (its folder was kept)'
        }
        if (-not $changes.Count) { Fail 'Nothing to change. Pass at least one of -Label, -ShortcutName, -Badge, -Color, -Isolated, -Desktop, -StartMenu, -Notes.' }

        foreach ($p in $oldPaths.Values) { if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force } }
        $inst.icon = New-BadgeIcon $inst
        Sync-Shortcuts $inst
        Write-Registry $list
        Write-Output ('UPDATED [' + $Id + '] ' + $inst.shortcutName + ' (' + ($changes -join ', ') + ')')
        if ($changes -match 'Code setup') { Write-Output '  Restart that instance from its shortcut for the Code setup change to apply.' }
    }

    'remove' {
        Assert-RealShell
        if (-not $Id) { Fail 'remove needs -Id.' }
        $list = Read-Registry
        $inst = Find-Instance $list $Id
        if (-not $inst) { Fail ("No instance with id '" + $Id + "'. Run list to see the ids.") }
        if ($DeleteData) {
            if ($inst.isDefault) { Fail 'The default Claude data folder is never deleted by this script. Remove without -DeleteData to drop only its label and shortcuts.' }
            $runningPid = Get-RunningPid $inst @(Get-RunningInstances)
            if ($runningPid) { Fail ('That instance is still open (pid ' + $runningPid + '). Quit it first (tray icon > Quit), then run remove again.') }
            if (-not (Test-SafeToDelete $inst.dataDir)) { Fail ('Refusing to delete ' + $inst.dataDir + ': it does not look like a Claude data folder. Delete it by hand if you are sure.') }
        }
        Remove-Shortcuts $inst
        $launcher = Join-Path $launcherDir ($inst.id + '.cmd')
        if (Test-Path -LiteralPath $launcher) { Remove-Item -LiteralPath $launcher -Force }
        Get-ChildItem -LiteralPath $iconDir -Filter ($inst.id + '__*.ico') -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
        $list.Remove($inst)
        Write-Registry $list
        Write-Output ('REMOVED [' + $Id + '] shortcuts, icon and registry entry.')
        if ($DeleteData) {
            Write-Output ('  data folder ' + $inst.dataDir + ': ' + (Remove-Folder $inst.dataDir ([bool]$Permanent)))
            if ($inst.codeConfigDir -and (Get-NormPath $inst.codeConfigDir).StartsWith((Get-NormPath $codeConfigRoot) + '\')) {
                Write-Output ('  Code setup folder ' + $inst.codeConfigDir + ': ' + (Remove-Folder $inst.codeConfigDir ([bool]$Permanent)))
            }
        }
        elseif (-not $inst.isDefault) { Write-Output ('  data folder kept: ' + $inst.dataDir + ' (sign-in and local data are still there)') }
    }

    'launch' {
        if (-not $Id) { Fail 'launch needs -Id.' }
        $list = Read-Registry
        $inst = Find-Instance $list $Id
        if (-not $inst) { Fail ("No instance with id '" + $Id + "'. Run list to see the ids.") }
        Start-Instance $inst
        Write-Output ('STARTED [' + $Id + '] ' + $inst.shortcutName)
    }
}
