"""Check Flutter assets before staging a Windows, APK or AAB distribution."""
from pathlib import Path
from zipfile import ZipFile
import argparse
import hashlib

ROOT = Path(__file__).resolve().parent.parent
SUFFIXES = ('video.json', 'books.json', 'runtime.json', 'runtime.json.gz')
LEGACY = {
    'assets/source_candidates.json', 'assets/awesome_zhuiju_verified.json',
    'assets/source_audit.json', 'assets/source_precheck.json',
    'assets/tvbox_candidates.json', 'assets/catalogs/maccms/Site.json',
    'assets/catalogs/maccms/R18.json', 'assets/catalogs/books/verified.json',
    'assets/catalogs/books/website-sources.json',
}


def clean_cache(profile, *, tests=False):
    # flutter build bundle copies files into an existing output directory.
    # Only remove retired outputs. Never touch the source asset tree.
    folder = ROOT / ('build/unit_test_assets' if tests else 'build/flutter_assets')
    if not folder.exists():
        return
    if folder.resolve() != folder:
        raise SystemExit('Unexpected redirected bundle output')
    stale = LEGACY | {'assets/catalogs/books/legado/runtime.json' + ext
                      for ext in ('', '.gz')}
    if profile == 'green':
        stale.update('assets/channels/full.' + name for name in SUFFIXES)
    # Flutter's test cache can reuse a full manifest when only directory
    # contents change. Rebuild the manifest whenever switching test profiles.
    if tests:
        stale.update({'AssetManifest.bin', 'AssetManifest.json'})
    for name in stale:
        path = folder / name
        if path.is_file():
            if path.resolve() != path:
                raise SystemExit('Unexpected redirected asset: ' + name)
            path.unlink()


def check(profile, names, read):
    expected = {}
    for variant in (['green', 'full'] if profile == 'full' else ['green']):
        folder = ROOT / ('assets/channels' if variant == 'green' else 'build/channel-profiles')
        for suffix in SUFFIXES:
            filename = f'{variant}.{suffix}'
            expected['assets/channels/' + filename] = folder / filename
    actual = {name for name in names if name in LEGACY or name.startswith(
        ('assets/channels/', 'assets/catalogs/books/legado/', 'resources/'))}
    if actual != set(expected):
        raise SystemExit(f'Unexpected {profile} channel assets: {sorted(actual ^ set(expected))}')
    manifest = read('AssetManifest.bin')
    for name in LEGACY | {'assets/catalogs/books/legado/runtime.json'}:
        if name.encode() in manifest:
            raise SystemExit('Retired asset in Flutter manifest: ' + name)
    if profile == 'green' and b'assets/channels/full.' in manifest:
        raise SystemExit('Full assets in green Flutter manifest')
    for name, path in expected.items():
        if name.encode() not in manifest:
            raise SystemExit('Missing manifest entry: ' + name)
        if hashlib.sha256(path.read_bytes()).digest() != hashlib.sha256(read(name)).digest():
            raise SystemExit(f'Stale channel file: {name}')


def verify(profile, target):
    if target.is_dir():
        names = [p.relative_to(target).as_posix() for p in target.rglob('*') if p.is_file()]
        check(profile, names, lambda key: (target / key).read_bytes())
    else:
        prefix = ('base/' if target.suffix == '.aab' else '') + 'assets/flutter_assets/'
        with ZipFile(target) as archive:
            names = [n[len(prefix):] for n in archive.namelist() if n.startswith(prefix) and not n.endswith('/')]
            if len(names) != len(set(names)):
                raise SystemExit('Duplicate Flutter asset in ' + str(target))
            check(profile, names, lambda key: archive.read(prefix + key))
    print(f'Checked {profile} channel resources in {target}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('profile', choices=['green', 'full'])
    parser.add_argument('targets', type=Path, nargs='*')
    parser.add_argument('--clean-cache', action='store_true')
    parser.add_argument('--clean-test-cache', action='store_true')
    opts = parser.parse_args()
    if opts.clean_cache or opts.clean_test_cache:
        clean_cache(opts.profile, tests=opts.clean_test_cache)
    elif not opts.targets:
        parser.error('Specify a bundle directory or package')
    for package in opts.targets:
        verify(opts.profile, package)
