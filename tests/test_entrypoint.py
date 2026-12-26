import concurrent.futures
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


REPOSITORY = Path(__file__).resolve().parents[1]
AGENTS_SEED = REPOSITORY / 'defaults' / 'AGENTS.md'


@unittest.skipIf(os.getuid() == 0, 'Non-root bootstrap tests; root permissions are tested in the container smoke test.')
class EntrypointTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='dsh-entrypoint-test-')
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.user_home = self.root / 'home'
        self.seed = self.root / 'seed'
        self.seed.mkdir()
        (self.seed / 'node_modules').mkdir()
        (self.seed / 'package.json').write_text(json.dumps({'dependencies': {'seed-plugin': '1.0.0'}}))
        (self.seed / 'pnpm-lock.yaml').write_text('lockfileVersion: 9.0\n# seed-plugin 1.0.0\n')
        (self.seed / 'pnpm-workspace.yaml').write_text('nodeLinker: hoisted\nautoInstallPeers: false\n')
        (self.seed / 'cordis.patch.yml').write_text('[]\n')
        (self.seed / 'node_modules' / 'seed-plugin').mkdir()
        (self.seed / 'node_modules' / 'seed-plugin' / 'package.json').write_text(json.dumps({'version': '1.0.0'}))
        (self.seed / 'node_modules' / 'real-package').mkdir()
        (self.seed / 'node_modules' / 'real-package' / 'index.js').write_text('export default 1;\n')
        (self.seed / 'node_modules' / 'linked-package').symlink_to('real-package', target_is_directory=True)
        self.binary_directory = self.root / 'bin'
        self.binary_directory.mkdir()
        dsh = self.binary_directory / 'dsh'
        dsh.write_text('#!/usr/bin/env python3\nimport json,os,sys\nopen(os.environ["DSH_TEST_ARGV"], "w").write(json.dumps(sys.argv[1:]))\n')
        dsh.chmod(0o755)
        pnpm = self.binary_directory / 'pnpm'
        pnpm.write_text('''#!/usr/bin/env python3
import json, os, shutil, sys
from pathlib import Path
profile = Path(sys.argv[sys.argv.index('--dir') + 1])
with open(os.environ['DSH_TEST_PNPM_CALLS'], 'a') as calls:
    calls.write(json.dumps({'argv': sys.argv[1:], 'ci': os.environ.get('CI')}) + '\\n')
manifest = json.loads((profile / 'package.json').read_text())
sections = ['dependencies', 'optionalDependencies']
if '--prod' not in sys.argv:
    sections.append('devDependencies')
else:
    for name in manifest.get('devDependencies', {}):
        shutil.rmtree(profile / 'node_modules' / name, ignore_errors=True)
for section in sections:
    for name, version in manifest.get(section, {}).items():
        package = profile / 'node_modules' / name
        package.mkdir(parents=True, exist_ok=True)
        (package / 'package.json').write_text(json.dumps({'name': name, 'version': version}))
(profile / 'pnpm-lock.yaml').write_text('updated lockfile\\n' + json.dumps(manifest.get('dependencies')))
if os.environ.get('DSH_TEST_PNPM_FAILURE') == '1':
    (profile / 'cordis.patch.yml').write_text('damaged staging configuration\\n')
    sys.exit(2)
if os.environ.get('DSH_TEST_PNPM_CONFIG_CHANGE') == '1':
    (profile / 'cordis.patch.yml').write_text('changed staging configuration\\n')
''')
        pnpm.chmod(0o755)
        self.environment = {
            **os.environ,
            'HOME': str(self.user_home),
            'DSH_HOME': str(self.user_home / '.dsh'),
            'DSH_AGENTS_HOME': str(self.user_home / '.agents'),
            'DSH_AGENTS_SEED_FILE': str(AGENTS_SEED),
            'MNEMON_DATA_DIR': str(self.user_home / '.mnemon'),
            'DSH_SEED_DIR': str(self.seed),
            'DSH_DOCKER_LIB_DIR': str(REPOSITORY / 'scripts'),
            'DSH_TEST_ARGV': str(self.root / 'argv.json'),
            'DSH_TEST_PNPM_CALLS': str(self.root / 'pnpm-calls.jsonl'),
            'DSH_SYNC_PLUGINS': '1',
            'DSH_BIND_HOST': '172.20.0.2',
            'DSH_PUBLIC_URL': 'http://localhost:3080/',
            'DSH_PORT': '3080',
            'DSH_TRUSTED_HOSTS': '',
            'DSH_DESKTOP_ENABLED': '0',
            'DSH_NOVNC_ENABLED': '0',
            'PATH': str(self.binary_directory) + os.pathsep + os.environ['PATH'],
        }

    @property
    def profile(self):
        return self.user_home / '.dsh' / 'profiles' / 'web'

    def run_entrypoint(self, *arguments):
        return subprocess.run(
            ['bash', str(REPOSITORY / 'scripts' / 'entrypoint.sh'), *arguments],
            env=self.environment, cwd=self.root, text=True, capture_output=True, timeout=15,
        )

    def update_seed(self, version):
        (self.seed / 'package.json').write_text(json.dumps({'dependencies': {'seed-plugin': version}}))
        (self.seed / 'node_modules' / 'seed-plugin' / 'package.json').write_text(json.dumps({'version': version}))
        (self.seed / 'pnpm-lock.yaml').write_text(f'lockfileVersion: 9.0\n# seed-plugin {version}\n')

    def pnpm_calls(self):
        path = self.root / 'pnpm-calls.jsonl'
        return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []

    def add_user_plugin(self):
        manifest = json.loads((self.profile / 'package.json').read_text())
        manifest['dependencies']['user-plugin'] = '2.0.0'
        manifest['dsh'] = {'profile': {'bundles': ['user-plugin']}}
        manifest['custom'] = {'keep': True}
        (self.profile / 'package.json').write_text(json.dumps(manifest))
        package = self.profile / 'node_modules' / 'user-plugin'
        package.mkdir()
        (package / 'package.json').write_text(json.dumps({'version': '2.0.0'}))
        (package / 'index.js').write_text('export default "user code";\n')
        return manifest

    def snapshot(self):
        return {str(path.relative_to(self.profile)): path.read_bytes()
                for path in self.profile.rglob('*') if path.is_file()}

    def test_first_start_keeps_relative_package_links(self):
        result = self.run_entrypoint('true')
        self.assertEqual(result.returncode, 0, result.stderr)
        link = self.profile / 'node_modules' / 'linked-package'
        self.assertEqual(os.readlink(link), 'real-package')
        self.assertTrue((link / 'index.js').is_file())
        self.assertTrue((self.user_home / '.agents' / 'skills').is_dir())
        for directory in ['Desktop', 'Documents', 'Downloads', 'Pictures', 'Videos', 'Applications',
                          '.config/agent-browser/main']:
            self.assertTrue((self.user_home / directory).is_dir())
        self.assertEqual(self.pnpm_calls(), [])
        self.assertTrue((self.profile / '.dsh-docker-plugins.json').is_file())

    def test_global_instructions_are_copied_only_when_missing(self):
        instructions = self.user_home / 'custom agents' / 'AGENTS.md'
        self.environment['DSH_AGENTS_HOME'] = str(instructions.parent)
        self.assertEqual(self.run_entrypoint('true').returncode, 0)
        self.assertEqual(instructions.read_bytes(), AGENTS_SEED.read_bytes())
        for content in ['Keep my instructions.\n', '']:
            instructions.write_text(content)
            self.assertEqual(self.run_entrypoint('true').returncode, 0)
            self.assertEqual(instructions.read_text(), content)
        instructions.unlink()
        self.environment['DSH_SYNC_PLUGINS'] = '0'
        self.assertEqual(self.run_entrypoint('true').returncode, 0)
        self.assertEqual(instructions.read_bytes(), AGENTS_SEED.read_bytes())

    def test_existing_dsh_instructions_suppress_shared_defaults(self):
        instructions = self.user_home / '.dsh' / 'AGENTS.md'
        instructions.parent.mkdir(parents=True)
        instructions.write_text('Custom rules\n')
        self.assertEqual(self.run_entrypoint('true').returncode, 0)
        self.assertEqual(instructions.read_text(), 'Custom rules\n')
        self.assertFalse((self.user_home / '.agents' / 'AGENTS.md').exists())

    def test_dangling_instructions_link_is_preserved(self):
        instructions = self.user_home / '.agents' / 'AGENTS.md'
        instructions.parent.mkdir(parents=True)
        target = self.root / 'missing.md'
        instructions.symlink_to(target)
        self.assertEqual(self.run_entrypoint('true').returncode, 0)
        self.assertEqual(instructions.readlink(), target)
        self.assertFalse(target.exists())

    def test_recreation_preserves_installed_plugins_and_user_configuration(self):
        self.assertEqual(self.run_entrypoint('true').returncode, 0)
        manifest = self.add_user_plugin()
        (self.profile / 'cordis.patch.yml').write_text('# user configuration\n[]\n')
        self.update_seed('9.0.0')
        result = self.run_entrypoint('true')
        self.assertEqual(result.returncode, 0, result.stderr)
        manifest['dependencies']['seed-plugin'] = '9.0.0'
        self.assertEqual(json.loads((self.profile / 'package.json').read_text()), manifest)
        self.assertEqual((self.profile / 'cordis.patch.yml').read_text(), '# user configuration\n[]\n')
        self.assertEqual((self.profile / 'node_modules' / 'user-plugin' / 'index.js').read_text(), 'export default "user code";\n')
        self.assertEqual(len(self.pnpm_calls()), 1)
        self.assertEqual(self.pnpm_calls()[0]['ci'], 'true')

    def test_builtin_only_upgrade_reuses_seed_offline_and_keeps_disabled_bundles(self):
        self.assertEqual(self.run_entrypoint('true').returncode, 0)
        manifest = json.loads((self.profile / 'package.json').read_text())
        manifest['dsh'] = {'profile': {'bundles': []}}
        (self.profile / 'package.json').write_text(json.dumps(manifest))
        configuration = '# custom memory and QQ configuration\n[]\n'
        (self.profile / 'cordis.patch.yml').write_text(configuration)
        self.update_seed('2.0.0')
        result = self.run_entrypoint('true')
        self.assertEqual(result.returncode, 0, result.stderr)
        manifest['dependencies']['seed-plugin'] = '2.0.0'
        self.assertEqual(json.loads((self.profile / 'package.json').read_text()), manifest)
        self.assertEqual((self.profile / 'cordis.patch.yml').read_text(), configuration)
        self.assertEqual(self.pnpm_calls(), [])
        self.assertIn('without downloading', result.stdout)
        backup = self.profile.parent / '.web-image-backup'
        self.assertEqual(json.loads((backup / 'package.json').read_text())['dependencies']['seed-plugin'], '1.0.0')
        self.assertEqual((backup / 'cordis.patch.yml').read_text(), configuration)
        link = self.profile / 'node_modules' / 'linked-package'
        self.assertEqual(os.readlink(link), 'real-package')
        self.assertTrue((link / 'index.js').is_file())

    def test_legacy_profile_without_sync_state_is_updated(self):
        shutil.copytree(self.seed, self.profile, symlinks=True)
        self.update_seed('2.0.0')
        result = self.run_entrypoint('true')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads((self.profile / 'package.json').read_text())['dependencies']['seed-plugin'], '2.0.0')
        self.assertIn('updated', result.stdout)

    def test_same_image_restart_does_not_reinstall_or_override_manual_versions(self):
        self.assertEqual(self.run_entrypoint('true').returncode, 0)
        self.add_user_plugin()
        self.update_seed('2.0.0')
        self.assertEqual(self.run_entrypoint('true').returncode, 0)
        manifest = json.loads((self.profile / 'package.json').read_text())
        manifest['dependencies']['seed-plugin'] = '3.0.0'
        (self.profile / 'package.json').write_text(json.dumps(manifest))
        before = self.snapshot()
        result = self.run_entrypoint('true')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.snapshot(), before)
        self.assertEqual(len(self.pnpm_calls()), 1)
        self.assertNotIn('synchronizing', result.stdout)

    def test_user_plugins_in_dev_dependencies_remain_installed(self):
        self.assertEqual(self.run_entrypoint('true').returncode, 0)
        manifest = self.add_user_plugin()
        manifest['devDependencies'] = {'user-plugin': manifest['dependencies'].pop('user-plugin')}
        (self.profile / 'package.json').write_text(json.dumps(manifest))
        self.update_seed('2.0.0')
        result = self.run_entrypoint('true')
        self.assertEqual(result.returncode, 0, result.stderr)
        manifest['dependencies']['seed-plugin'] = '2.0.0'
        self.assertEqual(json.loads((self.profile / 'package.json').read_text()), manifest)
        self.assertEqual(json.loads((self.profile / 'node_modules' / 'user-plugin' / 'package.json').read_text())['version'], '2.0.0')
        self.assertEqual((self.profile / 'node_modules' / 'user-plugin' / 'index.js').read_text(), 'export default "user code";\n')

    def test_sync_can_be_disabled(self):
        self.assertEqual(self.run_entrypoint('true').returncode, 0)
        before = self.snapshot()
        self.update_seed('2.0.0')
        self.environment['DSH_SYNC_PLUGINS'] = '0'
        result = self.run_entrypoint('true')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.snapshot(), before)
        self.assertEqual(self.pnpm_calls(), [])

    def test_removed_builtin_plugin_is_not_reinstalled(self):
        self.assertEqual(self.run_entrypoint('true').returncode, 0)
        (self.profile / 'package.json').write_text(json.dumps({'dependencies': {}, 'dsh': {'profile': {'bundles': []}}}))
        shutil.rmtree(self.profile / 'node_modules' / 'seed-plugin')
        self.update_seed('2.0.0')
        result = self.run_entrypoint('true')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads((self.profile / 'package.json').read_text())['dependencies'], {})
        self.assertFalse((self.profile / 'node_modules' / 'seed-plugin').exists())
        self.assertEqual(self.pnpm_calls(), [])

    def test_failed_install_preserves_entire_original_profile(self):
        self.assertEqual(self.run_entrypoint('true').returncode, 0)
        self.add_user_plugin()
        before = self.snapshot()
        self.update_seed('2.0.0')
        self.environment['DSH_TEST_PNPM_FAILURE'] = '1'
        result = self.run_entrypoint('true')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('original profile was preserved', result.stderr)
        self.assertEqual(self.snapshot(), before)
        self.assertFalse((self.profile.parent / '.web-image-update.json').exists())
        self.assertEqual(list(self.profile.parent.glob('.web-image-update-*')), [])

    def test_installer_configuration_change_is_rejected(self):
        self.assertEqual(self.run_entrypoint('true').returncode, 0)
        self.add_user_plugin()
        before = self.snapshot()
        self.update_seed('2.0.0')
        self.environment['DSH_TEST_PNPM_CONFIG_CHANGE'] = '1'
        result = self.run_entrypoint('true')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('changed user configuration', result.stderr)
        self.assertEqual(self.snapshot(), before)

    def test_interrupted_publication_restores_original_before_initialization(self):
        self.assertEqual(self.run_entrypoint('true').returncode, 0)
        original = self.snapshot()
        for published in [False, True]:
            with self.subTest(published=published):
                backup = self.profile.parent / '.web-image-backup'
                self.profile.rename(backup)
                (backup / '.dsh-docker-image-backup').write_text('backup\n')
                staging = self.profile.parent / '.web-image-update-ABC123'
                staging.mkdir()
                (staging / 'package.json').write_text('{}\n')
                if published:
                    staging.rename(self.profile)
                journal = self.profile.parent / '.web-image-update.json'
                journal.write_text(json.dumps({'format': 1, 'phase': 'publishing', 'staging': staging.name}))
                result = self.run_entrypoint('true')
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(self.snapshot(), original)
                self.assertIn('recovered', result.stdout)
                self.assertFalse(journal.exists())
                self.assertFalse(staging.exists())

    def test_interrupted_preparation_keeps_current_profile_and_previous_backup(self):
        self.assertEqual(self.run_entrypoint('true').returncode, 0)
        self.update_seed('2.0.0')
        self.assertEqual(self.run_entrypoint('true').returncode, 0)
        current = self.snapshot()
        staging = self.profile.parent / '.web-image-update-ABC123'
        staging.mkdir()
        (staging / 'partial').write_text('unfinished install\n')
        journal = self.profile.parent / '.web-image-update.json'
        journal.write_text(json.dumps({'format': 1, 'phase': 'preparing', 'staging': staging.name}))
        result = self.run_entrypoint('true')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.snapshot(), current)
        self.assertTrue((self.profile.parent / '.web-image-backup' / 'package.json').is_file())
        self.assertFalse(staging.exists())

    def test_concurrent_upgrade_installs_only_once(self):
        self.assertEqual(self.run_entrypoint('true').returncode, 0)
        self.add_user_plugin()
        self.update_seed('2.0.0')
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            results = list(pool.map(lambda _: self.run_entrypoint('true'), range(2)))
        for result in results:
            self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.pnpm_calls()), 1)
        self.assertEqual(sum('plugins updated' in result.stdout for result in results), 1)

    def test_seed_lockfile_change_refreshes_transitive_dependencies_offline(self):
        self.assertEqual(self.run_entrypoint('true').returncode, 0)
        (self.seed / 'pnpm-lock.yaml').write_text('new transitive resolutions\n')
        dependency = self.seed / 'node_modules' / 'new-transitive'
        dependency.mkdir()
        (dependency / 'package.json').write_text('{"version":"2.0.0"}\n')
        result = self.run_entrypoint('true')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.profile / 'node_modules' / 'new-transitive' / 'package.json').is_file())
        self.assertEqual(self.pnpm_calls(), [])

    def test_linked_lockfile_is_materialized_without_changing_external_file(self):
        self.assertEqual(self.run_entrypoint('true').returncode, 0)
        self.add_user_plugin()
        external = self.root / 'external-lock.yaml'
        external.write_text('keep external lockfile\n')
        (self.profile / 'pnpm-lock.yaml').unlink()
        (self.profile / 'pnpm-lock.yaml').symlink_to(external)
        self.update_seed('2.0.0')
        result = self.run_entrypoint('true')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(external.read_text(), 'keep external lockfile\n')
        self.assertFalse((self.profile / 'pnpm-lock.yaml').is_symlink())

    def test_unrecognized_backup_is_preserved(self):
        self.assertEqual(self.run_entrypoint('true').returncode, 0)
        before = self.snapshot()
        backup = self.profile.parent / '.web-image-backup'
        backup.mkdir()
        (backup / 'user-file').write_text('keep me\n')
        self.update_seed('2.0.0')
        result = self.run_entrypoint('true')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('unrecognized backup', result.stderr)
        self.assertEqual(self.snapshot(), before)
        self.assertEqual((backup / 'user-file').read_text(), 'keep me\n')

    def test_partial_existing_profile_is_preserved_and_reported(self):
        self.profile.mkdir(parents=True)
        marker = self.profile / 'user-file.txt'
        marker.write_text('keep me')
        result = self.run_entrypoint('true')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('repair', result.stderr)
        self.assertEqual(marker.read_text(), 'keep me')
        self.assertFalse((self.profile / 'package.json').exists())

    def test_concurrent_initialization_produces_one_complete_profile(self):
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            results = list(pool.map(lambda _: self.run_entrypoint('true'), range(2)))
        for result in results:
            self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(sum('initialized' in result.stdout for result in results), 1)
        self.assertTrue((self.profile / 'node_modules' / 'linked-package' / 'index.js').exists())
        self.assertEqual((self.user_home / '.agents' / 'AGENTS.md').read_bytes(), AGENTS_SEED.read_bytes())

    def test_invalid_desktop_settings_fail_before_web_start(self):
        for options, message in [
            ({'DSH_NOVNC_ENABLED': '1'}, 'requires DSH_DESKTOP_ENABLED'),
            ({'DSH_DESKTOP_ENABLED': '1', 'DSH_NOVNC_ENABLED': '1', 'DSH_NOVNC_PASSWORD': ''}, 'DSH_NOVNC_PASSWORD'),
            ({'DSH_DESKTOP_ENABLED': '1', 'DSH_NOVNC_ENABLED': '1', 'DSH_NOVNC_PASSWORD': 'too-long-secret'}, 'DSH_NOVNC_PASSWORD'),
            ({'DSH_DESKTOP_ENABLED': '1', 'DSH_DESKTOP_RESOLUTION': '4097x1200'}, 'DSH_DESKTOP_RESOLUTION'),
            ({'DSH_DESKTOP_ENABLED': '1', 'DSH_DESKTOP_RESOLUTION': 'foo'}, 'DSH_DESKTOP_RESOLUTION'),
            ({'DSH_DESKTOP_ENABLED': '1', 'DSH_DESKTOP_DEPTH': '99'}, 'DSH_DESKTOP_DEPTH'),
        ]:
            with self.subTest(message=message):
                self.environment = {**self.environment, 'DSH_DESKTOP_ENABLED': '0', 'DSH_NOVNC_ENABLED': '0',
                                    'DSH_DESKTOP_RESOLUTION': '1440x900', 'DSH_DESKTOP_DEPTH': '24', **options}
                result = self.run_entrypoint('web')
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)
                self.assertNotIn('too-long-secret', result.stdout + result.stderr)
                self.assertFalse((self.root / 'argv.json').exists())

    def test_non_web_commands_do_not_start_desktop_services(self):
        self.environment.update(DSH_DESKTOP_ENABLED='1', DSH_NOVNC_ENABLED='1', DSH_NOVNC_PASSWORD='')
        result = self.run_entrypoint('true')
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_web_flags_and_additional_patch_paths_are_forwarded(self):
        result = self.run_entrypoint('dsh', 'web', '--patch', '/home/node/my patches/custom.yml')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads((self.root / 'argv.json').read_text()), [
            'web', '--no-open', '--host', '172.20.0.2', '--port', '3080',
            '--public-url', 'http://localhost:3080/', '--trusted-host', 'localhost:3080',
            '--patch', '/home/node/my patches/custom.yml',
        ])


if __name__ == '__main__':
    unittest.main()
