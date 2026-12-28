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
Assert ($installer -notmatch 'api\.github\.com') 'does not call api.github.com'

function Start-MockServer($zipPath, $sumPath) {
    $listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $port = $listener.LocalEndpoint.Port
    $log = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
    $ps = [PowerShell]::Create()
    $null = $ps.AddScript({
        param($listener, $zipPath, $sumPath, $log)
        try {
            while ($true) {
                $client = $listener.AcceptTcpClient()
                try {
                    $stream = $client.GetStream()
                    $reader = New-Object IO.StreamReader($stream, [Text.Encoding]::ASCII, $false, 1024, $true)
                    $requestLine = $reader.ReadLine()
                    if (-not $requestLine) { continue }
                    while (($line = $reader.ReadLine()) -and $line.Length -gt 0) { }
                    $parts = $requestLine.Split(' ')
                    $method = $parts[0]; $path = $parts[1]
                    $log.Enqueue("$method $path")
                    $status = '404 Not Found'; $extra = ''; $body = [byte[]]@()
                    switch ($path) {
                        '/releases/latest' {
                            $status = '302 Found'
                            $extra = "Location: /releases/tag/v9.8.7`r`n"
                        }
                        '/releases/download/v9.8.7/flowmux-desktop_9.8.7_amd64.zip.sha256' {
                            $status = '200 OK'
                            $body = [IO.File]::ReadAllBytes($sumPath)
                        }
                        '/releases/download/v9.8.7/flowmux-desktop_9.8.7_amd64.zip' {
                            $status = '200 OK'
                            $body = [IO.File]::ReadAllBytes($zipPath)
                        }
                    }
                    $head = "HTTP/1.1 $status`r`n${extra}Content-Length: $($body.Length)`r`nConnection: close`r`n`r`n"
                    $headBytes = [Text.Encoding]::ASCII.GetBytes($head)
                    $stream.Write($headBytes, 0, $headBytes.Length)
                    if ($method -ne 'HEAD' -and $body.Length -gt 0) {
                        $stream.Write($body, 0, $body.Length)
                    }
                    $stream.Flush()
                } finally {
                    $client.Close()
                }
            }
        } catch { }
    }).AddArgument($listener).AddArgument($zipPath).AddArgument($sumPath).AddArgument($log)
    $handle = $ps.BeginInvoke()
    return @{ Listener = $listener; PowerShell = $ps; Handle = $handle; Log = $log; Url = "http://127.0.0.1:$port" }
}

$server = $null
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

    # Exercise direct releases/latest redirect resolution and EXE-to-ZIP fallback without api.github.com.
    Pack 'three'
    $server = Start-MockServer $zip "$zip.sha256"
    Remove-Item Env:FLOWMUX_INSTALL_FILE -ErrorAction SilentlyContinue
    $env:FLOWMUX_INSTALL_REPO_URL = $server.Url
    $problem = Install $target
    Assert ($problem -eq '') "redirect install with ZIP fallback $problem"
    Assert ((Get-Content (Join-Path $target 'Flowmux.exe')) -eq 'three') 'installed from redirected release'
    $requests = @($server.Log.ToArray())
    Assert ($requests -contains 'HEAD /releases/latest') 'resolved latest via HEAD redirect'

    Pack 'four'
    $env:FLOWMUX_INSTALL_VERSION = '9.8.7'
    $env:FLOWMUX_INSTALL_PACKAGE = 'zip'
    $beforeCount = $requests.Count
    $problem = Install $target
    Assert ($problem -eq '') "pinned version install $problem"
    Assert ((Get-Content (Join-Path $target 'Flowmux.exe')) -eq 'four') 'installed pinned version'
    $afterRequests = @($server.Log.ToArray())[$beforeCount..($server.Log.Count - 1)]
    Assert (-not ($afterRequests -contains 'HEAD /releases/latest')) 'skipped latest lookup for pinned version'

    $env:FLOWMUX_INSTALL_VERSION = '0.16.3'
    Remove-Item Env:FLOWMUX_INSTALL_PACKAGE -ErrorAction SilentlyContinue
    Assert ((Install $target) -match 'has no Windows package') 'reported missing Windows package on older release'
} finally {
    if ($server) {
        $server.Listener.Stop()
        $server.PowerShell.Dispose()
    }
    Remove-Item $link -ErrorAction SilentlyContinue
    Remove-Item $root, (Join-Path $PSScriptRoot 'test-install') -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item Env:FLOWMUX_INSTALL_FILE, Env:FLOWMUX_INSTALL_TOOLS, Env:FLOWMUX_INSTALL_DIR, Env:FLOWMUX_INSTALL_REPO_URL, Env:FLOWMUX_INSTALL_VERSION, Env:FLOWMUX_INSTALL_PACKAGE -ErrorAction SilentlyContinue
}
