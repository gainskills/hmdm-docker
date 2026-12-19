"""Run a copy of the interactive reset script against disposable data only."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'remove-all.sh'


class Reset(unittest.TestCase):
    def check_reset(self, answers, *, shutdown=0, cancelled=False, delete_certs=False):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            shutil.copy2(SCRIPT, root / SCRIPT.name)
            for name in ('docker', 'docker-compose'):
                stub = root / name
                stub.write_text('#!/bin/sh\necho "${0##*/} $*" > invocation\nexit "$SHUTDOWN"\n')
                stub.chmod(0o700)
            names = ('db', 'work', 'hmdm-config', 'letsencrypt', 'unrelated')
            for name in names:
                directory = root / 'volumes' / name
                directory.mkdir(parents=True)
                (directory / 'fixture').touch()
            (root / '.env').touch()
            result = subprocess.run(['bash', SCRIPT.name], cwd=root, input=answers,
                                    env={'PATH': f'{root}:{os.defpath}', 'SHUTDOWN': str(shutdown)},
                                    text=True, capture_output=True)
            if cancelled:
                self.assertFalse((root / 'invocation').exists())
            else:
                self.assertTrue((root / 'invocation').read_text().startswith('docker compose down '))
            self.assertEqual(result.returncode != 0, bool(shutdown), result.stderr)
            self.assertTrue((root / '.env').exists())
            for name in names:
                keep = bool(cancelled or shutdown or name == 'unrelated' or
                            (name == 'letsencrypt' and not delete_certs))
                self.assertEqual((root / 'volumes' / name).exists(), keep, name)

    def test_cancel(self):
        self.check_reset('no\n', cancelled=True)

    def test_keep_certificates(self):
        for reply in ('', 'n'):
            with self.subTest(reply=reply):
                self.check_reset('erase\n' + reply + '\n')

    def test_remove_certificates(self):
        self.check_reset('erase\ny\n', delete_certs=True)

    def test_failed_shutdown_preserves_every_directory(self):
        self.check_reset('erase\ny\n', shutdown=1)


if __name__ == '__main__':
    unittest.main()
