# SPDX-License-Identifier: GPL-3.0-or-later
# Installs the latest Flowmux for the current Windows user.
#   irm https://flowmux.org/install.ps1 | iex
# FLOWMUX_INSTALL_VERSION selects a release such as 0.17.0. FLOWMUX_INSTALL_DIR
# overrides the folder for a first installation. FLOWMUX_INSTALL_SETUP installs a
# local setup EXE next to its .sha256 file instead of downloading one (tests).
& {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue' # Windows PowerShell downloads slowly with a progress bar.
    function Stop-Install($message) { throw "Flowmux installation stopped: $message" }

    if ($env:OS -ne 'Windows_NT') { Stop-Install 'this script is for Windows. On Linux and macOS use https://flowmux.org/install.sh.' }
    if (-not [Environment]::Is64BitOperatingSystem) { Stop-Install 'Flowmux needs 64-bit Windows.' }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    $temp = Join-Path ([IO.Path]::GetTempPath()) ('flowmux-install-' + [guid]::NewGuid())
    New-Item -ItemType Directory $temp | Out-Null
    try {
        if ($env:FLOWMUX_INSTALL_SETUP) {
            $setup = (Resolve-Path -LiteralPath $env:FLOWMUX_INSTALL_SETUP).Path
            $digest = "$setup.sha256"
            if ((Split-Path -Leaf $setup) -notmatch '^flowmux-desktop_(\d+\.\d+\.\d+)_amd64\.exe$') { Stop-Install "unexpected setup name $setup" }
            $version = $Matches[1]
        } else {
            $api = 'https://api.github.com/repos/flowmux-ai/flowmux/releases/'
            $api += if ($env:FLOWMUX_INSTALL_VERSION) { 'tags/v' + $env:FLOWMUX_INSTALL_VERSION.TrimStart('v') } else { 'latest' }
            Write-Host 'Looking up the Flowmux release...'
            try { $release = Invoke-RestMethod -UseBasicParsing -Headers @{ 'User-Agent' = 'flowmux-install' } $api }
            catch { Stop-Install "could not read $api ($($_.Exception.Message))" }
            $asset = $release.assets | Where-Object { $_.name -match '^flowmux-desktop_(\d+\.\d+\.\d+)_amd64\.exe$' } | Select-Object -First 1
            if (-not $asset) { Stop-Install "release $($release.tag_name) has no Windows installer. Windows builds start with Flowmux 0.17.0." }
            $version = [regex]::Match($asset.name, '\d+\.\d+\.\d+').Value
            $sum = $release.assets | Where-Object { $_.name -eq "$($asset.name).sha256" } | Select-Object -First 1
            if (-not $sum) { Stop-Install "release $($release.tag_name) has no checksum for $($asset.name)." }
            $setup = Join-Path $temp $asset.name
            $digest = "$setup.sha256"
            Write-Host "Downloading Flowmux $version..."
            Invoke-WebRequest -UseBasicParsing -Headers @{ 'User-Agent' = 'flowmux-install' } $sum.browser_download_url -OutFile $digest
            Invoke-WebRequest -UseBasicParsing -Headers @{ 'User-Agent' = 'flowmux-install' } $asset.browser_download_url -OutFile $setup
        }

        if (-not (Test-Path -LiteralPath $digest)) { Stop-Install "missing checksum $digest" }
        $expected = ((Get-Content -LiteralPath $digest -Raw).Trim() -split '\s+')[0]
        $actual = (Get-FileHash -LiteralPath $setup -Algorithm SHA256).Hash
        if ($expected -notmatch '^[0-9a-fA-F]{64}$' -or $actual -ne $expected.ToUpperInvariant()) {
            Stop-Install 'the SHA-256 checksum does not match. Nothing was installed.'
        }
        $signature = Get-AuthenticodeSignature -LiteralPath $setup
        if ($signature.Status -eq 'Valid') {
            Write-Host "Verified the checksum and the signature of $($signature.SignerCertificate.GetNameInfo('SimpleName', $false))."
        } elseif ($signature.Status -eq 'NotSigned') {
            Write-Warning 'This build has no publisher signature. The SHA-256 checksum matched the release.'
        } else {
            Stop-Install "the installer signature is $($signature.Status). Nothing was installed."
        }

        Write-Host "Installing Flowmux $version for $env:USERNAME..."
        $arguments = '/SILENT /SUPPRESSMSGBOXES /NORESTART /NOCLOSEAPPLICATIONS'
        if ($env:FLOWMUX_INSTALL_DIR) { $arguments += ' /DIR="' + $env:FLOWMUX_INSTALL_DIR + '"' }
        $process = Start-Process -FilePath $setup -ArgumentList $arguments -Wait -PassThru
        switch ($process.ExitCode) {
            0 { Write-Host "Installed Flowmux $version. Open Flowmux from the Start menu." }
            7 { Stop-Install 'Flowmux is running, possibly in the background after Keep running. Open Flowmux, quit it and choose Stop agents, then run this command again. Nothing was changed.' }
            default { Stop-Install "setup exited with code $($process.ExitCode)." }
        }
    } finally {
        Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
    }
}
