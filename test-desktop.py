# SPDX-License-Identifier: GPL-3.0-or-later
"""Check both locales and the desktop release required by the Pages installer."""
import json
import re
import sys
from pathlib import Path


def check_release(release):
    tag = release['tag_name']
    if not re.fullmatch(r'v\d+\.\d+\.\d+', tag) or release.get('draft') or release.get('prerelease'):
        raise ValueError('Expected a stable Flowmux release')
    version = tag[1:]
    if tuple(map(int, version.split('.'))) < (0, 17, 0):
        raise ValueError('Wait for flowmux-ai/flowmux#32 and its stable release before deploying')
    assets = {asset['name'] for asset in release['assets'] if asset['size'] > 0}
    for suffix in ('amd64.deb', 'arm64.deb', 'amd64.exe', 'amd64.zip', 'mac'):
        name = (f'flowmux-{version}-aarch64-apple-darwin.dmg' if suffix == 'mac'
                else f'flowmux-desktop_{version}_{suffix}')
        if name not in assets or name + '.sha256' not in assets:
            raise ValueError('Missing package or checksum: ' + name)
    # The Windows download button uses this fixed name.
    if 'Flowmux-Setup-x64.exe' not in assets:
        raise ValueError('Missing Flowmux-Setup-x64.exe')


if __name__ == '__main__':
    for file in (Path('index.html'), Path('ko/index.html')):
        page = file.read_text()
        assert 'GTK4' not in page and 'Windows x64' in page and '22.04' in page
        assert 'api.github.com' not in page
        assert page.count('irm https://flowmux.org/install.ps1 | iex') == 4
        assert page.count('releases/latest/download/Flowmux-Setup-x64.exe') == 3
        assert page.count('class="layer') == page.count('<li class="step') == 13
        for src in re.findall(r'(?:poster|src)="([^"]+)"', page):
            if not src.startswith('https://'):
                assert (file.parent / src).is_file(), src
    for script in (Path('install.ps1'), Path('install.sh')):
        text = script.read_text()
        assert 'api.github.com' not in text, f'{script} must not call api.github.com'
        assert text.isascii(), f'{script} must stay ASCII'
    if '--live' in sys.argv:
        check_release(json.load(sys.stdin))
    else:
        files = ['flowmux-0.17.0-aarch64-apple-darwin.dmg']
        files.extend('flowmux-desktop_0.17.0_' + x for x in
                     ('amd64.exe', 'amd64.zip', 'arm64.deb', 'amd64.deb'))
        release = dict(tag_name='v0.17.0', assets=[
            dict(name=name + suffix, size=10) for name in files for suffix in ('', '.sha256')
        ] + [dict(name='Flowmux-Setup-x64.exe', size=10)])
        check_release(release)
        for bad in [dict(release, tag_name='v0.16.3'), dict(release, prerelease=True),
                    dict(release, assets=release['assets'][:-1]),
                    dict(release, assets=release['assets'][:-2] + release['assets'][-1:])]:
            try:
                check_release(bad)
            except ValueError:
                continue
            raise AssertionError('Unsafe release selection')
    print('Desktop pages and release checks passed')
