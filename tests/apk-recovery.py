"""Run the real initialization block and SQL templates with a local wget stand-in."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[1]
SCRIPT = (REPO / 'docker-entrypoint.sh').read_text()
INIT = SCRIPT[SCRIPT.index('if [ "$INSTALL_LANGUAGE"'):SCRIPT.index('# HTTPS uses')]
APKS = ['hmdm-6.30-os.apk', 'pager-1.02.apk', 'phoneproxy-1.02.apk', 'LauncherRestarter-1.04.apk']


class ApkRecovery(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name)
        self.files = self.work / 'files'
        self.files.mkdir()
        self.sql = self.work / 'init.sql'
        wget = self.work / 'wget'
        wget.write_text('''#!/bin/sh
set -eu
while [ "$#" -gt 0 ]; do
    case "$1" in
        -O) output=$2; shift 2 ;;
        *) url=$1; shift ;;
    esac
done
name=${url##*/}
output=${output:-$name}
echo "$url" >> "$BASE_DIR/requests"
if [ "$name" = "$FAIL" ]; then
    if [ "$EMPTY" = yes ]; then
        : > "$output"
        exit 0
    fi
    printf partial > "$output"
    exit 4
fi
printf complete > "$output"
''')
        wget.chmod(0o700)

    def boot(self, lang, fail='', force='false', empty='no'):
        requests = self.work / 'requests'
        requests.write_text('')
        env = dict(PATH=f'{self.work}:{os.defpath}', BASE_DIR=str(self.work),
                   TEMPLATE_DIR=str(REPO / 'templates'), INSTALL_LANGUAGE=lang,
                   CLIENT_VERSION='6.30', HMDM_VARIANT='os', ADMIN_EMAIL='admin@example.test',
                   PUBLIC_BASE_URL='https://public.test', HMDM_URL='https://mirror.test/app.war',
                   FORCE_RECONFIGURE=force, FAIL=fail, EMPTY=empty)
        result = subprocess.run(['sh', '-ec', INIT], env=env, capture_output=True, text=True)
        self.assertEqual(result.returncode != 0, bool(fail), result.stderr)
        return requests.read_text().splitlines()

    def check_retry(self, lang):
        self.boot(lang, fail=APKS[1])
        self.assertFalse(self.sql.exists())
        self.assertEqual(list(self.files.iterdir()), [self.files / APKS[0]])
        self.assertEqual(self.boot(lang), ['https://h-mdm.com/files/' + n for n in APKS[1:]])
        for name in APKS:
            self.assertEqual((self.files / name).read_text(), 'complete')
            self.assertIn('https://public.test/files/' + name, self.sql.read_text())
        self.assertEqual(self.boot(lang), [])

    def test_english(self):
        self.check_retry('en')

    def test_russian(self):
        self.check_retry('ru')

    def test_empty_response_is_not_published(self):
        self.boot('en', fail=APKS[0], empty='yes')
        self.assertFalse(self.sql.exists())
        self.assertEqual(list(self.files.iterdir()), [])
        self.assertEqual(len(self.boot('en')), 4)

    def test_failed_force_keeps_previous_sql_and_existing_files(self):
        self.sql.write_text('previous')
        existing = self.files / APKS[0]
        existing.write_text('operator copy')
        self.boot('en', fail=APKS[1], force='true')
        self.assertEqual(self.sql.read_text(), 'previous')
        self.assertFalse((self.files / APKS[1]).exists())
        self.boot('en', force='true')
        self.assertEqual(existing.read_text(), 'operator copy')
        self.assertNotEqual(self.sql.read_text(), 'previous')


if __name__ == '__main__':
    unittest.main()
