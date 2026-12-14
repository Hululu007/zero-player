"""Package the Git index only; ignored local files can never enter the source ZIP."""
from pathlib import Path
import hashlib
import io
import re
import subprocess
import tempfile
from zipfile import ZipFile, ZIP_DEFLATED

ROOT = Path(__file__).resolve().parent.parent


def staged_files(tree):
    listing = subprocess.check_output(
        ['git', 'ls-tree', '-r', '-z', tree], cwd=ROOT
    ).decode('utf-8')
    forbidden = {'.tools', '.signing', '.git', 'build', 'artifacts', 'local.properties', 'key.properties'}
    files = []
    for entry in filter(None, listing.split('\0')):
        metadata, name = entry.split('\t', 1)
        mode, kind, object_id = metadata.split()
        path = Path(name)
        if any(part in forbidden for part in path.parts) or path.suffix in {'.jks', '.keystore', '.pem', '.p12'}:
            raise SystemExit('Forbidden local file in Git index: ' + name)
        if kind != 'blob' or mode not in {'100644', '100755'}:
            raise SystemExit('Unsupported non-regular source entry: ' + name)
        files.append((name, object_id))
    if not files:
        raise SystemExit('Stage reviewed source files with git add before packaging.')
    return files


def write_archive(target, files):
    # git archive applies checkout filters (including CRLF conversion). Read
    # immutable blobs in one batch so the ZIP contains the exact staged bytes.
    objects = '\n'.join(object_id for _, object_id in files) + '\n'
    batch = io.BytesIO(subprocess.check_output(
        ['git', 'cat-file', '--batch'], input=objects.encode('ascii'), cwd=ROOT,
    ))
    with ZipFile(target, 'w', ZIP_DEFLATED) as archive:
        for name, object_id in files:
            received, kind, length = batch.readline().decode('ascii').split()
            if received != object_id or kind != 'blob':
                raise RuntimeError('Unexpected Git object for ' + name)
            content = batch.read(int(length))
            if len(content) != int(length) or batch.read(1) != b'\n':
                raise RuntimeError('Incomplete Git object for ' + name)
            archive.writestr(name, content)


def verify_release(source, windows, android):
    """Reject mixed release inputs before creating any staging directories."""
    tree = subprocess.check_output(['git', 'write-tree'], cwd=ROOT, text=True).strip()
    files = dict(staged_files(tree))
    inputs = ['lib', 'android', 'windows', 'assets', 'pubspec.yaml', 'pubspec.lock',
              'LICENSE', 'NOTICE.md', 'README.md']
    # Staged edits are allowed. Only reject differences from the index.
    dirty = subprocess.check_output(['git', 'diff', '--name-only', '--', *inputs], cwd=ROOT)
    extra = subprocess.check_output(
        ['git', 'ls-files', '--others', '--exclude-standard', '--', *inputs], cwd=ROOT)
    if dirty or extra:
        raise SystemExit('Review and stage release inputs first:\n' +
                         (dirty + extra).decode('utf-8', errors='replace'))
    with ZipFile(source) as archive:
        if sorted(archive.namelist()) != sorted(files):
            raise SystemExit('Source ZIP file list differs from the reviewed index.')
        for name, expected in files.items():
            content = archive.read(name)
            digest = hashlib.new('sha256' if len(expected) == 64 else 'sha1')
            digest.update(f'blob {len(content)}\0'.encode('ascii'))
            digest.update(content)
            if digest.hexdigest() != expected:
                raise SystemExit('Rebuild source ZIP, stale file: ' + name)
        for name in ('README.md', 'LICENSE', 'NOTICE.md', 'pubspec.yaml'):
            if (ROOT / name).read_bytes() != archive.read(name):
                raise SystemExit('Release file differs from source ZIP: ' + name)
        declared = re.findall(r'^\s*-\s+(?:asset:\s*)?(assets/[^\s#]+)',
                              archive.read('pubspec.yaml').decode(), re.M)
        assets = set()
        for path in declared:
            if path.endswith('/'):
                assets.update(name for name in files if name.startswith(path)
                              and '/' not in name[len(path):])
            else:
                assets.add(path)
        if not assets:
            raise SystemExit('No bundled assets found in pubspec.yaml.')
        for name in assets:
            file = windows / 'data' / 'flutter_assets' / name
            if not file.is_file() or file.read_bytes() != archive.read(name):
                raise SystemExit('Rebuild Windows, missing or stale asset: ' + name)
        for package in android:
            prefix = ('base/' if package.suffix == '.aab' else '') + 'assets/flutter_assets/'
            with ZipFile(package) as built:
                for name in assets:
                    if prefix + name not in built.namelist() or built.read(prefix + name) != archive.read(name):
                        raise SystemExit(f'Rebuild {package.name}, missing or stale asset: {name}')


def main():
    # Freeze both file names and contents before reading the version or archiving.
    # ls-files alone lists staged names but archive.write would read worktree edits.
    tree = subprocess.check_output(['git', 'write-tree'], cwd=ROOT, text=True).strip()
    files = staged_files(tree)
    manifest = subprocess.check_output(
        ['git', 'show', tree + ':pubspec.yaml'], cwd=ROOT
    ).decode('utf-8')
    match = re.search(r'^version:\s*(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)(?:\+[^\s]+)?\s*$', manifest, re.M)
    if not match:
        raise SystemExit('Missing or invalid staged release version.')
    version = match[1]
    target = ROOT / 'artifacts/release' / version / ('zero-player-' + version + '-source.zip')
    target.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=target.parent, suffix='.zip.part', delete=False) as output:
        temporary = Path(output.name)
    try:
        write_archive(temporary, files)
        temporary.replace(target)
    finally:
        temporary.unlink(missing_ok=True)
    print(target)


if __name__ == '__main__':
    import sys
    if sys.argv[1:2] == ['--verify-release']:
        source, windows, *android = map(Path, sys.argv[2:])
        verify_release(source, windows, android)
    else:
        main()
