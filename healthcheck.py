"""Check the local HMDM API and the initialized PostgreSQL database."""
import http.client
import json
import os
import subprocess
import sys


def check_api():
    # Tomcat keeps the internal HTTP connector enabled in both protocol modes.
    connection = http.client.HTTPConnection('127.0.0.1', 8080, timeout=3)
    try:
        connection.request('GET', '/rest/public/about', headers={'Accept': 'application/json'})
        response = connection.getresponse()
        if response.status != 200:
            sys.exit(f'HMDM version endpoint returned HTTP {response.status}')
        payload = json.loads(response.read(16384))
    except (OSError, http.client.HTTPException, ValueError):
        sys.exit('HMDM version endpoint unavailable or invalid')
    finally:
        connection.close()
    data = payload.get('data') if isinstance(payload, dict) else None
    version = data.get('version') if isinstance(data, dict) else None
    if not isinstance(version, str) or not version.strip() or payload.get('status') != 'OK':
        sys.exit('HMDM version endpoint did not report a ready application')


def check_database():
    env = os.environ
    try:
        result = subprocess.run(
            ['psql', '-XAtqw', '-h', env['SQL_HOST'], '-p', env.get('SQL_PORT') or '5432',
             '-U', env['SQL_USER'], '-d', env['SQL_BASE'],
             '-c', 'SELECT EXISTS (SELECT FROM public.settings)'],
            env={**env, 'PGPASSWORD': env['SQL_PASS']}, capture_output=True, timeout=4)
    except (KeyError, OSError, subprocess.TimeoutExpired):
        sys.exit('Cannot check HMDM database')
    if result.returncode or result.stdout.strip() != b't':
        sys.exit('HMDM database unavailable or missing settings')


if __name__ == '__main__':
    check_api()
    check_database()
