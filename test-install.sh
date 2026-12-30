#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later

set -eu

if [ "${FLOWMUX_INSTALL_MOCK:-}" = 1 ]; then
    case ${0##*/} in
        uname)
            if [ "${1:-}" = -m ]; then
                echo "${TEST_ARCHITECTURE:-arm64}"
            else
                echo "${TEST_OS:-Linux}"
            fi
            ;;
        dpkg)
            if [ "$1" = --print-architecture ]; then
                echo "${TEST_ARCHITECTURE:-amd64}"
            else
                exit 1
            fi
            ;;
        curl)
            output=
            url=
            while [ "$#" -gt 0 ]; do
                case $1 in
                    -o) output=$2; shift 2 ;;
                    -w) shift 2 ;;
                    http*) url=$1; shift ;;
                    *) shift ;;
                esac
            done
            printf 'curl %s\n' "$url" >> "$TEST_LOG"
            case $url in
                */releases/latest)
                    printf '%s' "https://github.com/flowmux-ai/flowmux/releases/tag/v${TEST_VERSION:-9.8.7}"
                    ;;
                https://flowmux.org/update-macos-dmg.sh)
                    printf '%s\n' 'printf "update-macos-dmg %s\n" "$*" >> "$TEST_LOG"' \
                        '[ "${TEST_UPDATE_FAIL:-0}" != 1 ] || exit 1' \
                        'printf "new app" > "$2/Contents/MacOS/flowmux"' > "$output"
                    ;;
                *.sha256)
                    package_path=${output%.sha256}
                    package=${package_path##*/}
                    directory=${package_path%/*}
                    if [ "${TEST_BAD_CHECKSUM:-0}" = 1 ]; then
                        printf '%064d  %s\n' 0 "$package" > "$output"
                    else
                        (cd "$directory" && shasum -a 256 "$package" > "$package.sha256")
                    fi
                    ;;
                *.deb|*.dmg)
                    [ "${TEST_MISSING_ASSET:-0}" != 1 ] || exit 22
                    printf 'test package' > "$output"
                    ;;
                *)
                    exit 1
                    ;;
            esac
            ;;
        apt-get)
            # apt lists missing dependencies and asks before installing them.
            if [ "$1" = install ]; then
                printf 'Install dependencies? [Y/n] '
                read -r answer
                case "$answer" in ""|y|Y|yes|YES) ;; *) exit 1 ;; esac
            fi
            printf 'apt-get' >> "$TEST_LOG"
            printf ' %s' "$@" >> "$TEST_LOG"
            printf '\n' >> "$TEST_LOG"
            ;;
        codesign)
            printf 'codesign %s\n' "$*" >> "$TEST_LOG"
            [ "${TEST_BAD_SIGNATURE:-0}" != 1 ]
            ;;
        hdiutil)
            printf 'hdiutil %s\n' "$*" >> "$TEST_LOG"
            if [ "$1" = attach ]; then
                while [ "$1" != -mountpoint ]; do shift; done
                mkdir -p "$2/Flowmux.app/Contents/MacOS"
                printf 'new app' > "$2/Flowmux.app/Contents/MacOS/flowmux"
                printf 'new cli' > "$2/Flowmux.app/Contents/MacOS/flowmuxctl"
            fi
            ;;
        ditto)
            cp -R "$1" "$2"
            ;;
        sudo)
            exec "$@"
            ;;
        *)
            exit 1
            ;;
    esac
    exit 0
fi

root=$(CDPATH= cd "$(dirname "$0")" && pwd)
temporary_directory=$(mktemp -d)
trap 'rm -rf "$temporary_directory"' 0
mkdir "$temporary_directory/bin"

for command in uname dpkg curl apt-get sudo codesign hdiutil ditto; do
    ln -s "$root/test-install.sh" "$temporary_directory/bin/$command"
done

export HOME="$temporary_directory/home"
export FLOWMUX_INSTALL_MOCK=1
export TEST_LOG="$temporary_directory/commands.log"
unset XDG_DATA_HOME
PATH="$temporary_directory/bin:$PATH"
export PATH

# Give each mock installation a terminal and accept the default Y/n answer.
cat > "$temporary_directory/confirm.py" <<'PYCONFIRM'
import errno
import os
import pty
import select
import sys
import time

pid, terminal = pty.fork()
if pid == 0:
    os.execl("/bin/sh", "sh", sys.argv[1])
deadline = time.monotonic() + 15
output = b""
try:
    while time.monotonic() < deadline:
        if not select.select([terminal], [], [], 0.1)[0]:
            continue
        try:
            data = os.read(terminal, 8192)
        except OSError as error:
            if error.errno == errno.EIO:
                break
            raise
        if not data:
            break
        output += data
        if output.endswith(b"[Y/n] "):
            os.write(terminal, b"\n")
    else:
        os.kill(pid, 9)
        raise AssertionError("installer timed out")
finally:
    os.close(terminal)
    _, status = os.waitpid(pid, 0)
sys.stderr.buffer.write(output)
sys.exit(os.waitstatus_to_exitcode(status))
PYCONFIRM

TEST_ARCHITECTURE=amd64 python3 "$temporary_directory/confirm.py" "$root/install.sh" > "$temporary_directory/output"
grep -F 'curl https://github.com/flowmux-ai/flowmux/releases/download/v9.8.7/flowmux-desktop_9.8.7_amd64.deb' "$TEST_LOG" >/dev/null
grep -F 'apt-get update' "$TEST_LOG" >/dev/null
! grep -F 'thorvg' "$TEST_LOG"
grep -F 'apt-get install ' "$TEST_LOG" | grep -F '/flowmux-desktop_9.8.7_amd64.deb' >/dev/null

: > "$TEST_LOG"
TEST_ARCHITECTURE=arm64 python3 "$temporary_directory/confirm.py" "$root/install.sh" > /dev/null
grep -F 'flowmux-desktop_9.8.7_arm64.deb' "$TEST_LOG" >/dev/null
: > "$TEST_LOG"
if TEST_VERSION=0.16.3 python3 "$temporary_directory/confirm.py" "$root/install.sh" >/dev/null 2>&1; then exit 1; fi
! grep -F 'apt-get' "$TEST_LOG"
: > "$TEST_LOG"
if TEST_ARCHITECTURE=i386 python3 "$temporary_directory/confirm.py" "$root/install.sh" > /dev/null 2> "$temporary_directory/error"; then
    echo 'error: unsupported architecture was accepted' >&2
    exit 1
fi
grep -F "unsupported architecture 'i386'" "$temporary_directory/error" >/dev/null
[ ! -s "$TEST_LOG" ]

# Without flowmux in PATH there is no other copy to warn about.
mkdir "$temporary_directory/tools"
for command in awk cat chmod cp env id ln mkdir mktemp mv python3 readlink rm sed sh sha256sum shasum; do
    ln -s "$(command -v "$command")" "$temporary_directory/tools/$command"
done
PATH="$temporary_directory/bin:$temporary_directory/tools" TEST_ARCHITECTURE=amd64 \
    python3 "$temporary_directory/confirm.py" "$root/install.sh" > /dev/null 2> "$temporary_directory/output"
if grep -F 'warning:' "$temporary_directory/output"; then exit 1; fi # set -e ignores a failed "! grep"

# Ubuntu must also stop before apt on a checksum mismatch.
: > "$TEST_LOG"
if TEST_BAD_CHECKSUM=1 python3 "$temporary_directory/confirm.py" "$root/install.sh" > /dev/null 2> "$temporary_directory/error"; then
    echo 'error: Linux checksum mismatch was accepted' >&2
    exit 1
fi
! grep -F 'apt-get' "$TEST_LOG"

# Copies from the source installer and the GTK updater give way to the package.
data="$HOME/.local/share"
gtk_copy="$data/flowmux/desktop-$(printf '%064d' 0)"
old_installation() {
    mkdir -p "$HOME/.local/bin" "$HOME/.cargo/bin" "$data/applications" "$data/flowmux/app" "$gtk_copy"
    for name in flowmux flowmuxctl flowmux-daemon flowmux-md-viewer; do
        rm -f "$HOME/.local/bin/$name"
        echo old > "$HOME/.local/bin/$name"
        ln -sfn "$data/flowmux/app/$name" "$HOME/.cargo/bin/$name"
    done
    # Not sleep: a multi-call coreutils does not run under another name.
    cp /bin/sh "$data/flowmux/app/flowmux-desktop"
    cp /bin/sh "$gtk_copy/flowmux-desktop"
    echo old > "$data/applications/com.flowmux.App.desktop"
    echo old > "$data/applications/com.flowmux.App.Markdown.desktop"
}
old_installation
echo keep > "$HOME/.local/bin/other"
echo keep > "$data/flowmux/state.json"
echo keep > "$data/applications/other.desktop"

# A refused or failed package leaves them alone.
if TEST_ARCHITECTURE=amd64 TEST_BAD_CHECKSUM=1 python3 "$temporary_directory/confirm.py" "$root/install.sh" > /dev/null 2>&1; then exit 1; fi
[ "$(cat "$HOME/.local/bin/flowmux")" = old ]
[ ! -L "$data/flowmux/app" ]
[ -f "$data/applications/com.flowmux.App.desktop" ]

"$data/flowmux/app/flowmux-desktop" -c 'while :; do sleep 1; done' &
running=$!
TEST_ARCHITECTURE=amd64 python3 "$temporary_directory/confirm.py" "$root/install.sh" > /dev/null 2> "$temporary_directory/output"
for directory in "$HOME/.local/bin" "$HOME/.cargo/bin"; do
    for name in flowmux flowmuxctl flowmux-daemon flowmux-md-viewer; do
        [ "$(readlink "$directory/$name")" = "/usr/bin/$name" ]
    done
    [ ! -e "$directory/flowmux-desktop" ] && [ ! -L "$directory/flowmux-desktop" ]
done
[ "$(readlink "$data/flowmux/app")" = /opt/flowmux ]
[ "$(readlink "$gtk_copy")" = /opt/flowmux ]
[ "$(ls "$data/applications")" = other.desktop ]
[ "$(cat "$HOME/.local/bin/other" "$data/flowmux/state.json")" = "$(printf 'keep\nkeep')" ]
# Only the copy that still runs keeps its files, until the next installation.
kill -0 "$running"
[ "$(ls -d "$data/flowmux"/.app.previous.* | wc -l)" -eq 1 ]
kill "$running"
wait "$running" 2>/dev/null || true
TEST_ARCHITECTURE=amd64 python3 "$temporary_directory/confirm.py" "$root/install.sh" > /dev/null 2>&1
if ls -d "$data/flowmux"/.app.previous.* 2>/dev/null; then exit 1; fi
echo 'Linux home copy replacement test passed'

# Without FLOWMUX_MACOS_APP_DIR, an app in /Applications is replaced where it is.
system_apps="$temporary_directory/System Apps"
sed "s|^system_app_dir=.*|system_app_dir='$system_apps'|" "$root/install.sh" > "$temporary_directory/install-system.sh"
mkdir -p "$system_apps/Flowmux.app/Contents/MacOS"
TEST_OS=Darwin TEST_ARCHITECTURE=arm64 python3 "$temporary_directory/confirm.py" "$temporary_directory/install-system.sh" > /dev/null 2>&1
[ "$(cat "$system_apps/Flowmux.app/Contents/MacOS/flowmux")" = 'new app' ]
[ ! -e "$HOME/Applications/Flowmux.app" ]
for name in flowmux flowmuxctl flowmux-daemon flowmux-md-viewer; do
    [ "$(readlink "$HOME/.local/bin/$name")" = "$system_apps/Flowmux.app/Contents/MacOS/$name" ]
done
# With a copy in both places, name the one that stays.
mkdir -p "$HOME/Applications/Flowmux.app/Contents/MacOS"
TEST_OS=Darwin TEST_ARCHITECTURE=arm64 python3 "$temporary_directory/confirm.py" "$temporary_directory/install-system.sh" > /dev/null 2> "$temporary_directory/output"
grep -F "another copy remains at $system_apps/Flowmux.app" "$temporary_directory/output" >/dev/null
echo 'macOS existing copy test passed'

export TEST_OS=Darwin TEST_ARCHITECTURE=arm64
export FLOWMUX_MACOS_APP_DIR="$temporary_directory/My Apps"
export FLOWMUX_MACOS_BIN_DIR="$temporary_directory/My Bin"

: > "$TEST_LOG"
python3 "$temporary_directory/confirm.py" "$root/install.sh" > "$temporary_directory/output"
grep -F 'flowmux-9.8.7-aarch64-apple-darwin.dmg' "$TEST_LOG" >/dev/null
! grep -F 'brew ' "$TEST_LOG"
! grep -Fx 'thorvg-check' "$TEST_LOG" >/dev/null
! grep -F 'apt-get' "$TEST_LOG"
grep -F 'hdiutil detach ' "$TEST_LOG" >/dev/null
[ "$(cat "$FLOWMUX_MACOS_APP_DIR/Flowmux.app/Contents/MacOS/flowmux")" = 'new app' ]
[ "$(readlink "$FLOWMUX_MACOS_BIN_DIR/flowmux")" = "$FLOWMUX_MACOS_APP_DIR/Flowmux.app/Contents/MacOS/flowmux" ]
[ -L "$FLOWMUX_MACOS_BIN_DIR/flowmuxctl" ]

# Every failure must preserve an existing installation.
printf 'previous app' > "$FLOWMUX_MACOS_APP_DIR/Flowmux.app/Contents/MacOS/flowmux"
for setting in TEST_BAD_CHECKSUM=1 TEST_MISSING_ASSET=1 TEST_BAD_SIGNATURE=1 TEST_UPDATE_FAIL=1 TEST_ARCHITECTURE=x86_64; do
    : > "$TEST_LOG"
    if env "$setting" python3 "$temporary_directory/confirm.py" "$root/install.sh" > /dev/null 2> "$temporary_directory/error"; then
        echo "error: failure accepted: $setting" >&2
        exit 1
    fi
    [ "$(cat "$FLOWMUX_MACOS_APP_DIR/Flowmux.app/Contents/MacOS/flowmux")" = 'previous app' ]
    case "$setting" in
        TEST_ARCHITECTURE=*) ! grep -F 'curl ' "$TEST_LOG" ;;
        TEST_BAD_CHECKSUM=*|TEST_MISSING_ASSET=*) ! grep -F 'hdiutil attach' "$TEST_LOG" ;;
        TEST_BAD_SIGNATURE=*) ! grep -F 'brew install' "$TEST_LOG" ;;
    esac
    echo "preservation test passed: $setting"
done

# An existing app is replaced in place by the same helper as the in-app updater.
: > "$TEST_LOG"
python3 "$temporary_directory/confirm.py" "$root/install.sh" > "$temporary_directory/output" 2>&1
[ "$(cat "$FLOWMUX_MACOS_APP_DIR/Flowmux.app/Contents/MacOS/flowmux")" = 'new app' ]
grep -F "/flowmux-9.8.7-aarch64-apple-darwin.dmg $FLOWMUX_MACOS_APP_DIR/Flowmux.app 9.8.7" "$TEST_LOG" >/dev/null
# The helper mounts the image itself, so the installer's mount is gone first.
grep -E '^(hdiutil detach|update-macos-dmg) ' "$TEST_LOG" | head -n 1 | grep '^hdiutil detach' >/dev/null
! grep -F '.flowmux-install.' "$TEST_LOG"

echo 'Linux and macOS installer tests passed'

# Exercise the actual curl-style pipe with a separate controlling terminal.
python3 - "$root/install.sh" <<'PYTEST'
import errno
import os
import pty
import select
import shlex
import subprocess
import sys
import time
from pathlib import Path

installer = sys.argv[1]
log = Path(os.environ["TEST_LOG"])
app = Path(os.environ["FLOWMUX_MACOS_APP_DIR"]) / "Flowmux.app/Contents/MacOS/flowmux"
for system in ["Linux", "Darwin"]:
    os.environ.update(TEST_OS=system, TEST_ARCHITECTURE="amd64" if system == "Linux" else "arm64")
    for answer in [b"n\n", b"\n", b"y\n"]:
        log.write_text("")
        app.write_text("previous app")
        pid, terminal = pty.fork()
        if pid == 0:
            os.execl("/bin/sh", "sh", "-c", "cat " + shlex.quote(installer) + " | sh")
        output = b""
        answered = False
        deadline = time.monotonic() + 15
        try:
            while time.monotonic() < deadline:
                if not select.select([terminal], [], [], 0.1)[0]:
                    continue
                try:
                    data = os.read(terminal, 8192)
                except OSError as error:
                    if error.errno == errno.EIO:
                        break
                    raise
                if not data:
                    break
                output += data
                if b"[Y/n]" in output and not answered:
                    os.write(terminal, answer)
                    answered = True
            else:
                os.kill(pid, 9)
                raise AssertionError("confirmation timed out: " + repr(output))
        finally:
            os.close(terminal)
            _, status = os.waitpid(pid, 0)
        assert answered, output
        calls = log.read_text()
        install_command = "apt-get install" if system == "Linux" else "update-macos-dmg"
        if answer != b"n\n":
            assert os.waitstatus_to_exitcode(status) == 0, output
            assert install_command in calls, calls
        else:
            assert os.waitstatus_to_exitcode(status) != 0, output
            assert install_command not in calls, calls
            assert app.read_text() == "previous app"
    log.write_text("")
    result = subprocess.run(["sh", installer], stdin=subprocess.DEVNULL, capture_output=True,
                            start_new_session=True, timeout=15)
    assert result.returncode != 0 and b"requires a terminal" in result.stderr, result.stderr
    assert "brew install" not in log.read_text() and "apt-get" not in log.read_text()

log.write_text("")
app.write_text("previous app")
result = subprocess.run([sys.executable, str(Path(os.environ["TEST_LOG"]).parent / "confirm.py"), installer], env=dict(os.environ, TEST_UPDATE_FAIL="1"),
                        capture_output=True, timeout=15)
assert result.returncode != 0
assert app.read_text() == "previous app"
assert "hdiutil detach" in log.read_text()
print("Piped installer consent, refusal, unattended, and upgrade failure tests passed")
PYTEST
