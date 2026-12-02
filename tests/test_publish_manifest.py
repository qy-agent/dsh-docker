import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


REPOSITORY = Path(__file__).resolve().parents[1]


class PublishManifestTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='dsh-publish-test-')
        self.addCleanup(self.temporary.cleanup)
        root = Path(self.temporary.name)
        self.calls = root / 'docker-calls.jsonl'
        docker = root / 'docker'
        docker.write_text(
            '#!/usr/bin/env python3\n'
            'import json, os, sys\n'
            'with open(os.environ["DSH_TEST_DOCKER_CALLS"], "a") as output:\n'
            '    output.write(json.dumps(sys.argv[1:]) + "\\n")\n'
        )
        docker.chmod(0o755)
        self.image = 'ghcr.io/example/dsh-docker'
        self.amd64 = 'sha256:' + 'a' * 64
        self.arm64 = 'sha256:' + 'b' * 64
        self.environment = {
            **os.environ,
            'PATH': str(root) + os.pathsep + os.environ['PATH'],
            'DSH_TEST_DOCKER_CALLS': str(self.calls),
            'DSH_PUBLISH_IMAGE': self.image,
            'DSH_PUBLISH_TAGS': f'{self.image}:latest\n{self.image}:sha-test\n',
            'DSH_AMD64_DIGEST': self.amd64,
            'DSH_ARM64_DIGEST': self.arm64,
        }

    def run_publication(self, **overrides):
        return subprocess.run(
            ['bash', str(REPOSITORY / 'scripts' / 'publish-manifest.sh')],
            env={**self.environment, **overrides},
            capture_output=True, text=True, timeout=10,
        )

    def test_publication_only_assembles_the_provided_build_digests(self):
        result = self.run_publication()
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = [json.loads(line) for line in self.calls.read_text().splitlines()]
        self.assertEqual(len(calls), 1)
        arguments = calls[0]
        self.assertEqual(arguments[:3], ['buildx', 'imagetools', 'create'])
        self.assertEqual(arguments[-2:], [f'{self.image}@{self.amd64}', f'{self.image}@{self.arm64}'])
        self.assertEqual(arguments[3:-2], ['--tag', f'{self.image}:latest', '--tag', f'{self.image}:sha-test'])

    def test_invalid_digests_stop_before_any_registry_call(self):
        for digest in ('latest', 'sha256:short', 'sha256:' + 'g' * 64):
            with self.subTest(digest=digest):
                result = self.run_publication(DSH_AMD64_DIGEST=digest)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('Invalid image digest', result.stderr)
                self.assertFalse(self.calls.exists())

    def test_duplicate_architecture_digests_are_rejected(self):
        result = self.run_publication(DSH_ARM64_DIGEST=self.amd64)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('must be different', result.stderr)
        self.assertFalse(self.calls.exists())

    def test_empty_or_unrelated_tags_stop_before_any_registry_call(self):
        for tags in ('\n\n', 'ghcr.io/another/image:latest', '--tag=unexpected'):
            with self.subTest(tags=tags):
                result = self.run_publication(DSH_PUBLISH_TAGS=tags)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(self.calls.exists())

    def test_required_settings_cannot_fall_back_to_mutable_references(self):
        for key in ('DSH_PUBLISH_IMAGE', 'DSH_PUBLISH_TAGS', 'DSH_AMD64_DIGEST', 'DSH_ARM64_DIGEST'):
            with self.subTest(key=key):
                result = self.run_publication(**{key: ''})
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(key, result.stderr)
                self.assertFalse(self.calls.exists())


if __name__ == '__main__':
    unittest.main()
