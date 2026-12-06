# Removes Emotion Overlay installed by install.ps1. Paste into PowerShell:
#
#   irm https://raw.githubusercontent.com/pjang123/speech-emotion-overlay/main/uninstall.ps1 | iex
#
# It asks whether to keep your pictures and settings, and whether to delete the
# downloaded models. uv (the Python package manager) is left installed.
#
# Optional, set before running it (instead of being asked):
#   $env:EMOTION_OVERLAY_KEEP_DATA = "1" or "0"       keep pictures and settings (default 1)
#   $env:EMOTION_OVERLAY_REMOVE_MODELS = "1" or "0"   delete the downloaded models (default 0)

& {
    $ErrorActionPreference = "Stop"
    $Name = "Emotion Overlay"
    $Dir = Join-Path $env:LOCALAPPDATA "Programs\$Name"
    $Environments = Join-Path $env:LOCALAPPDATA "emotion-overlay"  # Python environments and cache
    # The Hugging Face model folders this app downloads (other programs may share the cache).
    $ModelPatterns = @("models--*whisper*", "models--*emotion-english-distilroberta*", "models--*wavlm-large*")
    $ModelExclude = "models--onnx-community--whisper-*"  # Live Subtitles' models

    function Ask([string]$Question, [string]$Override, [bool]$Default) {
        if ($Override -eq "1") { return $true }
        if ($Override -eq "0") { return $false }
        $hint = if ($Default) { "[Y/n]" } else { "[y/N]" }
        try { $answer = Read-Host "$Question $hint" } catch { return $Default }
        if (-not $answer) { return $Default }
        return $answer.Trim().ToLower().StartsWith("y")
    }

    function Get-HubCache {
        if ($env:HF_HUB_CACHE) { return $env:HF_HUB_CACHE }
        if ($env:HF_HOME) { return Join-Path $env:HF_HOME "hub" }
        return Join-Path $env:USERPROFILE ".cache\huggingface\hub"
    }

    try {
        $running = Get-CimInstance Win32_Process -Filter "Name like 'python%'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -match "emotion_overlay" }
        if ($running) {
            Write-Host "$Name is still running. Close its window first, then run this again." -ForegroundColor Yellow
            return
        }

        $keep = $false
        if ((Test-Path (Join-Path $Dir "config.yaml")) -or (Test-Path (Join-Path $Dir "data"))) {
            $keep = Ask "Keep your pictures and settings (so a later install finds them)?" "$env:EMOTION_OVERLAY_KEEP_DATA" $true
        }
        $hub = Get-HubCache
        $models = @()
        if (Test-Path $hub) {
            $models = @(Get-ChildItem $hub -Directory | Where-Object {
                $n = $_.Name
                ($ModelPatterns | Where-Object { $n -like $_ }) -and -not ($n -like $ModelExclude)
            })
        }
        $removeModels = $false
        if ($models) {
            $bytes = ($models | ForEach-Object { Get-ChildItem $_.FullName -Recurse -File -Force | Measure-Object Length -Sum } | Measure-Object Sum -Sum).Sum
            $removeModels = Ask ("Delete the downloaded models ({0:N1} GB)?" -f ($bytes / 1GB)) "$env:EMOTION_OVERLAY_REMOVE_MODELS" $false
        }

        foreach ($folder in @([Environment]::GetFolderPath("Programs"), [Environment]::GetFolderPath("Desktop"))) {
            if ($folder) { Remove-Item (Join-Path $folder "$Name.lnk") -Force -ErrorAction SilentlyContinue }
        }
        if (Test-Path $Dir) {
            if ($keep) {
                Get-ChildItem $Dir -Force | Where-Object { $_.Name -notin @("config.yaml", "data") } |
                    Remove-Item -Recurse -Force
            } else {
                Remove-Item $Dir -Recurse -Force
            }
        }
        if (Test-Path $Environments) { Remove-Item $Environments -Recurse -Force }
        if ($removeModels) { $models | Remove-Item -Recurse -Force }

        Write-Host ""
        Write-Host "$Name is uninstalled." -ForegroundColor Green
        if ($keep -and (Test-Path $Dir)) { Write-Host "Your pictures and settings are still in $Dir" }
        if ($models -and -not $removeModels) { Write-Host "The models are still in $hub" }
        Write-Host "uv is still installed; remove it with 'uv self uninstall' if nothing else uses it."
    } catch {
        Write-Host ""
        Write-Host "Uninstalling $Name failed: $($_.Exception.Message)" -ForegroundColor Red
    }
}
