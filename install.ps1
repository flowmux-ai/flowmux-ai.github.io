# SPDX-License-Identifier: GPL-3.0-or-later
# Installs the latest Flowmux release for the current Windows user, then offers
# the tools it works with: Git, GitHub CLI and the claude, codex and agy agents.
#   irm https://flowmux.org/install.ps1 | iex
# Environment options:
#   FLOWMUX_INSTALL_VERSION  release such as 0.17.0 (default: latest)
#   FLOWMUX_INSTALL_DIR      folder for a first installation
#   FLOWMUX_INSTALL_PACKAGE  setup (default) or zip for a portable copy
#   FLOWMUX_INSTALL_YES=1    install the optional tools without asking
#   FLOWMUX_INSTALL_TOOLS=0  skip the optional tools
#   FLOWMUX_INSTALL_FILE     local setup EXE or ZIP next to its .sha256 (tests)
# Keep this file ASCII and compatible with Windows PowerShell 5.1.
& {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue' # Windows PowerShell downloads slowly with a progress bar.
    function Stop-Install($message) { throw "Flowmux installation stopped: $message" }
    $running = 'Flowmux is running, possibly in the background after Keep running. Open Flowmux, quit it and choose Stop agents, then run this command again. Nothing was changed.'

    if ($env:OS -ne 'Windows_NT') { Stop-Install 'this script is for Windows. On Linux and macOS use https://flowmux.org/install.sh.' }
    if (-not [Environment]::Is64BitOperatingSystem) { Stop-Install 'Flowmux needs 64-bit Windows.' }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $headers = @{ 'User-Agent' = 'flowmux-install' }
    $repoUrl = if ($env:FLOWMUX_INSTALL_REPO_URL) { $env:FLOWMUX_INSTALL_REPO_URL.TrimEnd('/') } else { 'https://github.com/flowmux-ai/flowmux' }
    $kind = if ($env:FLOWMUX_INSTALL_PACKAGE -eq 'zip') { 'zip' } else { 'exe' }
    $folder = if ($env:FLOWMUX_INSTALL_DIR) { $env:FLOWMUX_INSTALL_DIR.TrimEnd('\') }
    $namePattern = '^flowmux-desktop_(\d+\.\d+\.\d+)_amd64\.(exe|zip)$'

    function Get-ProxyForUrl($url) {
        $uri = [Uri]$url
        if ($uri.IsLoopback) { return $null }
        if ($uri.Scheme -eq 'https' -and $env:HTTPS_PROXY) { return $env:HTTPS_PROXY }
        if ($uri.Scheme -eq 'http' -and $env:HTTP_PROXY) { return $env:HTTP_PROXY }
        return $null
    }
    function Get-HttpStatus($errorRecord) {
        $ex = $errorRecord.Exception
        if ($ex -is [Management.Automation.MethodInvocationException] -and $ex.InnerException) {
            $ex = $ex.InnerException
        }
        if ($null -ne $ex -and $null -ne $ex.Response -and $null -ne $ex.Response.StatusCode) {
            return [int]$ex.Response.StatusCode
        }
        return 0
    }
    function Resolve-ReleaseTag($url) {
        $current = $url
        $method = 'HEAD'
        for ($hop = 0; $hop -lt 5; $hop++) {
            $request = [Net.HttpWebRequest]::Create($current)
            $request.Method = $method
            $request.AllowAutoRedirect = $false
            $request.UserAgent = $headers['User-Agent']
            $proxy = Get-ProxyForUrl $current
            if ($proxy) { $request.Proxy = New-Object Net.WebProxy($proxy) }
            $response = $null
            try {
                $response = $request.GetResponse()
            } catch {
                $ex = $_.Exception
                if ($ex -is [Management.Automation.MethodInvocationException] -and $ex.InnerException) {
                    $ex = $ex.InnerException
                }
                if ($null -ne $ex -and $ex.PSObject.Properties['Response'] -and $ex.Response) {
                    $response = $ex.Response
                } else {
                    Stop-Install "could not read $current ($($ex.Message))"
                }
            }
            try {
                $status = [int]$response.StatusCode
                $location = $response.Headers['Location']
                $finalUri = if ($response.ResponseUri) { $response.ResponseUri.AbsoluteUri } else { $current }
            } finally {
                $response.Close()
            }
            if ($status -eq 405 -and $method -eq 'HEAD') {
                $method = 'GET'
                continue
            }
            if ($status -ge 300 -and $status -lt 400 -and $location) {
                $next = (New-Object Uri -ArgumentList @([Uri]$current, [string]$location)).AbsoluteUri
                if ($next -match '/releases/tag/(v(\d+\.\d+\.\d+))(?:[?#].*)?$') {
                    return @{ Tag = $Matches[1]; Version = $Matches[2] }
                }
                $current = $next
                continue
            }
            if ($status -ge 200 -and $status -lt 300) {
                if ($finalUri -match '/releases/tag/(v(\d+\.\d+\.\d+))(?:[?#].*)?$') {
                    return @{ Tag = $Matches[1]; Version = $Matches[2] }
                }
                Stop-Install "could not determine the latest Flowmux release from $url (got $finalUri)"
            }
            Stop-Install "could not read $current (HTTP $status)"
        }
        Stop-Install "too many redirects while reading $url"
    }
    function Save-ReleaseFile($url, $destination, [switch]$AllowNotFound) {
        $request = @{ Uri = $url; OutFile = $destination; Headers = $headers; UseBasicParsing = $true }
        $proxy = Get-ProxyForUrl $url
        if ($proxy) { $request.Proxy = $proxy }
        try {
            Invoke-WebRequest @request
            return $true
        } catch {
            if ($AllowNotFound -and (Get-HttpStatus $_) -eq 404) {
                Remove-Item -LiteralPath $destination -Force -ErrorAction SilentlyContinue
                return $false
            }
            Stop-Install "could not download $url ($($_.Exception.Message))"
        }
    }

    function Confirm-Step($question) {
        if ($env:FLOWMUX_INSTALL_YES -eq '1') { return $true }
        if (-not [Environment]::UserInteractive) { return $false }
        try { return (Read-Host "$question [y/N]") -match '^\s*(y|yes)\s*$' } catch { return $false }
    }
    function Test-Tool($name) { [bool](Get-Command $name -CommandType Application -ErrorAction Ignore) }
    function Update-SessionPath {
        $env:PATH = (@([Environment]::GetEnvironmentVariable('Path', 'Machine'), [Environment]::GetEnvironmentVariable('Path', 'User')) |
            Where-Object { $_ }) -join ';'
    }
    function Test-FlowmuxRunning($folder) {
        $prefix = $folder.TrimEnd('\') + '\'
        [bool](Get-CimInstance Win32_Process -ErrorAction Ignore | Where-Object {
            $_.ExecutablePath -and $_.ExecutablePath.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)
        })
    }

    $temp = Join-Path ([IO.Path]::GetTempPath()) ('flowmux-install-' + [guid]::NewGuid())
    New-Item -ItemType Directory $temp | Out-Null
    try {
        # 1. Choose the release package.
        if ($env:FLOWMUX_INSTALL_FILE) {
            $package = (Resolve-Path -LiteralPath $env:FLOWMUX_INSTALL_FILE).Path
            if ((Split-Path -Leaf $package) -notmatch $namePattern) { Stop-Install "unexpected package name $package" }
            $version = $Matches[1]; $kind = $Matches[2]
            $digest = "$package.sha256"
        } else {
            if ($env:FLOWMUX_INSTALL_VERSION) {
                if ($env:FLOWMUX_INSTALL_VERSION.Trim() -notmatch '^v?(\d+\.\d+\.\d+)$') {
                    Stop-Install "invalid release version '$($env:FLOWMUX_INSTALL_VERSION)'."
                }
                $version = $Matches[1]
                $tag = "v$version"
            } else {
                Write-Host 'Looking up the Flowmux release...'
                $resolved = Resolve-ReleaseTag "$repoUrl/releases/latest"
                $tag = $resolved.Tag
                $version = $resolved.Version
            }
            $releaseBase = "$repoUrl/releases/download/$tag"
            $assetName = "flowmux-desktop_${version}_amd64.$kind"
            $package = Join-Path $temp $assetName
            $digest = "$package.sha256"
            if (-not (Save-ReleaseFile "$releaseBase/$assetName.sha256" $digest -AllowNotFound)) {
                if ($kind -eq 'exe') {
                    $kind = 'zip'
                    $assetName = "flowmux-desktop_${version}_amd64.zip"
                    $package = Join-Path $temp $assetName
                    $digest = "$package.sha256"
                    if (-not (Save-ReleaseFile "$releaseBase/$assetName.sha256" $digest -AllowNotFound)) {
                        Stop-Install "release $tag has no Windows package. Windows builds start with Flowmux 0.17.0."
                    }
                    Write-Host 'This release has no setup EXE. Installing the portable ZIP instead.'
                } else {
                    Stop-Install "release $tag has no Windows package. Windows builds start with Flowmux 0.17.0."
                }
            }
            Write-Host "Downloading Flowmux $version..."
            if (-not (Save-ReleaseFile "$releaseBase/$assetName" $package -AllowNotFound)) {
                Stop-Install "release $tag has no downloadable $assetName."
            }
        }

        # 2. Verify it.
        if (-not (Test-Path -LiteralPath $digest)) { Stop-Install "missing checksum $digest" }
        $expected = ((Get-Content -LiteralPath $digest -Raw).Trim() -split '\s+')[0]
        $actual = (Get-FileHash -LiteralPath $package -Algorithm SHA256).Hash
        if ($expected -notmatch '^[0-9a-fA-F]{64}$' -or $actual -ne $expected.ToUpperInvariant()) {
            Stop-Install 'the SHA-256 checksum does not match. Nothing was installed.'
        }
        Write-Host 'Verified the SHA-256 checksum.'

        # 3. Install it.
        if ($kind -eq 'exe') {
            $signature = Get-AuthenticodeSignature -LiteralPath $package
            if ($signature.Status -eq 'Valid') {
                Write-Host "Verified the signature of $($signature.SignerCertificate.GetNameInfo('SimpleName', $false))."
            } elseif ($signature.Status -eq 'NotSigned') {
                Write-Warning 'This build has no publisher signature. Windows may ask before running it.'
            } else {
                Stop-Install "the installer signature is $($signature.Status). Nothing was installed."
            }
            Write-Host "Installing Flowmux $version for $env:USERNAME..."
            $arguments = '/SILENT /SUPPRESSMSGBOXES /NORESTART /NOCLOSEAPPLICATIONS'
            if ($folder) { $arguments += ' /DIR="' + $folder + '"' }
            $process = Start-Process -FilePath $package -ArgumentList $arguments -Wait -PassThru
            switch ($process.ExitCode) {
                0 { }
                7 { Stop-Install $running }
                default { Stop-Install "setup exited with code $($process.ExitCode)." }
            }
        } else {
            $target = if ($folder) { $folder } else { Join-Path $env:LOCALAPPDATA 'Programs\Flowmux' }
            # The whole folder is replaced below, so never accept one that holds anything else.
            if ((Test-Path -LiteralPath $target) -and -not (Test-Path -LiteralPath (Join-Path $target 'Flowmux.exe')) -and
                (Get-ChildItem -LiteralPath $target -Force | Select-Object -First 1)) {
                Stop-Install "$target is not empty and has no Flowmux.exe. Choose a new folder. Nothing was changed."
            }
            if (Test-FlowmuxRunning $target) { Stop-Install $running }
            Write-Host "Installing the portable Flowmux $version in $target..."
            $unpacked = Join-Path $temp 'unpacked'
            Expand-Archive -LiteralPath $package -DestinationPath $unpacked
            $source = Join-Path $unpacked 'Flowmux-win32-x64'
            if (-not (Test-Path -LiteralPath (Join-Path $source 'Flowmux.exe'))) { Stop-Install 'the ZIP has no Flowmux-win32-x64\Flowmux.exe.' }
            # Replace the whole application folder so no file from an older version stays behind.
            # The profile lives in %APPDATA%\flowmux-desktop and is not touched.
            $staged = "$target.new-$PID"
            New-Item -ItemType Directory -Force (Split-Path $target) | Out-Null
            Copy-Item -LiteralPath $source -Destination $staged -Recurse # Move-Item cannot move a folder to another drive.
            if (Test-Path -LiteralPath $target) {
                $old = "$target.old-$PID"
                try { Move-Item -LiteralPath $target -Destination $old } catch { Remove-Item -LiteralPath $staged -Recurse -Force; Stop-Install $running }
                Move-Item -LiteralPath $staged -Destination $target
                Remove-Item -LiteralPath $old -Recurse -Force -ErrorAction SilentlyContinue
            } else {
                Move-Item -LiteralPath $staged -Destination $target
            }
            $link = (New-Object -ComObject WScript.Shell).CreateShortcut((Join-Path ([Environment]::GetFolderPath('Programs')) 'Flowmux.lnk'))
            $link.TargetPath = Join-Path $target 'Flowmux.exe'
            $link.WorkingDirectory = [Environment]::GetFolderPath('MyDocuments')
            $link.Save()
        }
        Write-Host "Installed Flowmux $version."

        # 4. Offer the tools Flowmux works with. None of them is required to start it.
        if ($env:FLOWMUX_INSTALL_TOOLS -ne '0') {
            Update-SessionPath
            $tools = @(
                @{ Command = 'git'; Name = 'Git'; Id = 'Git.Git'; Why = 'worktrees, file history and review' }
                @{ Command = 'gh'; Name = 'GitHub CLI'; Id = 'GitHub.cli'; Why = 'pull request links and summaries' }
            )
            $winget = Test-Tool 'winget'
            foreach ($tool in $tools) {
                if (Test-Tool $tool.Command) { Write-Host "  $($tool.Command) is ready"; continue }
                if (-not $winget) { Write-Host "  $($tool.Name) is missing. Install it for $($tool.Why): winget is unavailable, see https://winget.run/pkg/$($tool.Id.Replace('.', '/'))"; continue }
                if (-not (Confirm-Step "Install $($tool.Name) for $($tool.Why) with winget?")) { continue }
                & winget install --id $tool.Id --exact --source winget --silent --accept-package-agreements --accept-source-agreements | Out-Host
                if ($LASTEXITCODE -ne 0) { Write-Warning "winget could not install $($tool.Name) (exit code $LASTEXITCODE)." }
                Update-SessionPath
            }
            # The agent setup ships with the release so that it matches the app.
            $agents = if ($env:FLOWMUX_INSTALL_AGENTS_SCRIPT) { $env:FLOWMUX_INSTALL_AGENTS_SCRIPT } else {
                $file = Join-Path $temp 'install-windows-agents.ps1'
                $agentUrl = "https://raw.githubusercontent.com/flowmux-ai/flowmux/v$version/scripts/install-windows-agents.ps1"
                $agentRequest = @{ Uri = $agentUrl; OutFile = $file; Headers = $headers; UseBasicParsing = $true }
                $agentProxy = Get-ProxyForUrl $agentUrl
                if ($agentProxy) { $agentRequest.Proxy = $agentProxy }
                try {
                    Invoke-WebRequest @agentRequest
                    $file
                } catch { Write-Warning "Could not download the agent setup for $version. Install Claude Code, Codex or Antigravity from their websites." }
            }
            if ($agents) {
                $options = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $agents)
                if ($env:FLOWMUX_INSTALL_YES -eq '1') { $options += '-Yes' }
                & powershell.exe @options | Out-Host
            }
        }
        Write-Host 'Open Flowmux from the Start menu. Open a new terminal to use newly installed commands.'
    } finally {
        Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
    }
}
