"""Exercise the entrypoint's context rendering and migration in a temporary Tomcat."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
import xml.etree.ElementTree as ET

REPO = Path(__file__).resolve().parents[1]
SCRIPT = (REPO / 'docker-entrypoint.sh').read_text()
RENDER = (SCRIPT[SCRIPT.index('xml_escape()'):SCRIPT.index('for DIR in')] +
          SCRIPT[SCRIPT.index('# USAGE_SCENARIO:'):SCRIPT.index('if [ "$INSTALL_LANGUAGE"')])


class MqttMigration(unittest.TestCase):
    def test_original_context(self):
        # Relevant parameters from 289a58b, before MQTT mode and JKS were introduced.
        original = '''<Context>
    <Parameter name="hash.secret" value="saved"/>
    <Parameter name="log4j.config" value="file:///usr/local/tomcat/work/log4j-hmdm.xml"/>
    <Parameter name="mqtt.server.uri" value="0.0.0.0:31000"/>
    <Parameter name="mqtt.auth" value="1"/>
</Context>'''
        for protocol, scheme in [('https', 'ssl'), ('http', 'tcp')]:
            with self.subTest(protocol=protocol), tempfile.TemporaryDirectory() as tmp:
                path = Path(tmp) / 'conf/Catalina/localhost/ROOT.xml'
                path.parent.mkdir(parents=True)
                path.write_text(original)
                env = dict(PATH=os.environ['PATH'], TOMCAT_DIR=tmp, BASE_DOMAIN='example.test',
                           PROTOCOL=protocol, HTTPS_PRIVKEY='key.pem', HTTPS_FULLCHAIN='chain.pem',
                           MQTT_ADMIN_PASSWORD='test&"<', JWT_SECRETKEY='test&>\\',
                           MQTT_SERVER_URI='tcp://replacement.test:32000')
                subprocess.run(['sh', '-ec', RENDER], env=env, check=True)
                params = {p.get('name'): p.get('value') for p in ET.parse(path).findall('Parameter')}
                self.assertEqual(params['mqtt.server.uri'], scheme + '://0.0.0.0:31000')
                self.assertEqual(params['mqtt.external'], '0')
                self.assertEqual(params['hash.secret'], 'saved')
                self.assertEqual(params['mqtt.admin.password'], env['MQTT_ADMIN_PASSWORD'])
                self.assertEqual(params['jwt.secretkey'], env['JWT_SECRETKEY'])
                self.assertIn('logback.config', params)
                self.assertEqual(params['ssl.pem.key.path'], '/etc/letsencrypt/live/example.test/key.pem')
                self.assertEqual(params['ssl.pem.cert.path'], '/etc/letsencrypt/live/example.test/chain.pem')
                self.assertIn('ssl.pem.config.path', params)
                self.assertEqual(path.stat().st_mode & 0o777, 0o600)
                before = path.read_bytes()
                env.update(MQTT_ADMIN_PASSWORD='changed', JWT_SECRETKEY='changed')
                subprocess.run(['sh', '-ec', RENDER], env=env, check=True)
                self.assertEqual(path.read_bytes(), before)

    def test_server_uri(self):
        for uri, external, protocol, expected in [
            (None, 'false', 'http', 'tcp://0.0.0.0:31000'),
            ('tcp://0.0.0.0', 'false', 'https', 'ssl://0.0.0.0:31000'),
            ('tcp://[::1]:32000', 'false', 'https', 'ssl://[::1]:32000'),
            ('ssl://broker.test:8883', 'true', 'https', 'ssl://broker.test:8883'),
            ('wss://[::1]/mqtt', 'true', 'https', 'wss://[::1]:31000/mqtt'),
        ]:
            with self.subTest(uri=uri), tempfile.TemporaryDirectory() as tmp:
                path = Path(tmp) / 'conf/Catalina/localhost/ROOT.xml'
                path.parent.mkdir(parents=True)
                env = dict(PATH=os.environ['PATH'], TOMCAT_DIR=tmp,
                           TEMPLATE_DIR=str(REPO / 'templates'), BASE_DOMAIN='example.test',
                           PROTOCOL=protocol, MQTT_EXTERNAL=external, MQTT_PORT='32123')
                if uri is not None:
                    env['MQTT_SERVER_URI'] = uri
                subprocess.run(['sh', '-ec', RENDER], env=env, check=True)
                param = ET.parse(path).find("Parameter[@name='mqtt.server.uri']")
                self.assertEqual(param.get('value'), expected)

    def check_context(self, mode, uri, protocol, expected, force=False):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'conf/Catalina/localhost/ROOT.xml'
            path.parent.mkdir(parents=True)
            path.write_text(f'''<Context>
    <Parameter name="mqtt.external" value="{mode}"/>
    <Parameter name="mqtt.server.uri" value="{uri}" override="false"/>
    <Parameter name="ssl.keystore.password" value="fixture"/>
    <Parameter name="ssl.keystore.path" value="old.jks"/>
    <Parameter name="custom" value="preserved"/>
</Context>''')
            env = dict(PATH=os.environ['PATH'], TOMCAT_DIR=tmp,
                       TEMPLATE_DIR=str(REPO / 'templates'), BASE_DOMAIN='example.test',
                       HTTPS_CERT_PATH='/certs', HTTPS_PRIVKEY='key.pem',
                       HTTPS_FULLCHAIN='chain.pem', PROTOCOL=protocol,
                       MQTT_EXTERNAL='1' if mode == '0' else '0',
                       MQTT_SERVER_URI='tcp://replacement.test:31000',
                       FORCE_RECONFIGURE='true' if force else 'false')

            def run():
                subprocess.run(['sh', '-ec', RENDER], env=env, check=True,
                               stdout=subprocess.DEVNULL)

            run()
            params = {p.get('name'): p for p in ET.parse(path).findall('Parameter')}
            self.assertEqual(params['mqtt.server.uri'].get('value'), expected)
            self.assertEqual(params['mqtt.external'].get('value'),
                             env['MQTT_EXTERNAL'] if force else mode)
            if not force:
                self.assertEqual(params['mqtt.server.uri'].get('override'), 'false')
                self.assertEqual(params['custom'].get('value'), 'preserved')
            self.assertFalse(any(k.startswith('ssl.keystore.') for k in params))
            self.assertEqual(params['ssl.pem.key.path'].get('value'), '/certs/key.pem')
            self.assertEqual(params['ssl.pem.cert.path'].get('value'), '/certs/chain.pem')
            self.assertIn('ssl.pem.config.path', params)
            before = path.read_bytes()
            env['FORCE_RECONFIGURE'] = 'false'
            run()
            self.assertEqual(path.read_bytes(), before)

    def test_persisted_settings(self):
        for mode, protocol, uri, expected in [
            ('1', 'https', 'tcp://broker.test:1883', 'tcp://broker.test:1883'),
            ('true', 'https', 'ssl://broker.test:8883', 'ssl://broker.test:8883'),
            ('0', 'https', 'tcp://[::1]:32000', 'ssl://[::1]:32000'),
            ('false', 'https', 'tcp://mdm.test:31001', 'ssl://mdm.test:31001'),
            ('0', 'http', 'tcp://localhost:31001', 'tcp://localhost:31001'),
            ('0', 'https', 'ssl://localhost:31001', 'ssl://localhost:31001'),
        ]:
            with self.subTest(mode=mode, protocol=protocol, uri=uri):
                self.check_context(mode, uri, protocol, expected)

    def test_force_reconfigure_uses_environment(self):
        self.check_context('1', 'ssl://broker.test:8883', 'https',
                           'ssl://replacement.test:31000', force=True)


if __name__ == '__main__':
    unittest.main()
