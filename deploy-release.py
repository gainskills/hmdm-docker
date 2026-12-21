"""Stage the selected WAR and JARs together, then atomically switch Tomcat's release."""
from pathlib import Path
import hashlib
import os
import re
import shutil
import stat
import sys
import tempfile
import zipfile


def checked_entries(archive):
    seen = set()
    for entry in archive.infolist():
        name = entry.filename
        parts = name.removesuffix('/').split('/')
        if (any(p in ('', '.', '..') for p in parts)
                or '\\' in name or entry.orig_filename != name
                or any(ord(ch) < 32 for ch in name)
                or re.match(r'^[A-Za-z]:', name)
                or stat.S_ISLNK(entry.external_attr >> 16)):
            raise ValueError('Unsafe ZIP path')
        if name in seen:
            raise ValueError('Duplicate ZIP entry')
        seen.add(name)
        yield entry, parts


def artifacts(archive):
    wars, jars, templates = [], [], []
    for entry, parts in checked_entries(archive):
        name = entry.filename
        if parts[0] != 'hmdm-install':
            raise ValueError('Expected hmdm-install/ at the ZIP root')
        if entry.is_dir():
            continue
        if re.fullmatch(r'hmdm-install/install/(sql/hmdm_init\.(en|ru)\.sql|emails/(en|ru)/[a-zA-Z0-9_-]+\.txt)', name):
            templates.append(entry)
        elif name.lower().endswith('.war'):
            if len(parts) != 2 or not name.endswith('.war'):
                raise ValueError('Expected hmdm-install/<release>.war')
            wars.append(entry)
        elif name.lower().endswith('.jar'):
            if len(parts) != 3 or parts[1] != 'lib' or not name.endswith('.jar'):
                raise ValueError('Expected hmdm-install/lib/<library>.jar')
            jars.append(entry)
    if len(wars) != 1 or not jars:
        raise ValueError('Expected one WAR and at least one shared JAR under hmdm-install/')
    return wars[0], jars, templates


def unpack(archive, entry, directory):
    target = directory / Path(entry.filename).name
    with archive.open(entry) as source, target.open('xb') as output:
        shutil.copyfileobj(source, output)
    with zipfile.ZipFile(target) as nested:
        has_content = False
        for member, _ in checked_entries(nested):
            if not member.is_dir() and member.file_size:
                has_content = True
        if not has_content or nested.testzip() is not None:
            raise ValueError('Empty or corrupt WAR/JAR in release ZIP')
    return target


def list_cache(cache):
    print('SHA256  BYTES  WAR OR STATUS')
    for path in sorted(cache.glob('*.zip')):
        if not re.fullmatch(r'[a-f0-9]{64}', path.stem) or path.is_symlink() or not path.is_file():
            continue
        try:
            with path.open('rb') as source:
                size = os.fstat(source.fileno()).st_size
                if hashlib.file_digest(source, 'sha256').hexdigest() != path.stem:
                    status = 'checksum mismatch'
                else:
                    source.seek(0)
                    with zipfile.ZipFile(source) as archive:
                        war, jars, _ = artifacts(archive)
                        status = f'{Path(war.filename).name} ({len(jars)} JARs)'
            print(f'{path.stem}  {size}  {status}')
        except (OSError, ValueError, zipfile.BadZipFile) as error:
            print(f'{path.stem}  -  unreadable release: {error}')


def deploy(archive_path, tomcat, cache_target=None):
    # Only the ZIP cache persists. Rebuild the release in the container on
    # every startup so modifications and obsolete libraries cannot carry over.
    releases = tomcat / 'hmdm-releases'
    releases.mkdir(exist_ok=True)
    current = tomcat / 'hmdm-current'
    stage = Path(tempfile.mkdtemp(prefix='release-', dir=releases))
    try:
        (stage / 'webapps').mkdir()
        (stage / 'lib').mkdir()
        with zipfile.ZipFile(archive_path) as archive:
            war, jars, templates = artifacts(archive)
            original = unpack(archive, war, stage)
            os.link(original, stage / 'webapps/ROOT.war')
            for jar in jars:
                unpack(archive, jar, stage / 'lib')
            for entry in templates:
                target = stage / Path(entry.filename).relative_to('hmdm-install')
                target.parent.mkdir(parents=True, exist_ok=True)
                with archive.open(entry) as source, target.open('xb') as output:
                    shutil.copyfileobj(source, output)
        # Publish a new download only after the entire release has staged.
        if cache_target is not None:
            archive_path.replace(cache_target)
        link = stage / 'activate'
        link.symlink_to(stage)
        link.replace(current)
    except Exception:
        shutil.rmtree(stage)
        raise

    print(f'Deployed {original.name} with {len(jars)} shared libraries')
    for old in releases.glob('release-*'):
        if old != stage and old.is_dir() and not old.is_symlink():
            shutil.rmtree(old)


if __name__ == '__main__':
    try:
        if sys.argv[1] == '--list-cache':
            list_cache(Path(sys.argv[2]))
        else:
            deploy(*map(Path, sys.argv[1:]))
    except (OSError, ValueError, RuntimeError, zipfile.BadZipFile) as error:
        sys.exit(f'Cannot deploy release ZIP: {error}')
