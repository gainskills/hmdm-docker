"""Prepare v7 first-run SQL and recovery emails. Only HMDM executes the SQL."""
import ipaddress
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from urllib.parse import urlsplit


def publish(target, data, mode=0o600):
    target.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=target.parent, delete=False) as output:
        tmp = Path(output.name)
        try:
            output.write(data)
            output.close()
            tmp.chmod(mode)
            tmp.replace(target)
        finally:
            tmp.unlink(missing_ok=True)


def prepare_emails(work, sources, language):
    # Prefer a customer file over the matching file in the release.
    files = {}
    for source in sources:
        for lang in ('en', 'ru'):
            for path in (source / 'emails' / lang).glob('*.txt'):
                files.setdefault((lang, path.name), path)
    for (lang, name), source in files.items():
        target = work / 'emails' / lang / name
        if not target.exists() or os.getenv('FORCE_RECONFIGURE') == 'true':
            publish(target, source.read_bytes())
    for name in ('recovery_subj.txt', 'recovery_body.txt'):
        if not (work / 'emails' / language / name).is_file():
            raise ValueError(f'Missing recovery template: emails/{language}/{name}')


def validate_device_uri(context):
    # Check the rendered value, including overrides preserved in ROOT.xml.
    device = context.find("Parameter[@name='mqtt.device.uri']")
    uri = device.get('value', '') if device is not None else ''
    if not uri:
        return  # The entrypoint checks the fallback mqtt.server.uri.
    try:
        endpoint = urlsplit(uri if '://' in uri else '//' + uri)
        host = (endpoint.hostname or '').rstrip('.').lower()
        if not host or endpoint.port == 0 or endpoint.username is not None:
            raise ValueError
    except ValueError:
        raise ValueError('Invalid MQTT_DEVICE_URI. Check mqtt.device.uri in ROOT.xml.') from None
    try:
        address = ipaddress.ip_address(host)
    except ValueError:
        local = re.fullmatch(r'(?:.*\.)?localhost|0(?:\.0){0,3}|127(?:\.\d+){0,3}', host)
    else:
        if address.version == 6 and address.ipv4_mapped:
            address = address.ipv4_mapped
        local = address.is_loopback or address.is_unspecified
    if local:
        raise ValueError('MQTT_DEVICE_URI must be reachable from Android. Check mqtt.device.uri in ROOT.xml.')


def validate_context(path):
    env = os.environ
    expected = {
        'JDBC.url': f"jdbc:postgresql://{env['SQL_HOST']}:{env['SQL_PORT']}/{env['SQL_BASE']}",
        'JDBC.username': env['SQL_USER'],
        'JDBC.password': env['SQL_PASS'],
    }
    context = ET.parse(path)
    validate_device_uri(context)
    for name, value in expected.items():
        params = context.findall(f"Parameter[@name='{name}']")
        if len(params) != 1 or params[0].get('value') != value:
            raise ValueError(f'Check {name} in ROOT.xml. Expected one entry matching the database environment.')


def database_is_new(tomcat):
    validate_context(tomcat / 'conf/Catalina/localhost/ROOT.xml')
    env = os.environ

    def query(sql):
        return subprocess.check_output(
            ['psql', '-XAtq', '-v', 'ON_ERROR_STOP=1', '-h', env['SQL_HOST'],
             '-p', env['SQL_PORT'], '-U', env['SQL_USER'], '-d', env['SQL_BASE'], '-c', sql],
            env={**env, 'PGPASSWORD': env['SQL_PASS']}, text=True).strip()

    # HMDM 7.04.5 checks the settings row count before executing sql.init.script.path.
    # An existing but unseeded schema may be a partial installation.
    state = query("""SELECT CASE
        WHEN to_regclass('settings') = to_regclass('public.settings') THEN 'schema'
        WHEN to_regclass('settings') IS NOT NULL THEN 'partial'
        WHEN EXISTS (SELECT FROM pg_tables WHERE schemaname = 'public') THEN 'partial'
        ELSE 'new' END""")
    if state == 'new':
        return True
    if state == 'schema' and query('SELECT EXISTS (SELECT FROM public.settings)') == 't':
        return False
    raise ValueError('Existing database has no HMDM settings. Check for incomplete initialization before retrying.')


def download(work, name, url):
    target = work / 'files' / name
    if target.is_file():
        if not target.stat().st_size:
            raise ValueError(f'Existing APK is empty: {name}')
        return
    with tempfile.NamedTemporaryFile(dir=target.parent, suffix='.part', delete=False) as output:
        tmp = Path(output.name)
    try:
        result = subprocess.run([
            'wget', '-q', '--dns-timeout=10', '--connect-timeout=10', '--read-timeout=60',
            '--tries=3', '--waitretry=5', '-O', str(tmp), url,
        ], capture_output=True)
        if result.returncode:
            raise ValueError(f'APK download failed for {name} (wget exit {result.returncode}). '
                             'Check the APK path on the HMDM_URL host.')
        if not tmp.stat().st_size:
            raise ValueError(f'Empty APK download: {name}')
        # Inspect the staged Android manifest before publishing the file.
        result = subprocess.run(['aapt', 'dump', 'badging', str(tmp)], capture_output=True)
        if result.returncode or not re.search(rb"^package: name='[^']+'", result.stdout, re.MULTILINE):
            raise ValueError(f'Invalid APK download: {name} (aapt could not read package metadata)')
        tmp.chmod(0o644)
        tmp.replace(target)
    finally:
        tmp.unlink(missing_ok=True)


def prepare_sql(work, sources, language, launcher_package='com.hmdm.launcher'):
    target = work / 'init.sql'
    if (work / 'initialized').exists():
        raise ValueError('The work volume was initialized previously but the database is empty. Check the mounts.')
    if target.exists():
        if not target.is_file() or not target.stat().st_size:
            raise ValueError('Empty saved init.sql. Review the work volume before retrying.')
        return
    path = Path('sql') / f'hmdm_init.{language}.sql'
    source = next((base / path for base in sources if (base / path).is_file()), None)
    if source is None:
        raise ValueError(f'Missing {path} in customer overrides and release ZIP')
    sql = source.read_text(encoding='utf-8')
    if not sql.strip():
        raise ValueError(f'Empty SQL template: {path}')
    if not re.fullmatch(r'[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)+', launcher_package):
        raise ValueError('Invalid launcher.package in ROOT.xml')
    # Keep custom SQL literals intact. The release uses these two exact values.
    sql = sql.replace("'com.hmdm.launcher'", f"'{launcher_package}'")
    sql = sql.replace("'com.hmdm.launcher.AdminReceiver'", f"'{launcher_package}.AdminReceiver'")
    env = os.environ
    version, variant = env['CLIENT_VERSION'], env['HMDM_VARIANT']
    if not all(re.fullmatch(r'[A-Za-z0-9_.-]+', v) for v in (version, variant)):
        raise ValueError('Invalid launcher version or variant')
    # Both the official and legacy customer templates use quoted SQL literals.
    tokens = {'_ADMIN_EMAIL_': env['ADMIN_EMAIL'], '_HMDM_VERSION_': version,
              '_HMDM_APK_': f'hmdm-{version}-{variant}.apk',
              '_HMDM_CLIENT_VERSION_': version, '_HMDM_VARIANT_': variant,
              '_LAUNCHER_PACKAGE_': launcher_package,
              '_WEB_PROTOCOL_': env['PROTOCOL'], '_BASE_DOMAIN_': env['BASE_DOMAIN']}
    sql = re.sub('|'.join(tokens), lambda m: tokens[m[0]].replace("'", "''"), sql)

    release = urlsplit(env['HMDM_URL'])
    if release.scheme not in ('https', 'http') or not release.hostname or release.username is not None:
        raise ValueError('Use an HTTP(S) HMDM_URL without embedded credentials.')
    origin = f'{release.scheme}://{release.netloc}'
    public = env['PUBLIC_BASE_URL'].rstrip('/').replace("'", "''")
    downloads = {}

    def apk_link(match):
        literal = match[0]
        if not literal.startswith(("'https://", "'http://")):
            return literal
        path = urlsplit(literal[1:-1].replace("''", "'")).path
        name = path.rsplit('/', 1)[-1]
        if not name.lower().endswith('.apk'):
            return literal
        if not re.fullmatch(r'[A-Za-z0-9_.+-]+', name):
            raise ValueError('Invalid APK filename in SQL.')
        if downloads.setdefault(name, path) != path:
            raise ValueError(f'Conflicting SQL download URLs for {name}. Use distinct APK filenames.')
        return f"'{public}/files/{name}'"

    # Skip disabled rows. Publish the device links only after all downloads succeed.
    sql = re.sub(r"--[^\n]*|/\*.*?\*/|'(?:''|[^'])*'", apk_link, sql, flags=re.DOTALL)
    print(f'Preparing first-run SQL from {source}', flush=True)
    for name, path in downloads.items():
        download(work, name, origin + path)
    publish(target, sql.encode('utf-8'))
    print(f'Prepared first-run SQL from {source}')


def main(tomcat, overrides):
    lang = os.environ['INSTALL_LANGUAGE']
    if lang not in ('en', 'ru'):
        raise ValueError('INSTALL_LANGUAGE must be en or ru')
    sources = (overrides, tomcat / 'hmdm-current/install',
               Path(__file__).resolve().parent / 'templates')
    work = tomcat / 'work'
    fresh = database_is_new(tomcat)
    prepare_emails(work, sources, lang)
    if fresh:
        context = ET.parse(tomcat / 'conf/Catalina/localhost/ROOT.xml')
        param = context.find("Parameter[@name='launcher.package']")
        package = param.get('value') if param is not None else 'com.hmdm.launcher'
        if os.getenv('LAUNCHER_PACKAGE') and os.environ['LAUNCHER_PACKAGE'] != package:
            raise ValueError('LAUNCHER_PACKAGE differs from saved launcher.package. Check ROOT.xml before initialization.')
        prepare_sql(work, sources, lang, package)
    else:
        print('Database already initialized. Skipping SQL and APK preparation.')


if __name__ == '__main__':
    try:
        if sys.argv[1] in ('--check-context', '--check-jdbc'):
            validate_context(Path(sys.argv[2]))
        else:
            main(Path(sys.argv[1]), Path(sys.argv[2]))
    except (OSError, ValueError, ET.ParseError, subprocess.CalledProcessError) as error:
        sys.exit(f'Cannot prepare v7 templates: {error}')
