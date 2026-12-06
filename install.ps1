# Installs or updates Emotion Overlay on Windows. Paste into PowerShell:
#
#   irm https://raw.githubusercontent.com/pjang123/speech-emotion-overlay/main/install.ps1 | iex
#
# It asks a few questions first (graphics card, shortcuts), then downloads the app into
# %LOCALAPPDATA%\Programs\Emotion Overlay and starts it. Run the same line again to update:
# your answers, pictures and settings (config.yaml and data\ in that folder) are kept.
#
# Optional, set before running it, to answer a question without being asked:
#   $env:EMOTION_OVERLAY_PROCESSOR = "cpu", "nvidia" or "amd"
#   $env:EMOTION_OVERLAY_DESKTOP = "1" or "0"     shortcut on the desktop
#   $env:EMOTION_OVERLAY_MENU = "1" or "0"        shortcut in the Start menu
#   $env:EMOTION_OVERLAY_NO_START = "1"           don't start the app at the end
#   $env:EMOTION_OVERLAY_ARCHIVE = <URL or .zip>  install from somewhere else

& {
    $ErrorActionPreference = "Stop"
    $ProgressPreference = "SilentlyContinue"  # Windows PowerShell downloads very slowly with it on
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    $Name = "Emotion Overlay"
    $Prefix = "EMOTION_OVERLAY"
    $Dir = Join-Path $env:LOCALAPPDATA "Programs\$Name"
    $Archive = [Environment]::GetEnvironmentVariable("${Prefix}_ARCHIVE")
    if (-not $Archive) { $Archive = "https://github.com/pjang123/speech-emotion-overlay/archive/refs/heads/main.zip" }
    $Launchers = @{ cpu = "run-cpu.bat"; nvidia = "run-gpu.bat"; amd = "run-amd.bat" }
    $ShortcutFolders = @{ desktop = [Environment]::GetFolderPath("Desktop"); menu = [Environment]::GetFolderPath("Programs") }

    function Ask([string]$Question, [bool]$Default) {
        $hint = if ($Default) { "[Y/n]" } else { "[y/N]" }
        try { $answer = Read-Host "$Question $hint" } catch { return $Default }  # no console to ask in
        if (-not $answer) { return $Default }
        return $answer.Trim().ToLower().StartsWith("y")
    }

    # An earlier answer, saved in the app folder so an update doesn't ask again.
    function Get-Saved([string]$Key) {
        $file = Join-Path $Dir ".$Key"
        if (Test-Path $file) { return (Get-Content $file -Raw).Trim() }
        return $null
    }

    function Save-Answer([string]$Key, [string]$Value) {
        Set-Content -Path (Join-Path $Dir ".$Key") -Value $Value -Encoding ASCII
    }

    function Choose-Processor {
        $wanted = "$([Environment]::GetEnvironmentVariable("${Prefix}_PROCESSOR"))".Trim().ToLower()
        if ($wanted) {
            if (-not $Launchers.ContainsKey($wanted)) { throw "${Prefix}_PROCESSOR must be cpu, nvidia or amd, not '$wanted'." }
            return $wanted
        }
        $previous = Get-Saved "processor"
        if ($previous -and $Launchers.ContainsKey($previous)) { return $previous }
        $cards = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
        $nvidia = $cards | Where-Object { $_ -match "NVIDIA" } | Select-Object -First 1
        $amd = $cards | Where-Object { $_ -match "Radeon.*RX\s*[79]\d{3}" } | Select-Object -First 1
        if ($nvidia) {
            Write-Host "Found a graphics card: $nvidia"
            Write-Host "Using it makes the app react faster and understand speech better, but downloads about 3 GB more."
            if (Ask "Use the graphics card?" $true) { return "nvidia" }
        } elseif ($amd) {
            Write-Host "Found a graphics card: $amd"
            Write-Host "AMD support hasn't been tested on a real AMD card yet, and downloads several GB more."
            if (Ask "Try the graphics card anyway?" $false) { return "amd" }
        }
        return "cpu"
    }

    function Choose-Shortcut([string]$Key, [string]$Question) {
        $wanted = [Environment]::GetEnvironmentVariable("${Prefix}_$($Key.ToUpper())")
        if ($wanted -eq "1") { return $true }
        if ($wanted -eq "0") { return $false }
        $previous = Get-Saved "$Key-shortcut"
        if ($previous) { return $previous -eq "yes" }
        return Ask $Question $true
    }

    function Install-Files {
        $temp = Join-Path ([IO.Path]::GetTempPath()) ("emotion-overlay-" + [Guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Path $temp | Out-Null
        try {
            $zip = Join-Path $temp "app.zip"
            if (Test-Path $Archive) {
                Copy-Item $Archive $zip
            } else {
                Write-Host "Downloading $Name..."
                Invoke-WebRequest -Uri $Archive -OutFile $zip -UseBasicParsing
            }
            Expand-Archive -Path $zip -DestinationPath (Join-Path $temp "x")
            $source = @(Get-ChildItem (Join-Path $temp "x") -Directory)[0].FullName  # GitHub's ZIP has one top folder
            $files = @(Get-ChildItem $source -Recurse -File -Force | ForEach-Object { $_.FullName.Substring($source.Length + 1) })

            New-Item -ItemType Directory -Force -Path $Dir | Out-Null
            # Remove files an older version installed that this one no longer has. Only files
            # listed by the installer are touched: config.yaml and data\ are never in the list.
            $manifest = Join-Path $Dir ".installed-files"
            if (Test-Path $manifest) {
                foreach ($old in Get-Content $manifest) {
                    if (-not $old -or $old.Contains("..") -or [IO.Path]::IsPathRooted($old)) { continue }
                    if ($files -notcontains $old) { Remove-Item (Join-Path $Dir $old) -Force -ErrorAction SilentlyContinue }
                }
            }
            Copy-Item -Path (Join-Path $source "*") -Destination $Dir -Recurse -Force
            Set-Content -Path $manifest -Value $files -Encoding UTF8
        } finally {
            Remove-Item $temp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    function Set-Shortcut([string]$Folder, [bool]$Wanted, [string]$Launcher) {
        if (-not $Folder) { return }
        $path = Join-Path $Folder "$Name.lnk"
        if (-not $Wanted) {
            Remove-Item $path -Force -ErrorAction SilentlyContinue
            return
        }
        $link = (New-Object -ComObject WScript.Shell).CreateShortcut($path)
        $link.TargetPath = Join-Path $Dir $Launcher
        $link.Arguments = "--open-browser"
        $link.WorkingDirectory = $Dir
        $link.Description = "Start $Name (close its window to quit)"
        $link.Save()
    }

    try {
        $updating = Test-Path (Join-Path $Dir ".installed-files")
        if ($updating) { Write-Host "Updating $Name in $Dir" } else { Write-Host "$Name will be installed in $Dir" }
        Write-Host ""
        $processor = Choose-Processor
        $desktop = Choose-Shortcut "desktop" "Add a shortcut to the desktop?"
        $menu = Choose-Shortcut "menu" "Add it to the Start menu?"
        Write-Host ""

        Install-Files
        Save-Answer "processor" $processor
        Save-Answer "desktop-shortcut" $(if ($desktop) { "yes" } else { "no" })
        Save-Answer "menu-shortcut" $(if ($menu) { "yes" } else { "no" })
        $launcher = $Launchers[$processor]
        Set-Shortcut $ShortcutFolders.desktop $desktop $launcher
        Set-Shortcut $ShortcutFolders.menu $menu $launcher

        Write-Host ""
        if ($updating) { Write-Host "$Name is updated." -ForegroundColor Green }
        else { Write-Host "$Name is installed." -ForegroundColor Green }
        Write-Host "  Folder:    $Dir"
        Write-Host "  Runs on:   $processor"
        $places = @()
        if ($desktop) { $places += "on the desktop" }
        if ($menu) { $places += "in the Start menu" }
        if ($places) { Write-Host "  Start it:  the '$Name' shortcut $($places -join ' or ')" }
        else { Write-Host "  Start it:  double-click $launcher in the folder above" }
        Write-Host "  To change these answers, see the README (Installation)."
        if ([Environment]::GetEnvironmentVariable("${Prefix}_NO_START") -eq "1") { return }
        Write-Host ""
        Write-Host "Starting it in a new window. The first start takes several minutes (it downloads"
        Write-Host "about 2 GB once); then the setup page opens in your browser. Keep that window open"
        Write-Host "while you use the app: closing it quits the app."
        Start-Process -FilePath (Join-Path $Dir $launcher) -ArgumentList "--open-browser" -WorkingDirectory $Dir
    } catch {
        Write-Host ""
        Write-Host "Installing $Name failed: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host "Check your internet connection and try again. Other ways to install are in the README."
    }
}
