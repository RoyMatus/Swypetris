"""Offline delivery through the public plan, checkpoint and evidence commands."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from test_local_verification import PASSED_LOGS

CI = Path(__file__).resolve().parent
GATE = CI / 'local_verification.py'
CHECKPOINT = CI / 'verification_checkpoint.py'
TOOLS = ['whitespace', 'python', 'pester']
FULL = ['whitespace', 'source-inventory', 'python', 'pester', 'quality',
        'quality-reports', 'sonar', 'install-debug', 'launcher-smoke', 'android']


def write(path, data):
    path.write_text(json.dumps(data), encoding='utf-8')
    return path


def inventory(root):
    return {p.relative_to(root).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in root.rglob('*') if p.is_file()}


class DeliveryWorkflowTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temp.cleanup)
        cls.root = Path(temp.name)
        cls.first = cls.root / 'worker one'
        cls.second = cls.root / 'worker two'
        cls.first.mkdir()
        # A Windows environment round trip must not drop the empty Git value.
        # Ignore parent repository overrides and never modify the caller's environment.
        cls.env = {key: value for key, value in os.environ.items() if not key.upper().startswith('GIT_')}
        cls.env.update(GIT_CONFIG_NOSYSTEM='1', GIT_CONFIG_GLOBAL=os.devnull,
                       GIT_CONFIG_COUNT='1', GIT_CONFIG_KEY_0='credential.helper', GIT_CONFIG_VALUE_0='',
                       GIT_AUTHOR_DATE='2026-01-01T10:00:00Z', GIT_COMMITTER_DATE='2026-01-01T10:00:00Z')
        cls.git('init', '-q', '-b', 'main')
        refs = []
        for name in ('README.md', 'app/src/main/AndroidManifest.xml', 'tools/tests/Example.Tests.ps1'):
            path = cls.first / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b'fixture\n')
            cls.git('add', name)
            cls.git('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid',
                    'commit', '-qm', name)
            refs.append(cls.git('rev-parse', 'HEAD'))
        cls.earlier, cls.base, cls.head = refs
        cls.git('clone', '-q', '--no-hardlinks', '.', cls.second)

    @classmethod
    def git(cls, *args, cwd=None):
        return subprocess.check_output(['git', *args], cwd=cwd or cls.first, env=cls.env,
                                       stderr=subprocess.PIPE, text=True, timeout=30).strip()

    def tearDown(self):
        for root in (self.first, self.second):
            self.assertEqual(self.head, self.git('rev-parse', 'HEAD', cwd=root))
            self.assertEqual('', self.git('status', '--porcelain', cwd=root))

    def command(self, tool, action, *args, reject=None):
        result = subprocess.run([sys.executable, '-B', tool, action, *args], cwd=self.root, env=self.env,
                                capture_output=True, text=True, timeout=30)
        if reject:
            self.assertNotEqual(0, result.returncode)
            self.assertIn(reject, result.stderr)
        else:
            self.assertEqual(0, result.returncode, result.stderr)
            return json.loads(result.stdout) if result.stdout else None

    def gate(self, action, *args, base=None, reject=None):
        return self.command(GATE, action, '--root', self.second, '--head', self.head,
                            '--base', base or self.base, *args, reject=reject)

    def test_base_change_requires_explicit_full_even_for_full_selection(self):
        plan = self.gate('plan', base=self.earlier)
        self.assertEqual(FULL, plan['stages'])
        self.assertTrue(plan['requiresFull'])
        path = write(self.root / 'wrong-mode.json', dict(
            schema=1, head=self.head, base=self.earlier, platform='Windows', mode='PR',
            result='passed', selection=plan['selection']))
        self.gate('validate', '--evidence', path, base=self.earlier, reject='require explicit Full')

    def test_public_and_portable_metadata_cannot_replace_the_original(self):
        for kind, schema, error in (('swypetris-public-release', 2, 'schema'),
                                    ('task-summary', 1, 'scope mismatch')):
            with self.subTest(kind=kind):
                path = write(self.root / 'summary.json', dict(schema=schema, kind=kind, commit=self.head,
                             head=self.head, base=self.base, result='passed', gate='Full'))
                self.gate('validate', '--pr-number', '1', '--evidence', path, reject=error)

    def test_interruption_recovery_and_live_stage_boundaries(self):
        plan = self.gate('plan')
        self.assertEqual(TOOLS, plan['stages'])
        self.assertFalse(plan['requiresFull'])
        origin = self.root / 'interrupted'
        origin.mkdir()
        runtime = write(self.root / 'runtime.json', dict(python='3.12', powershell='7.5'))
        fingerprint = self.command(CHECKPOINT, 'fingerprint', '--root', self.first, '--head', self.head,
                                   '--base', self.base, '--mode', 'PR', '--runtime', runtime)
        fp = write(self.root / 'fingerprint.json', fingerprint)
        stage = dict(name='python', result='passed', log='python.log', durationSeconds=2.5)
        (origin / 'python.log').write_text(PASSED_LOGS['python'])
        store = origin / 'checkpoints/python'
        saved = self.command(CHECKPOINT, 'record', '--store', store, '--stage', 'python',
                             '--reports', origin, '--fingerprint', fp,
                             '--check', write(self.root / 'check.json', stage),
                             '--files', write(self.root / 'files.json', ['python.log']))
        before = inventory(origin)

        def resume(stage_name, dest, reject=None):
            return self.command(CHECKPOINT, 'reuse', '--root', self.second, '--stage', stage_name,
                                '--checkpoint', saved['checkpoint'], '--checkpoint-sha256', saved['checkpointSha256'],
                                '--fingerprint', fp, '--destination', dest, reject=reject)

        for name in ('sonar', 'install-debug', 'launcher-smoke', 'android'):
            with self.subTest(name=name):
                resume(name, self.root / name, 'eligible stage')
                self.assertFalse((self.root / name).exists())
        damaged = store / 'files/python.log'
        original = damaged.read_bytes()
        damaged.write_bytes(b'truncated')
        destination = self.root / 'recovered'
        resume('python', destination, 'altered checkpoint report')
        self.assertFalse(destination.exists())
        damaged.write_bytes(original)
        restored = resume('python', destination)
        self.assertEqual(2.5, restored['reuse']['originalDurationSeconds'])
        self.assertEqual(original, (destination / 'python.log').read_bytes())
        write(destination / 'fingerprint.json', fingerprint)
        (destination / 'whitespace.log').write_bytes(b'clean')
        checks = [dict(name='whitespace', result='passed', log='whitespace.log'), restored]
        doc = dict(schema=1, head=self.head, base=self.base, platform='Windows', mode='PR',
                   result='passed', checks=checks, selection=plan['selection'], files=inventory(destination))
        path = write(destination / 'evidence.json', doc)
        self.gate('validate', '--evidence', path, reject='out-of-order check')
        checks.append(dict(name='pester', result='passed', log='pester.log'))
        (destination / 'pester.log').write_text(PASSED_LOGS['pester'])
        doc['files'].update({'pester.log': inventory(destination)['pester.log']})
        write(path, doc)
        after = inventory(destination)
        self.gate('validate', '--evidence', path)
        resume('python', destination, 'already exists')
        self.assertEqual(after, inventory(destination))
        self.assertEqual(before, inventory(origin))
