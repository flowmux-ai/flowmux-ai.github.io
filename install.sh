#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later

set -eu

die() {
    echo "error: $*" >&2
    exit 1
}

[ "$#" -eq 0 ] || die "usage: sh install.sh"

confirm() {
    # stdin contains the script when invoked with curl | sh.
    if ! ( : </dev/tty ) 2>/dev/null; then
        die "confirmation requires a terminal; rerun the installer in a terminal"
    fi
    printf '%s [Y/n] ' "$1" >/dev/tty
    read -r answer </dev/tty || die "could not read confirmation"
    case "$answer" in ""|y|Y|yes|YES) ;; *) die "installation cancelled" ;; esac
}

system=$(uname -s)
case "$system" in
    Linux) required_commands="curl sha256sum mktemp apt-get dpkg id" ;;
    Darwin) required_commands="curl shasum mktemp hdiutil codesign ditto awk" ;;
    *) die "unsupported OS '$system' (Linux or macOS is required)" ;;
esac
for command in $required_commands; do
    command -v "$command" >/dev/null 2>&1 || die "required command not found: $command"
done

# Replace the copy that is already there: a DMG is usually dragged to /Applications.
system_app_dir=/Applications
app_dir=$HOME/Applications
if [ ! -d "$app_dir/Flowmux.app" ] && [ -w "$system_app_dir/Flowmux.app" ] && [ -w "$system_app_dir" ]; then
    app_dir=$system_app_dir
fi
app_dir=${FLOWMUX_MACOS_APP_DIR:-$app_dir}
bin_dir=${FLOWMUX_MACOS_BIN_DIR:-$HOME/.local/bin}
app="$app_dir/Flowmux.app"
commands="flowmux flowmuxctl flowmux-daemon flowmux-md-viewer"

if [ "$system" = Darwin ]; then
    architecture=$(uname -m)
    [ "$architecture" = arm64 ] || die "unsupported architecture '$architecture' (Apple Silicon arm64 is required)"
    for name in $commands; do
        [ ! -d "$bin_dir/$name" ] || die "refusing to replace directory $bin_dir/$name"
    done
else
    architecture=$(dpkg --print-architecture)
    case "$architecture" in amd64|arm64) ;; *) die "unsupported architecture '$architecture' (amd64 or arm64 required)" ;; esac
    if [ -r /etc/os-release ]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        if [ "${ID:-}" = ubuntu ] && dpkg --compare-versions "${VERSION_ID:-0}" lt 22.04; then
            die "Ubuntu ${VERSION_ID:-unknown} is unsupported; Ubuntu 22.04 or later is required"
        fi
    fi
fi

latest_url=$(curl -fsSLI -o /dev/null -w '%{url_effective}' \
    https://github.com/flowmux-ai/flowmux/releases/latest)
latest_url=${latest_url%%[?#]*}
latest_url=${latest_url%/}
tag=${latest_url##*/}
version=${tag#v}
[ "$tag" != "$version" ] || die "invalid release tag '$tag'"

case "$version" in
    ''|*[!0-9.]*|.*|*.|*..*) die "invalid release tag '$tag'" ;;
esac
minor_patch=${version#*.}
patch=${minor_patch#*.}
[ "$minor_patch" != "$version" ] && [ "$patch" != "$minor_patch" ] \
    && [ "${patch#*.}" = "$patch" ] || die "invalid release tag '$tag'"

if [ "${version%%.*}" = 0 ] && [ "${minor_patch%%.*}" -lt 17 ]; then
    die "Flowmux Desktop 0.17.0 or later must be published before installing"
fi
temporary_directory=$(mktemp -d)
mountpoint=
install_stage=
cleanup() {
    if [ -n "$mountpoint" ]; then
        hdiutil detach "$mountpoint" >/dev/null || return
    fi
    if [ -n "$install_stage" ]; then
        if [ -e "$install_stage/previous.app" ]; then
            echo "Previous app retained at $install_stage/previous.app" >&2
        else
            rm -rf "$install_stage"
        fi
    fi
    rm -rf "$temporary_directory"
}
trap cleanup 0
trap 'exit 1' HUP INT TERM

if [ "$system" = Darwin ]; then
    package="flowmux-${version}-aarch64-apple-darwin.dmg"
else
    package="flowmux-desktop_${version}_${architecture}.deb"
fi
release_url="https://github.com/flowmux-ai/flowmux/releases/download/${tag}"

echo "==> Downloading Flowmux ${version}"
curl -fsSL "${release_url}/${package}" -o "${temporary_directory}/${package}" \
    || die "release $tag has no downloadable $package; existing installation unchanged"
curl -fsSL "${release_url}/${package}.sha256" -o "${temporary_directory}/${package}.sha256"
# Check only the selected asset, never paths supplied by a checksum file.
checksum=$(awk 'NR == 1 { print $1 }' "${temporary_directory}/${package}.sha256")
case "$checksum" in ''|*[!0-9a-fA-F]*) die "invalid SHA-256 checksum" ;; esac
[ "${#checksum}" -eq 64 ] || die "invalid SHA-256 checksum"
if [ "$system" = Darwin ]; then
    (cd "$temporary_directory" && printf '%s  %s\n' "$checksum" "$package" | shasum -a 256 -c -)
    mkdir "$temporary_directory/mount"
    hdiutil attach -readonly -nobrowse -mountpoint "$temporary_directory/mount" "$temporary_directory/$package"
    mountpoint="$temporary_directory/mount"
    codesign --verify --deep --strict "$mountpoint/Flowmux.app"
    confirm "Install Flowmux $version in $app_dir? Quit existing sessions and back up your profile first."
    mkdir -p "$app_dir" "$bin_dir"
    if [ -d "$app/Contents/MacOS" ] && [ ! -L "$app" ]; then
        # Same in-place replacement as the in-app updater: running instances
        # keep a retained copy and the next launch uses the new release.
        hdiutil detach "$mountpoint" >/dev/null
        mountpoint=
        curl -fsSL https://flowmux.org/update-macos-dmg.sh -o "$temporary_directory/update-macos-dmg.sh"
        /bin/sh "$temporary_directory/update-macos-dmg.sh" "$temporary_directory/$package" "$app" "$version" \
            || die "could not update $app"
    else
        install_stage=$(mktemp -d "$app_dir/.flowmux-install.XXXXXX")
        ditto "$mountpoint/Flowmux.app" "$install_stage/Flowmux.app"
        codesign --verify --deep --strict "$install_stage/Flowmux.app"
        if [ -e "$app" ]; then
            mv "$app" "$install_stage/previous.app"
        fi
        if ! mv "$install_stage/Flowmux.app" "$app"; then
            if [ -e "$install_stage/previous.app" ]; then
                mv "$install_stage/previous.app" "$app" || die "restore failed; previous app retained at $install_stage/previous.app"
            fi
            die "could not install $app"
        fi
        rm -rf "$install_stage/previous.app"
        echo "==> Flowmux ${version} installed at $app"
    fi
    for name in $commands; do
        ln -sfn "$app/Contents/MacOS/$name" "$bin_dir/$name"
    done
    echo "==> CLI links: $bin_dir/flowmux and $bin_dir/flowmuxctl (add $bin_dir to PATH if needed)"
    if [ "$app_dir" != "$system_app_dir" ] && [ -d "$system_app_dir/Flowmux.app" ]; then
        echo "warning: another copy remains at $system_app_dir/Flowmux.app; delete it so that it does not open instead" >&2
    fi
    echo "==> Open Flowmux.app to continue. Keep your existing GTK profile until migration is verified."
    exit 0
fi

(cd "$temporary_directory" && printf '%s  %s\n' "$checksum" "$package" | sha256sum -c -)
chmod 755 "$temporary_directory"
chmod 644 "${temporary_directory}/${package}"

if [ "$(id -u)" -ne 0 ] && ! command -v sudo >/dev/null 2>&1; then
    die "sudo is required to install flowmux"
fi

install_as_root() {
    if [ "$(id -u)" -eq 0 ]; then
        "$@"
    else
        sudo "$@"
    fi
}

if ! ( : </dev/tty ) 2>/dev/null; then
    die "confirmation requires a terminal; rerun the installer in a terminal"
fi
echo "==> Installing flowmux ${version}"
install_as_root apt-get update
install_as_root apt-get install "${temporary_directory}/${package}" </dev/tty

in_use() {
    for exe in /proc/[0-9]*/exe; do
        case "$(readlink "$exe" 2>/dev/null)" in "$1"/*) return 0 ;; esac
    done
    return 1
}

# The source installer and the GTK updater put copies in the home directory, which
# come before the package in PATH and the app menu. Link them to the package instead
# of deleting them: agent hooks can name these paths.
data_dir=${XDG_DATA_HOME:-$HOME/.local/share}
if [ -d "$data_dir/flowmux" ]; then
    root=$(cd "$data_dir/flowmux" && pwd -P)
    for copy in "$root/app" "$root"/desktop-*; do
        [ -x "$copy/flowmux-desktop" ] && [ ! -L "$copy" ] || continue
        mv "$copy" "$(mktemp -d "$root/.app.previous.XXXXXX")/app"
        ln -s /opt/flowmux "$copy"
        echo "==> replaced $copy"
    done
    # A running Flowmux keeps its files until this command runs again.
    for previous in "$root"/.app.previous.*; do
        if [ -d "$previous" ] && ! in_use "$previous"; then rm -rf "$previous"; fi
    done
fi
for directory in "$HOME/.local/bin" "$HOME/.cargo/bin"; do
    for name in $commands flowmux-desktop; do
        if [ -f "$directory/$name" ] || [ -L "$directory/$name" ]; then
            ln -sfn "/usr/bin/$name" "$directory/$name"
            echo "==> replaced $directory/$name"
        fi
    done
done
rm -f "$data_dir/applications/com.flowmux.App.desktop" \
    "$data_dir/applications/com.flowmux.App.Markdown.desktop"
/usr/bin/flowmuxctl hooks refresh-shims >/dev/null 2>&1 || true

found=$(command -v flowmux || true)
if [ -n "$found" ]; then
    case "$(readlink -f "$found")" in
        /opt/flowmux/*) ;;
        *) echo "warning: $found is another copy and still opens first; remove it" >&2 ;;
    esac
fi

echo "==> flowmux ${version} installed. If Flowmux is open, quit and reopen it."
