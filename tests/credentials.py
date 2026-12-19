"""Check startup through context rendering with isolated, synthetic credentials."""
import os
from pathlib import Path
import secrets
import subprocess
import tempfile
import unittest
import xml.etree.ElementTree as ET

REPO = Path(__file__).resolve().parents[1]
KEYS = {'SQL_PASS': 'JDBC.password', 'SHARED_SECRET': 'hash.secret',
        'JWT_SECRETKEY': 'jwt.secretkey', 'MQTT_ADMIN_PASSWORD': 'mqtt.admin.password'}


class Credentials(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name)
        self.xml = self.base / 'tomcat/conf/Catalina/localhost/ROOT.xml'
        self.marker = self.base / 'war-started'
        (self.base / 'templates').symlink_to(REPO / 'templates')
        helper = self.base / 'update-web-app-docker.sh'
        helper.write_text('#!/bin/sh\ntouch "$HMDM_DIR_MARKER"\n')
        helper.chmod(0o700)
        script = (REPO / 'docker-entrypoint.sh').read_text().split('if [ "$INSTALL_LANGUAGE"')[0]
        self.script = script.replace('/opt/hmdm', tmp.name).replace('/usr/local/tomcat', tmp.name + '/tomcat').replace('/var/lib/hmdm/mqtt', tmp.name + '/mqtt')
        self.env = dict(PATH=os.environ['PATH'], BASE_DOMAIN='example.test',
                        HMDM_URL='https://example.test/app.war', HMDM_DIR_MARKER=str(self.marker))
        self.env.update({key: secrets.token_hex(32) for key in KEYS})

    def start(self, env, missing=None):
        result = subprocess.run(['sh', '-ec', self.script], env=env, capture_output=True, text=True)
        if missing:
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(missing, result.stderr)
            self.assertFalse(self.marker.exists())
            self.assertFalse(self.xml.exists())
            return
        self.assertEqual(result.returncode, 0, result.stderr)
        return {p.get('name'): p.get('value') for p in ET.parse(self.xml).findall('Parameter')}

    def test_private_context_and_unchanged_restart(self):
        self.start(self.env)
        self.assertEqual(self.xml.stat().st_mode & 0o777, 0o600)
        self.xml.chmod(0o644)
        inode = self.xml.stat().st_ino
        self.start(self.env)
        self.assertEqual(self.xml.stat().st_mode & 0o777, 0o600)
        self.assertEqual(self.xml.stat().st_ino, inode)

    def test_failed_render_and_retry(self):
        invalid = dict(self.env, SQL_PASS='invalid\nvalue', FORCE_RECONFIGURE='true')
        for existing in (False, True):
            result = subprocess.run(['sh', '-ec', self.script], env=invalid, capture_output=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(list(self.xml.parent.iterdir()), [self.xml] if existing else [])
            if existing:
                self.assertTrue(self.xml.read_bytes() == before)
            self.start(self.env)
            before = self.xml.read_bytes()
        self.start(dict(self.env, FORCE_RECONFIGURE='true', SQL_PASS='updated'))
        self.assertEqual(self.xml.stat().st_mode & 0o777, 0o600)
        self.assertIn(b'value="updated"', self.xml.read_bytes())

    def test_failed_migration_preserves_original(self):
        self.xml.parent.mkdir(parents=True)
        original = b'<Context>\n<Parameter name="log4j.config" value="old"/>\n<Parameter name="mqtt.server.uri" value="host:31000"/>\n'
        self.xml.write_bytes(original)
        result = subprocess.run(['sh', '-ec', self.script], env=self.env, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.xml.read_bytes(), original)
        self.assertEqual(list(self.xml.parent.iterdir()), [self.xml])

    def test_empty_context_requires_explicit_recovery(self):
        self.xml.parent.mkdir(parents=True)
        self.xml.touch()
        result = subprocess.run(['sh', '-ec', self.script], env=self.env, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b'Empty ROOT.xml', result.stderr)
        self.start(dict(self.env, FORCE_RECONFIGURE='true'))

    def test_database_readiness_uses_jdbc_port(self):
        script = (REPO / 'docker-entrypoint.sh').read_text()
        ready = script[script.index('# Waiting for the database'):script.index('# Avoid delays')]
        self.script += '\npsql() { printf "%s\\n" "$@" > "$HMDM_DIR_MARKER"; }\n' + ready
        for port, expected in [('5432', '5432'), ('5544', '5544'), ('', '5432')]:
            with self.subTest(port=port):
                params = self.start(dict(self.env, SQL_HOST='db.test', SQL_PORT=port,
                                         SQL_BASE='hmdm', FORCE_RECONFIGURE='true'))
                self.assertEqual(params['JDBC.url'], f'jdbc:postgresql://db.test:{expected}/hmdm')
                args = self.marker.read_text().splitlines()
                self.assertIn('-p', args)
                self.assertEqual(args[args.index('-p') + 1], expected)

    def test_required_before_war(self):
        for key in KEYS:
            for value in (None, ''):
                with self.subTest(key=key, value=value):
                    env = self.env.copy()
                    if value is None:
                        del env[key]
                    else:
                        env[key] = value
                    self.start(env, key)

    def test_optional_smtp_and_preserved_context(self):
        params = self.start(self.env)
        for key, name in KEYS.items():
            self.assertTrue(params[name] == self.env[key])
        for name in ('smtp.host', 'smtp.username', 'smtp.password', 'smtp.from'):
            self.assertFalse(params[name])
        before = self.xml.read_bytes()
        self.start(dict(self.env, SQL_PASS=secrets.token_hex(32)))
        self.assertTrue(self.xml.read_bytes() == before)

    def test_smtp(self):
        self.start(dict(self.env, SMTP_HOST='mail.example.test'), 'SMTP_USERNAME')
        self.start(dict(self.env, SMTP_USERNAME='sender@example.test'), 'SMTP_PASSWORD')
        self.start(dict(self.env, SMTP_PASSWORD=secrets.token_hex(12)), 'SMTP_USERNAME')
        env = dict(self.env, SMTP_USERNAME='sender@example.test', SMTP_PASSWORD=secrets.token_hex(12))
        params = self.start(env)
        self.assertEqual(params['smtp.host'], 'smtp.office365.com')
        self.assertEqual(params['smtp.starttls'], '1')
        self.assertEqual(params['smtp.port'], '587')
        self.assertEqual(params['smtp.ssl'], '0')
        self.assertEqual(params['smtp.ssl.protocols'], 'TLSv1.2')
        self.assertEqual(params['smtp.from'], env['SMTP_USERNAME'])
        self.assertTrue(params['smtp.password'] == env['SMTP_PASSWORD'])

    def test_smtp_overrides(self):
        params = self.start(dict(self.env, SMTP_USERNAME='sender@example.test',
                                 SMTP_PASSWORD=secrets.token_hex(12), SMTP_PORT='465',
                                 SMTP_SSL='1', SMTP_STARTTLS='0', SMTPSSL_VER='TLSv1.3'))
        self.assertEqual(params['smtp.starttls'], '0')
        self.assertEqual(params['smtp.port'], '465')
        self.assertEqual(params['smtp.ssl'], '1')
        self.assertEqual(params['smtp.ssl.protocols'], 'TLSv1.3')


if __name__ == '__main__':
    unittest.main()
