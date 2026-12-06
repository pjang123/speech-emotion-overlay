@echo off
rem Emotion Overlay with the CPU build of PyTorch. Its environment lives outside this
rem folder (%LOCALAPPDATA%\emotion-overlay\cpu-venv), so a synced folder (OneDrive,
rem Dropbox) doesn't upload 1 GB of packages. Installs uv (the Python package manager)
rem first if it isn't there yet.
rem Extra arguments are passed on, e.g.  run-cpu.bat --self-test
cd /d "%~dp0"

where uv >nul 2>nul
if errorlevel 1 (
    echo uv isn't installed yet. Installing it from https://astral.sh/uv ...
    powershell -NoProfile -ExecutionPolicy ByPass -Command "irm https://astral.sh/uv/install.ps1 | iex"
    set "PATH=%USERPROFILE%\.local\bin;%PATH%"
)
where uv >nul 2>nul
if errorlevel 1 (
    echo Couldn't install uv. See https://docs.astral.sh/uv/getting-started/installation/
    pause
    exit /b 1
)

set "UV_PROJECT_ENVIRONMENT=%LOCALAPPDATA%\emotion-overlay\cpu-venv"
uv run python -m emotion_overlay %*
if errorlevel 1 pause
