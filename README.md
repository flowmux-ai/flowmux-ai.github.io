# flowmux website

Static landing page for [flowmux](https://github.com/flowmux-ai/flowmux).

## Local preview

```sh
python3 -m http.server 4173
```

Open `http://localhost:4173`.

## Installer

`install.sh` is the POSIX shell installer served at
`https://flowmux.org/install.sh`. It resolves the latest flowmux GitHub
Release and verifies the selected asset's SHA-256 before installation:

- Ubuntu 22.04+ on amd64 and arm64 uses the matching `flowmux-desktop_VERSION_ARCH.deb`.
- macOS on Apple Silicon verifies the DMG and application, requests confirmation and installs the self-contained app under `~/Applications`. Add `~/.local/bin` to PATH for CLI links. Override the directories with `FLOWMUX_MACOS_APP_DIR` and `FLOWMUX_MACOS_BIN_DIR`.
- Windows x64 users can download the setup EXE or extract the full portable ZIP from Releases.

Merge this change after flowmux-ai/flowmux#32 has shipped as a stable 0.17.0 or newer release. Pages checks the live asset names and digests before deploying. Keep prior GTK data until the supported workspaces, settings and recent output have been checked. Signing availability and upgrade instructions are in the [desktop guide](https://github.com/flowmux-ai/flowmux/blob/main/docs/setup.md).

Run its isolated command-flow test with:

```sh
./test-install.sh
```

The installer sends no flowmux telemetry. GitHub maintains an aggregate count
for each downloaded release asset; it is a download count, not a unique-user
or successful-install count. Query all `.deb` counts with:

```sh
gh api repos/flowmux-ai/flowmux/releases --paginate \
  --jq '.[] | .tag_name as $tag | .assets[] | select(.name | endswith("_amd64.deb")) | [$tag, .name, .download_count] | @tsv'
```

## Install count

The homepage's “Downloads to date” counter sums program asset downloads across
all GitHub Releases, excluding checksums and images. Updates and repeat downloads
count; unique users and install success are not measured.

GitHub Actions collects all pages using the authenticated API and embeds the count
and actual collection time in the deployed HTML. The daily schedule is 08:00 KST
(23:00 UTC); pushes and manual deployments also refresh the snapshot. Scheduled
runs can be delayed, so “Last counted” shows the actual time in KST. Browsers do
not call the GitHub API. A failed API request or invalid count stops deployment,
leaving the previous published count and timestamp available.

Check asset filtering, KST timestamps, and failure handling with:

```sh
python3 test-install-count.py
```

## Deployment

Pushes to `main` deploy to GitHub Pages through `.github/workflows/pages.yml`.
The workflow tests the installer before publishing it. The production URL is
`https://flowmux.org/`.
