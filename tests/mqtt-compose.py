"""Check the actual Compose interpolation without starting containers."""
import json
import os
from pathlib import Path
import subprocess
import unittest

REPO = Path(__file__).resolve().parents[1]


class MqttCompose(unittest.TestCase):
    def check_config(self, uri, port, **settings):
        env = dict(PATH=os.environ['PATH'], SQL_PASS='fixture', SHARED_SECRET='fixture',
                   HMDM_URL='https://example.test/hmdm-java21-5.41.1.1-os.war',
                   JWT_SECRETKEY='fixture', MQTT_ADMIN_PASSWORD='fixture', **settings)
        output = subprocess.check_output(
            ['docker', 'compose', '--env-file', '.env.example', 'config', '--format', 'json'],
            cwd=REPO, env=env)
        service = json.loads(output)['services']['hmdm']
        self.assertEqual(service['environment']['MQTT_SERVER_URI'], uri)
        self.assertIn((str(port), port), [(p['published'], p['target']) for p in service['ports']])

    def test_defaults(self):
        self.check_config('tcp://0.0.0.0:31000', 31000)
        self.check_config('tcp://0.0.0.0:31000', 31000, MQTT_PORT='', MQTT_SERVER_ADDRESS='')

    def test_embedded_port(self):
        self.check_config('tcp://0.0.0.0:32000', 32000, MQTT_PORT='32000')

    def test_external_address(self):
        self.check_config('ssl://broker.test:8883', 8883, MQTT_EXTERNAL='true',
                          MQTT_SERVER_ADDRESS='ssl://broker.test', MQTT_PORT='8883')

    def test_full_uri_override(self):
        self.check_config('wss://broker.test:443/mqtt', 31000, MQTT_EXTERNAL='true',
                          MQTT_SERVER_URI='wss://broker.test:443/mqtt',
                          MQTT_SERVER_ADDRESS='tcp://ignored.test')


if __name__ == '__main__':
    unittest.main()
