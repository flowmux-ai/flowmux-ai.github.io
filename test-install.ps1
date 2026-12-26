# SPDX-License-Identifier: GPL-3.0-or-later
# Checks install.ps1 with a small fake portable ZIP. Needs Windows; downloads nothing.
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ('flowmux-install-test-' + [guid]::NewGuid())
$app = Join-Path $root 'Flowmux-win32-x64'
$zip = Join-Path $root 'flowmux-desktop_9.8.7_amd64.zip'
$installer = Get-Content -Raw (Join-Path $PSScriptRoot 'install.ps1')
function Assert($ok, $message) { if (-not $ok) { throw "FAILED: $message" }; Write-Host "ok: $message" }
function Install($folder) {
    $env:FLOWMUX_INSTALL_DIR = $folder
    try { $installer | Invoke-Expression | Out-Host; '' } catch { $_.Exception.Message }
}
function Pack($text) {
    New-Item -ItemType Directory -Force $app | Out-Null
    Set-Content (Join-Path $app 'Flowmux.exe') $text
    Compress-Archive -Path $app -DestinationPath $zip -Force
    Set-Content "$zip.sha256" ((Get-FileHash $zip -Algorithm SHA256).Hash.ToLower() + '  ' + (Split-Path -Leaf $zip))
}
$link = Join-Path ([Environment]::GetFolderPath('Programs')) 'Flowmux.lnk'
if (Test-Path $link) { throw 'Flowmux already has a Start menu shortcut here. Run this test on another account.' }
try {
    $env:FLOWMUX_INSTALL_FILE = $zip
    $env:FLOWMUX_INSTALL_TOOLS = '0'
    # GitHub's checkout is on another drive than the temporary folder.
    $target = Join-Path $PSScriptRoot 'test-install\My Apps\Flowmux'

    Pack 'one'
    $problem = Install $target
    Assert ($problem -eq '') "first installation $problem"
    Assert ((Get-Content (Join-Path $target 'Flowmux.exe')) -eq 'one') 'installed the application'
    Assert (Test-Path $link) 'added the Start menu shortcut'

    Pack 'two'
    Set-Content (Join-Path $target 'old.dll') 'old'
    $problem = Install "$target\"
    Assert ($problem -eq '') "upgrade with a trailing backslash $problem"
    Assert ((Get-Content (Join-Path $target 'Flowmux.exe')) -eq 'two') 'replaced the application'
    Assert (-not (Test-Path (Join-Path $target 'old.dll'))) 'left no file from the older version'

    $other = Join-Path $root 'Documents'
    New-Item -ItemType Directory $other | Out-Null
    Set-Content (Join-Path $other 'notes.txt') 'keep'
    Assert ((Install $other) -match 'is not empty') 'refused a folder with other files'
    Assert ((Get-Content (Join-Path $other 'notes.txt')) -eq 'keep') 'kept the other files'

    Set-Content "$zip.sha256" ('0' * 64)
    Assert ((Install $target) -match 'checksum does not match') 'refused a wrong checksum'
    Assert ((Get-Content (Join-Path $target 'Flowmux.exe')) -eq 'two') 'kept the installed copy'
} finally {
    Remove-Item $link -ErrorAction SilentlyContinue
    Remove-Item $root, (Join-Path $PSScriptRoot 'test-install') -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item Env:FLOWMUX_INSTALL_FILE, Env:FLOWMUX_INSTALL_TOOLS, Env:FLOWMUX_INSTALL_DIR -ErrorAction SilentlyContinue
}
