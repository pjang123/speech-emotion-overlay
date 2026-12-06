#!/bin/sh
# Installs or updates Emotion Overlay on a Mac (Apple Silicon) or Linux. Paste into a terminal:
#
#   curl -LsSf https://raw.githubusercontent.com/pjang123/speech-emotion-overlay/main/install.sh | sh
#
# It downloads the app into ~/.local/share/emotion-overlay, adds an `emotion-overlay`
# command (and a menu entry on Linux, "Emotion Overlay" in ~/Applications on a Mac), and
# starts it. Run the same line again to update: your pictures and settings (config.yaml
# and data/ in that folder) are kept.
#
# Optional, set before running it (e.g. `curl ... | EMOTION_OVERLAY_PROCESSOR=cpu sh`):
#   EMOTION_OVERLAY_PROCESSOR=cpu|nvidia|amd   Linux: use this instead of asking
#   EMOTION_OVERLAY_NO_START=1                 don't start the app at the end
#   EMOTION_OVERLAY_ARCHIVE=<URL or .tar.gz>   install from somewhere else

set -eu

NAME="Emotion Overlay"
COMMAND=emotion-overlay
DIR="${XDG_DATA_HOME:-$HOME/.local/share}/emotion-overlay"
BIN="$HOME/.local/bin"
ARCHIVE="${EMOTION_OVERLAY_ARCHIVE:-https://github.com/pjang123/speech-emotion-overlay/archive/refs/heads/main.tar.gz}"

say() { printf '%s\n' "$*"; }
fail() { printf '\n%s\n' "$*" >&2; exit 1; }

# Questions go to the terminal: this script's own input is the download.
ask() {  # ask "question" y|n -> exit status 0 for yes
    if [ "$2" = y ]; then hint="[Y/n]"; else hint="[y/N]"; fi
    if (: </dev/tty) 2>/dev/null; then
        printf '%s %s ' "$1" "$hint" >/dev/tty
        read -r answer </dev/tty || answer=""
    else
        answer=""
    fi
    case "${answer:-$2}" in [yY]*) return 0 ;; *) return 1 ;; esac
}

download() {  # download URL FILE
    if command -v curl >/dev/null 2>&1; then
        curl -fLsS "$1" -o "$2"
    elif command -v wget >/dev/null 2>&1; then
        wget -q "$1" -O "$2"
    else
        fail "Please install curl, then run this again."
    fi
}

check_system() {
    case "$(uname -s)" in
    Darwin)
        OS=mac
        [ "$(sysctl -in hw.optional.arm64 2>/dev/null)" = 1 ] ||
            fail "$NAME needs a Mac with Apple Silicon (M1 or newer). Intel Macs can't run it: PyTorch no longer makes builds for them."
        major="$(sw_vers -productVersion | cut -d. -f1)"
        [ "$major" -ge 14 ] 2>/dev/null || fail "$NAME needs macOS 14 (Sonoma) or newer."
        ;;
    Linux)
        OS=linux
        [ "$(uname -m)" = x86_64 ] || fail "$NAME runs on 64-bit Intel/AMD PCs (x86-64) only."
        has_portaudio || fail "$(portaudio_help)"
        ;;
    *) fail "This installer is for macOS and Linux. On Windows, see the README." ;;
    esac
}

has_portaudio() {
    for ldconfig in ldconfig /sbin/ldconfig /usr/sbin/ldconfig; do
        if command -v "$ldconfig" >/dev/null 2>&1; then
            "$ldconfig" -p 2>/dev/null | grep -q 'libportaudio\.so\.2' && return 0
        fi
    done
    for lib in /usr/lib/libportaudio.so.2 /usr/lib64/libportaudio.so.2 /usr/lib/*/libportaudio.so.2; do
        [ -e "$lib" ] && return 0
    done
    return 1
}

portaudio_help() {
    if command -v apt-get >/dev/null 2>&1; then cmd="sudo apt install libportaudio2"
    elif command -v dnf >/dev/null 2>&1; then cmd="sudo dnf install portaudio"
    elif command -v pacman >/dev/null 2>&1; then cmd="sudo pacman -S portaudio"
    elif command -v zypper >/dev/null 2>&1; then cmd="sudo zypper install libportaudio2"
    else cmd="(install PortAudio with your package manager)"; fi
    printf '%s\n\n    %s\n\n%s' \
        "$NAME needs PortAudio to use the microphone. Install it with:" "$cmd" \
        "then run the install line again."
}

choose_processor() {  # Linux only: which PyTorch build (--extra) to use
    wanted="$(printf '%s' "${EMOTION_OVERLAY_PROCESSOR:-}" | tr 'A-Z' 'a-z')"
    if [ -z "$wanted" ] && [ -f "$DIR/.processor" ]; then wanted="$(cat "$DIR/.processor")"; fi
    case "$wanted" in
    cpu | nvidia | amd) PROCESSOR="$wanted"; return ;;
    "") ;;
    *) fail "EMOTION_OVERLAY_PROCESSOR must be cpu, nvidia or amd, not '$wanted'." ;;
    esac
    PROCESSOR=cpu
    if command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi -L >/dev/null 2>&1; then
        say "Found an NVIDIA graphics card: $(nvidia-smi -L | head -n 1)"
        say "Using it makes the app react faster and understand speech better, but downloads about 3 GB more."
        if ask "Use the graphics card?" y; then PROCESSOR=nvidia; fi
    elif [ -e /dev/kfd ]; then
        say "Found an AMD graphics card (ROCm). AMD support is untested and downloads several GB more."
        if ask "Try the graphics card anyway?" n; then PROCESSOR=amd; fi
    fi
}

install_uv() {
    PATH="$BIN:$HOME/.cargo/bin:$PATH"
    export PATH
    if ! command -v uv >/dev/null 2>&1; then
        say "Installing uv (it installs Python and the app's packages)..."
        download https://astral.sh/uv/install.sh "$TMP/uv-install.sh"
        sh "$TMP/uv-install.sh" </dev/null || fail "Couldn't install uv. See https://docs.astral.sh/uv/getting-started/installation/"
    fi
    command -v uv >/dev/null 2>&1 || fail "uv was installed but can't be found. Open a new terminal and run this again."
}

install_files() {
    say "Downloading $NAME..."
    if [ -f "$ARCHIVE" ]; then cp "$ARCHIVE" "$TMP/app.tar.gz"; else download "$ARCHIVE" "$TMP/app.tar.gz"; fi
    mkdir -p "$TMP/x"
    tar -xzf "$TMP/app.tar.gz" -C "$TMP/x"
    set -- "$TMP"/x/*/  # GitHub's archive has one top folder
    src="${1%/}"
    (cd "$src" && find . -type f | sed 's|^\./||' | sort) >"$TMP/new-files"

    mkdir -p "$DIR"
    # Remove files an older version installed that this one no longer has. Only files listed
    # by the installer are touched: config.yaml and data/ are never in the list.
    if [ -f "$DIR/.installed-files" ]; then
        sort "$DIR/.installed-files" | comm -23 - "$TMP/new-files" | while IFS= read -r old; do
            case "$old" in "" | /* | *..*) continue ;; esac
            rm -f "$DIR/$old"
        done
    fi
    cp -R "$src"/. "$DIR"/
    cp "$TMP/new-files" "$DIR/.installed-files"
}

quote() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }

add_command() {
    mkdir -p "$BIN"
    if [ "$OS" = mac ]; then
        run="exec /bin/bash $(quote "$DIR/run-mac.command") --open-browser \"\$@\""
    else
        case "$PROCESSOR" in nvidia) extra=gpu ;; *) extra="$PROCESSOR" ;; esac
        run="cd $(quote "$DIR") || exit 1
PATH=\"\$HOME/.local/bin:\$PATH\"
exec uv run --extra $extra python -m emotion_overlay --open-browser \"\$@\""
    fi
    printf '#!/bin/sh\n# Starts %s (installed by install.sh). Ctrl+C quits it.\n%s\n' "$NAME" "$run" >"$BIN/$COMMAND"
    chmod +x "$BIN/$COMMAND"

    if [ "$OS" = mac ]; then
        # Double-clicking a .command file opens it in Terminal (which can then use the mic).
        mkdir -p "$HOME/Applications"
        printf '#!/bin/sh\nexec %s\n' "$(quote "$BIN/$COMMAND")" >"$HOME/Applications/$NAME.command"
        chmod +x "$HOME/Applications/$NAME.command"
    else
        apps="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
        mkdir -p "$apps"
        cat >"$apps/$COMMAND.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=$NAME
Comment=Shows a picture for the emotion in your voice (for OBS)
Exec="$BIN/$COMMAND"
Terminal=true
Categories=AudioVideo;
EOF
    fi
}

main() {
    check_system
    TMP="$(mktemp -d)"
    trap 'rm -rf "$TMP"' EXIT
    updating=no
    [ -f "$DIR/.installed-files" ] && updating=yes
    PROCESSOR=gpu
    if [ "$OS" = linux ]; then choose_processor; fi
    install_uv
    install_files
    if [ "$OS" = linux ]; then printf '%s\n' "$PROCESSOR" >"$DIR/.processor"; fi
    add_command

    say ""
    if [ "$updating" = yes ]; then say "$NAME is updated."; else say "$NAME is installed."; fi
    say "  Folder:    $DIR"
    if [ "$OS" = linux ]; then say "  Runs on:   $PROCESSOR  (to change it, see the README: Installation)"; fi
    if [ "$OS" = mac ]; then
        say "  Start it:  open \"$NAME\" in your Applications folder (in your home folder),"
        say "             or type $COMMAND in Terminal"
    else
        say "  Start it:  \"$NAME\" in your app menu, or type $COMMAND in a terminal"
    fi
    if [ "$PROCESSOR" = amd ]; then
        say ""
        say "AMD: if the app says no GPU is found, run this once, then log out and in again:"
        say "    sudo usermod -aG render,video \"\$USER\""
    fi
    if [ "${EMOTION_OVERLAY_NO_START:-}" = 1 ]; then return; fi
    say ""
    say "Starting it. The first start takes several minutes (it downloads about 2 GB once);"
    say "then the setup page opens in your browser. Keep this window open while you use the"
    say "app; Ctrl+C quits it."
    if [ "$OS" = mac ]; then say "When macOS asks whether Terminal may use the microphone, click Allow."; fi
    say ""
    rm -rf "$TMP"
    trap - EXIT
    exec "$BIN/$COMMAND" </dev/null
}

main "$@"
