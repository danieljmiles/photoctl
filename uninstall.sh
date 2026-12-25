#!/bin/bash
# Remove PhotoCTL-owned CLI shims, Capability Host, and LaunchAgents.
# Does not write or remove agent skill directories. Does not revoke Photos TCC.

set -euo pipefail

DRY_RUN=0
KEEP_CONFIG=0
usage() {
    cat <<'EOF'
Usage: ./uninstall.sh [options]

Options:
  --dry-run       Print what would be stopped and removed
  --keep-config   Keep ~/.config/photoctl
  -h, --help      Show this help text
EOF
}
while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run) DRY_RUN=1; shift ;;
        --keep-config) KEEP_CONFIG=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
done

PREFIX="${PREFIX:-$HOME}"
BIN_DIR="${PHOTOCTL_BIN_DIR:-$PREFIX/bin}"
APP_DIR="${PHOTOCTL_APP_DIR:-$PREFIX/Applications}"
LAUNCH_AGENT_DIR="${PHOTOCTL_LAUNCH_AGENT_DIR:-$PREFIX/Library/LaunchAgents}"
SUPPORT_DIR="${PHOTOCTL_SUPPORT_DIR:-$PREFIX/Library/Application Support/PhotoCTL}"
CONFIG_BASE="${XDG_CONFIG_HOME:-$HOME/.config}"
CONFIG_DIR="${PHOTOCTL_CONFIG_DIR:-$CONFIG_BASE/photoctl}"
for location in "$PREFIX" "$BIN_DIR" "$APP_DIR" "$LAUNCH_AGENT_DIR" "$SUPPORT_DIR" "$CONFIG_DIR"; do
    [[ "$location" == /* ]] || { echo "Install paths must be absolute: $location" >&2; exit 2; }
done
APP_PATH="$APP_DIR/PhotoCTL Capability Host.app"
HOST_LABEL="net.macstories.photoctl.capability-host"
HTTP_LABEL="net.macstories.photoctl.mcp-http"
AGENT_PATH="$LAUNCH_AGENT_DIR/$HOST_LABEL.plist"
HTTP_AGENT_PATH="$LAUNCH_AGENT_DIR/$HTTP_LABEL.plist"
SOCKET_PATH="$SUPPORT_DIR/capability-host.sock"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

remove_path() {
    local path="$1"
    if [[ -e "$path" || -L "$path" ]]; then
        if [[ "$DRY_RUN" == "1" ]]; then
            echo "would remove $path"
        else
            if [[ -d "$path" && ! -L "$path" ]]; then
                rm -rf -- "$path"
            else
                rm -f -- "$path"
            fi
            echo "removed $path"
        fi
    fi
}

# An isolated-prefix run must not stop the real Capability Host. The
# LaunchAgent labels are per user, not per prefix, so booting them out
# during a temp-prefix uninstall would kill the live install. The same
# flag install.sh uses for that simulation turns the stop off here.
SKIP_LAUNCHSERVICES="${PHOTOCTL_SKIP_LAUNCHSERVICES:-0}"
[[ "$SKIP_LAUNCHSERVICES" != "1" || "$PREFIX" != "$HOME" ]] || {
    echo "PHOTOCTL_SKIP_LAUNCHSERVICES is allowed only with a non-home PREFIX." >&2; exit 2;
}
UID_NUM="$(id -u)"

# The Tailscale mount lives in Tailscale's own settings, outside every path
# removed below. Left behind, it kept sending tailnet requests to this Mac's
# port 7364 after PhotoCTL was gone. The CLI knows the mount, so it goes
# first, while the CLI is still here.
if [[ "$SKIP_LAUNCHSERVICES" != "1" && -f "$BIN_DIR/photoctl" && -x "$BIN_DIR/photoctl" ]]; then
    if [[ "$DRY_RUN" == "1" ]]; then
        echo "would withdraw the Tailscale mount for the MCP endpoint, if there is one"
    else
        # Quiet when it works. When it fails, the reason was thrown away with
        # the output, and "fix the reported error" reported nothing.
        if ! REMOTE_OUTPUT="$("$BIN_DIR/photoctl" mcp uninstall tailscale 2>&1)"; then
            printf '%s\n' "$REMOTE_OUTPUT" >&2
            if "$BIN_DIR/photoctl" --version >/dev/null 2>&1; then
                echo "Nothing was uninstalled, because remote access could not be removed. Fix the error above, then run this uninstaller again." >&2
                exit 1
            fi
            # The command itself is broken (its Python is gone, say), so no
            # retry can withdraw the mount. Stopping here left no way to
            # uninstall at all.
            echo "photoctl cannot run, so a Tailscale mount was not checked. If you shared PhotoCTL over Tailscale, run: tailscale serve --https=443 --set-path=/photoctl off" >&2
        fi
    fi
fi

if [[ "$SKIP_LAUNCHSERVICES" == "1" ]]; then
    echo "isolated prefix: leaving $HOST_LABEL and $HTTP_LABEL alone"
elif [[ "$DRY_RUN" != "1" ]]; then
    launchctl bootout "gui/$UID_NUM/$HOST_LABEL" >/dev/null 2>&1 || true
    launchctl bootout "gui/$UID_NUM/$HTTP_LABEL" >/dev/null 2>&1 || true
    if [[ -d "$APP_PATH" && -x "$LSREGISTER" ]]; then
        "$LSREGISTER" -u "$APP_PATH" >/dev/null 2>&1 || true
    fi
else
    echo "would stop $HOST_LABEL and $HTTP_LABEL"
fi

if [[ "$KEEP_CONFIG" != "1" && "$SKIP_LAUNCHSERVICES" != "1" ]]; then
    if [[ "$DRY_RUN" == "1" ]]; then
        echo "would remove this installation's remote token from Keychain"
    else
        TOKEN_ACCOUNT="$(printf '%s' "$CONFIG_DIR/mcp-http.json" | /usr/bin/shasum -a 256 | /usr/bin/awk '{print $1}')"
        KEYCHAIN_STATUS=0
        /usr/bin/security delete-generic-password -s photoctl-mcp-server -a "$TOKEN_ACCOUNT" >/dev/null 2>&1 || KEYCHAIN_STATUS=$?
        [[ "$KEYCHAIN_STATUS" == "0" || "$KEYCHAIN_STATUS" == "44" ]] || {
            echo "Could not remove the remote token from Keychain. Unlock it and retry, or use --keep-config." >&2
            exit 1
        }
    fi
fi

remove_path "$AGENT_PATH"
remove_path "$HTTP_AGENT_PATH"
remove_path "$APP_PATH"
if [[ -d "$BIN_DIR/photoctl" && ! -L "$BIN_DIR/photoctl" ]]; then
    echo "left $BIN_DIR/photoctl in place: it is a folder, not the photoctl command"
else
    remove_path "$BIN_DIR/photoctl"
fi
if [[ -L "$BIN_DIR/pctl" && "$(readlink "$BIN_DIR/pctl")" == "photoctl" ]]; then
    remove_path "$BIN_DIR/pctl"
fi
if [[ -L "$BIN_DIR/photos" && "$(readlink "$BIN_DIR/photos")" == "photoctl" ]]; then
    remove_path "$BIN_DIR/photos"
fi
remove_path "$BIN_DIR/.photoctl-capability-host-app"
remove_path "$BIN_DIR/.photoctl-capability-host-signing-identity"
# install.sh --add-to-path put BIN_DIR in PATH. Other tools share the folder and
# rely on the same line, so it goes only when nothing of theirs is left there.
PATH_MARKER="# Added by PhotoCTL (install.sh --add-to-path)"
PATH_ENTRY="$(printf '%s' "$BIN_DIR" | sed 's/[\\"$`]/\\&/g')"
[[ "$BIN_DIR" != "$HOME/bin" ]] || PATH_ENTRY='$HOME/bin'
# A dry run has removed nothing yet, so leave out the names removed above.
# -H looks inside BIN_DIR when it is itself a link to a folder.
OTHER_COMMANDS="$(find -H "$BIN_DIR" -mindepth 1 -maxdepth 1 ! -name .DS_Store 2>/dev/null || true)"
if [[ "$DRY_RUN" == "1" ]]; then
    OTHER_COMMANDS="$(grep -vE '/(photoctl|pctl|photos|\.photoctl-capability-host-(app|signing-identity))$' <<< "$OTHER_COMMANDS" || true)"
fi
if [[ -z "$OTHER_COMMANDS" ]]; then
    # All of them: the login shell and these variables can change after an install.
    for PROFILE in ${ZDOTDIR:+"$ZDOTDIR/.zprofile"} "$HOME/.zprofile" "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile" \
        ${XDG_CONFIG_HOME:+"$XDG_CONFIG_HOME/fish/conf.d/photoctl.fish"} "$HOME/.config/fish/conf.d/photoctl.fish"; do
        [[ -f "$PROFILE" ]] && grep -qxF "$PATH_MARKER" "$PROFILE" || continue
        if [[ "$DRY_RUN" == "1" ]]; then
            echo "would remove PhotoCTL's PATH line from $PROFILE"
        else
            # Only the marker and the line below it. Writing into the file keeps
            # its owner, mode, and any link to a dotfiles folder.
            KEPT="$(PATH_LINE="export PATH=\"\$PATH:$PATH_ENTRY\"" FISH_LINE="fish_add_path --path --append \"$PATH_ENTRY\"" \
                MARKER="$PATH_MARKER" /usr/bin/awk '
                marked { marked = 0; if ($0 == ENVIRON["PATH_LINE"] || $0 == ENVIRON["FISH_LINE"]) next; print ENVIRON["MARKER"] }
                $0 == ENVIRON["MARKER"] { marked = 1; next }
                { print }
                END { if (marked) print ENVIRON["MARKER"] }' "$PROFILE" && printf x)"
            printf '%s' "${KEPT%x}" > "$PROFILE"
            # The installer made this file, unlike the shells' own profiles.
            [[ "$PROFILE" != *.fish || -s "$PROFILE" ]] || rm -f -- "$PROFILE"
            echo "removed PhotoCTL's PATH line from $PROFILE"
        fi
    done
fi
remove_path "$SUPPORT_DIR/python"
remove_path "$SOCKET_PATH"
# A later install starts with editing off, as a first one does.
remove_path "$SUPPORT_DIR/editing-enabled"
if [[ -d "$SUPPORT_DIR" && -z "$(find "$SUPPORT_DIR" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]]; then
    remove_path "$SUPPORT_DIR"
fi
# The default config directory is under $HOME whatever PREFIX says, so an
# isolated-prefix run removes it only when it was pointed somewhere on purpose.
# Without this, uninstalling a throwaway prefix deleted the real preferences
# and endpoint settings.
if [[ "$KEEP_CONFIG" != "1" && "$(basename "$CONFIG_DIR")" == "photoctl" ]]; then
    if [[ "$SKIP_LAUNCHSERVICES" != "1" || -n "${PHOTOCTL_CONFIG_DIR:-}" ]]; then
        remove_path "$CONFIG_DIR"
    else
        echo "isolated prefix: leaving $CONFIG_DIR alone"
    fi
fi

echo "Hand-made skill directories were left in place."
echo "Photos TCC for PhotoCTL Capability Host was not revoked."
