#!/usr/bin/env python3
"""Headless release-contract tests. No Apple, GitHub, signing or installed app writes."""
import copy
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import types
import unittest
from unittest.mock import patch

sys.path.insert(0,str(Path(__file__).parent))
import release as controller
from release_plan import AppInputs, plan, tree, next_version
from release_app_store import AppStorePublisher, Pending


def package_graph():
    def target(name, deps=(), kind='regular', path=None):
        return dict(name=name,type=kind,path=path,dependencies=[{'byName':[d,None]} for d in deps])
    targets=[target('NeoAnki2',['Shared','MacOnly','CloudSync'],'executable'),
             target('NeoAnkiMobile',['Shared'],path='Sources/NeoAnkiIOS'),
             target('Shared',['Core']),target('MacOnly'),target('CloudSync',['Shared']),target('CLIOnly',kind='executable'),
             target('MacTests',['NeoAnki2'],'test'),target('MobileTests',['NeoAnkiMobile'],'test'),
             target('SyncTests',['CloudSync'],'test')]
    root={'targets':targets,'products':[{'name':t['name'],'targets':[t['name']]} for t in targets]}
    core={'targets':[target('Core'),target('CoreCLI',['Core'],'executable')],
          'products':[{'name':'Core','targets':['Core']}]}
    return AppInputs({'':root,'NeoAnkiCore/':core},['NeoAnkiMobile','CloudSync'])


class PlanningTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        fixture = tempfile.TemporaryDirectory()
        cls.addClassCleanup(fixture.cleanup)
        cls.fixture = Path(fixture.name)

        def git(*args):
            return subprocess.check_output(['git', *args], cwd=cls.fixture, text=True).strip()

        git('init', '-q', '-b', 'main')
        git('config', 'user.name', 'Release tests')
        git('config', 'user.email', 'release@example.test')
        for name in ['Sources/NeoAnki2/App.swift', 'Sources/NeoAnkiIOS/Home.swift', 'Sources/Shared/Library.swift',
                     'Sources/MacOnly/API.swift', 'Sources/CloudSync/Sync.swift', 'Sources/CLIOnly/main.swift',
                     'NeoAnkiCore/Sources/Core/Item.swift', 'NeoAnkiCore/Sources/CoreCLI/main.swift',
                     'Platforms/iOS/Info.plist', 'Packaging/Info.plist', 'README.md']:
            file = cls.fixture / name
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text('before')
        git('add', '.')
        git('commit', '-qm', 'baseline')
        cls.fixture_revision = git('rev-parse', 'HEAD')

    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        # Each case can mutate working files, branches, and Git history independently.
        self.root = Path(temporary.name) / 'source'
        shutil.copytree(self.fixture, self.root)
        self.rev = self.fixture_revision
        self.inputs = package_graph()
        self.baseline={'version':'1.0.319','channels':{c:{'revision':self.rev,'version':'1.0.319','build':'319'} for c in ['ios','mac','homebrew']}}
    def git(self,*args):return subprocess.check_output(['git',*args],cwd=self.root,text=True).strip()
    def write(self,name,value):
        f=self.root/name;f.parent.mkdir(parents=True,exist_ok=True);f.write_text(value)
    def release_plan(self):return plan(self.root,self.baseline,self.inputs)
    def test_ios_only(self):
        self.write('Sources/NeoAnkiIOS/Home.swift','after');p=self.release_plan()
        self.assertEqual(p['channels'],['ios']);self.assertEqual(p['tests'],{'':['MobileTests']})
    def test_mac_and_api_changes_always_include_both_mac_distributions(self):
        self.write('Sources/MacOnly/API.swift','after')
        self.assertEqual(self.release_plan()['channels'],['mac','homebrew'])
    def test_shared_signing_helper_is_a_mac_packaging_input(self):
        self.write('Scripts/signing_keychain_support.py','changed chain discovery')
        self.assertEqual(self.release_plan()['channels'],['mac','homebrew'])
    def test_cloudkit_direct_ios_dependency_selects_every_distribution(self):
        self.write('Sources/CloudSync/Sync.swift','after')
        self.assertEqual(self.release_plan()['channels'],['ios','mac','homebrew'])
    def test_shared_core_changes_select_both_apps(self):
        self.write('NeoAnkiCore/Sources/Core/Item.swift','after')
        self.assertEqual(self.release_plan()['channels'],['ios','mac','homebrew'])
    def test_docs_tests_cli_and_release_workflow_do_not_publish_apps(self):
        for name in ['README.md','Scripts/release.py','Tests/MacTests/Tests.swift',
                     'Sources/CLIOnly/main.swift','NeoAnkiCore/Sources/CoreCLI/main.swift']:
            self.write(name,'after')
        self.assertEqual(self.release_plan()['channels'],[])
    def test_new_deleted_and_renamed_inputs_are_released(self):
        (self.root/'Sources/NeoAnkiIOS/Home.swift').unlink();self.write('Sources/NeoAnkiIOS/Renamed.swift','before')
        p=self.release_plan();self.assertEqual(p['channels'],['ios'])
        self.assertIn('Sources/NeoAnkiIOS/Home.swift',p['changed_paths'])
        self.assertIn('Sources/NeoAnkiIOS/Renamed.swift',p['changed_paths'])
    def test_packaging_and_manifest_changes(self):
        self.write('Packaging/AppStore/en-US.json','listing')
        self.assertEqual(self.release_plan()['channels'],['mac','homebrew'])
        self.write('Package.swift','manifest')
        self.assertEqual(self.release_plan()['channels'],['ios','mac','homebrew'])
    def test_independent_platform_baselines_do_not_forget_skipped_changes(self):
        self.write('Sources/NeoAnkiIOS/Home.swift','after')
        self.git('add','.');self.git('commit','-qm','ios release')
        self.baseline['channels']['ios']['revision']=self.git('rev-parse','HEAD')
        self.write('Sources/NeoAnki2/App.swift','mac after')
        self.assertEqual(self.release_plan()['channels'],['mac','homebrew'])
    def test_content_checkpoints_detect_reverts_despite_different_git_history(self):
        before=tree(self.root);self.baseline['channels']['ios']['inputs']=self.inputs.snapshot(before,'ios')
        self.write('Sources/NeoAnkiIOS/Home.swift','after')
        self.assertEqual(self.release_plan()['channels'],['ios'])
        self.write('Sources/NeoAnkiIOS/Home.swift','before')
        self.assertEqual(self.release_plan()['channels'],[])
    def test_dependency_closure_excludes_mac_only_code_from_ios(self):
        self.assertFalse(self.inputs.includes('Sources/MacOnly/API.swift','ios'))
        self.assertTrue(self.inputs.includes('Sources/MacOnly/API.swift','mac'))
    def test_platform_condition_is_honored(self):
        self.inputs.targets['Shared']['dependencies'].append({'byName':['MacOnly',{'platformNames':['macos']}]})
        self.assertNotIn('MacOnly',self.inputs.closure(['NeoAnkiMobile'],'ios'))
    def test_real_project_routes_cloud_sync_api_and_mobile_code_correctly(self):
        real=AppInputs.load(Path(__file__).resolve().parent.parent)
        self.assertTrue(real.includes('Sources/NeoAnkiCloudSync/OfflineFirstSyncService.swift','ios'))
        self.assertTrue(real.includes('Sources/NeoAnkiCloudSync/OfflineFirstSyncService.swift','mac'))
        # Sync contracts must be selected for publication checks as well as CI.
        sync_tests=real.tests(['Sources/NeoAnkiCloudSync/OfflineFirstSyncService.swift'],['ios','mac'])
        self.assertIn('NeoAnkiFeaturesTests',sync_tests[''])
        self.assertFalse(real.includes('Sources/NeoAnkiAPI/NeoAnkiAPIService.swift','ios'))
        self.assertFalse(real.includes('Sources/NeoAnkiIOS/MobileRootView.swift','mac'))
    def test_noop_command_does_not_contact_apple_build_commit_or_publish(self):
        class Hub:
            def baseline(inner):return self.baseline,[]
            def main_source(inner):return self.rev
        with patch.object(controller,'ROOT',self.root),patch.object(controller,'WORK',self.root/'.build/releases'),\
             patch.object(controller,'GitHub',Hub),patch.object(controller.AppInputs,'load',return_value=self.inputs),\
             patch.object(controller,'make_api',side_effect=AssertionError('Apple must not be contacted')):
            self.assertEqual(controller.main([]),0)
        self.assertEqual(self.git('rev-parse','HEAD'),self.rev)
    def test_one_command_releases_only_ios_then_unchanged_source_is_a_noop(self):
        self.one_command_release()

    def test_phone_blocker_keeps_release_pending_without_repeating_publication(self):
        self.one_command_release(block_phone=True)

    def test_deferred_phone_skips_preparation_and_installs_only_on_explicit_resume(self):
        self.one_command_release(defer_phone=True)

    def test_signed_phone_update_installs_while_apple_processes_the_store_uploads(self):
        self.one_command_release(early_phone=True)

    def test_failed_early_phone_install_is_reported_once_and_resumed(self):
        self.one_command_release(early_phone=True, block_phone=True)

    def one_command_release(self, block_phone=False, defer_phone=False, early_phone=False):
        self.write('Sources/NeoAnkiIOS/Home.swift','after')
        calls=[];owner=self;installing=threading.Event()
        class Hub:
            repository='example/app'
            def baseline(inner):return copy.deepcopy(owner.baseline),[]
            def main_source(inner):
                owner.assertEqual(owner.git('branch','--show-current'),'main')
                owner.assertEqual(owner.git('status','--porcelain'),'')
                return owner.git('rev-parse','HEAD')
            def verify_release_source(inner,state):
                owner.assertEqual(state['branch'],'main');owner.assertEqual(state['source_origin'],'main')
                owner.assertEqual(state['revision'],owner.git('rev-parse','HEAD'))
                calls.append(('main-provenance',state['revision']))
            def reserve(inner,state):calls.append(('reserve',state['version'],state['build']))
            def checkpoint(inner,path,state):owner.baseline=copy.deepcopy(state)
        class API:
            def list(inner,path,**filters):return []
        class Release:
            def __init__(inner,github,api,app_id,state,directory,*args):
                inner.state=state;inner.github=github;inner.path=directory/'release.json'
                inner.directory=directory;inner.lock=threading.Lock()
            def validate(inner):calls.append(('verify',inner.state['tests']))
            def build(inner,c):calls.append(('build',c,inner.state['version'],inner.state['build']))
            def export(inner,c):calls.append(('export',c))
            def save(inner,remote=False):
                with inner.lock:
                    controller.write_json(inner.path,inner.state)
                    if remote:inner.github.checkpoint(inner.path,inner.state)
            def finish_publication(inner):
                calls.append(('finish-publication',inner.state['version']))
                inner.save(remote=True)
            def publish_until_ready(inner,seconds):
                calls.append(('publish',inner.state['selected']))
                if early_phone:
                    # Apple is still processing: the prepared update installs meanwhile.
                    owner.assertTrue(installing.wait(10))
                inner.state['channels']['ios']={'version':inner.state['version'],'build':inner.state['build'],
                    'revision':inner.state['revision'],'inputs':inner.state['inputs']['ios']}
                inner.state['complete']=True;inner.save(remote=True)
                return {},{}
        def install(release, device):
            calls.append(('iphone',controller.iphone_identity(release.state)['version']))
            if not release.state['complete']:
                calls.append(('iphone-before-publication',))
            try:
                if block_phone and len([c for c in calls if c[0]=='iphone']) == 1:
                    release.state['local_iphone']={'status':'blocked'}
                    release.save()
                    raise RuntimeError('No available paired iPhone')
                release.state['local_iphone']={'status':'installed'}
                release.save()
            finally:
                installing.set()
        def prepare(release):
            calls.append(('prepare-iphone',release.state['complete']))
            if early_phone:
                release.state['local_iphone']={'status':'prepared'}
        # All effects are confined to this temporary Git repo and these fakes.
        with patch.object(controller,'ROOT',self.root),patch.object(controller,'WORK',self.root/'.build/releases'),\
             patch.object(controller,'GitHub',Hub),patch.object(controller,'Release',Release),\
             patch.object(controller.AppInputs,'load',return_value=self.inputs),\
             patch.object(controller,'preflight'),patch.object(controller,'make_api',return_value=(API(),'app')),\
             patch.object(controller,'install_release_iphone',side_effect=install),\
             patch.object(controller,'prepare_release_iphone',side_effect=prepare),\
             patch.object(controller,'status',return_value={}),\
             patch.object(controller,'clean_release',side_effect=lambda d,s,**k:calls.append(('cleanup',s['version'])) or {}):
            self.write('.gitignore','.build/\n')
            self.git('add','.');self.git('commit','-qm','merged release input')
            args = ['--defer-iphone'] if defer_phone else []
            self.assertEqual(controller.main(args),1 if block_phone else 0)
            if block_phone:
                self.assertEqual(controller.main([]),0)
            before=copy.deepcopy(calls)
            self.assertEqual(controller.main([]),0)
            self.assertEqual(calls,before)
            if defer_phone:
                self.assertFalse(any(c[0] in ('prepare-iphone','iphone') for c in calls))
                path = self.root / '.build/releases/1.0.320/release.json'
                self.assertTrue(json.loads(path.read_text())['local_iphone']['deferred'])
                self.assertEqual(controller.main(['--resume','1.0.320']),0)
                self.assertEqual(json.loads(path.read_text())['local_iphone'], {'status':'installed'})
        self.assertLess(next(i for i,c in enumerate(calls) if c[0]=='main-provenance'),next(i for i,c in enumerate(calls) if c[0]=='reserve'))
        self.assertIn(('reserve','1.0.320','320'),calls)
        self.assertIn(('build','ios','1.0.320','320'),calls)
        self.assertIn(('verify',{'':['MobileTests']}),calls)
        self.assertEqual([c for c in calls if c[0]=='publish'],[('publish',['ios'])])
        self.assertEqual([c for c in calls if c[0]=='iphone'],[('iphone','1.0.320')] * (2 if block_phone else 1))
        # An early installation precedes publication; a failed one is retried only by the resume.
        self.assertEqual(calls.count(('iphone-before-publication',)), 1 if early_phone else 0)
        # Resuming complete publication re-sends its checkpoint, which a failed upload may have missed.
        resumes = (1 if block_phone else 0) + (1 if defer_phone else 0)
        self.assertEqual([c for c in calls if c[0]=='finish-publication'],[('finish-publication','1.0.320')] * resumes)
        # The phone update is prepared once, from the archive, before exports and publication complete.
        preparations = [c for c in calls if c[0]=='prepare-iphone']
        self.assertEqual(preparations, [] if defer_phone else [('prepare-iphone',False)])
        if preparations:
            self.assertLess(calls.index(('build','ios','1.0.320','320')),calls.index(preparations[0]))
        # Disposable outputs are cleaned exactly once, after both publication and the phone install.
        self.assertEqual(calls.count(('cleanup','1.0.320')), 1)
        self.assertGreater(calls.index(('cleanup','1.0.320')), max(i for i,c in enumerate(calls) if c[0]=='iphone'))


    def test_clean_synchronized_main_is_the_release_source(self):
        hub=object.__new__(controller.GitHub)
        with patch.object(controller,'ROOT',self.root),patch.object(hub,'fetch_main',return_value=self.rev):
            self.assertEqual(hub.main_source(),self.rev)

    def test_feature_branch_and_dirty_main_stop_before_remote_access(self):
        hub=object.__new__(controller.GitHub)
        with patch.object(controller,'ROOT',self.root),patch.object(hub,'fetch_main',side_effect=AssertionError('remote accessed')):
            self.git('switch','-qc','release/not-merged')
            with self.assertRaisesRegex(ValueError,'Merge release changes'):hub.main_source()
            self.git('switch','-q','main');self.write('README.md','uncommitted')
            with self.assertRaisesRegex(ValueError,'clean main'):hub.main_source()

    def test_stale_main_cannot_supply_a_new_release(self):
        hub=object.__new__(controller.GitHub)
        with patch.object(controller,'ROOT',self.root),patch.object(hub,'fetch_main',return_value='new-remote-main'):
            with self.assertRaisesRegex(ValueError,'Update the clean main'):hub.main_source()

    def test_legacy_branch_candidate_cannot_reserve_a_tag_or_resume_publication(self):
        hub=object.__new__(controller.GitHub)
        state={'version':'1.0.320','revision':self.rev,'branch':'release/old'}
        with patch.object(hub,'fetch_main',side_effect=AssertionError('remote accessed')),patch.object(hub,'api',side_effect=AssertionError('tag created')):
            with self.assertRaisesRegex(ValueError,'not prepared from main'):hub.verify_release_source(state)
            with self.assertRaisesRegex(ValueError,'not prepared from main'):hub.reserve(state)

    def test_main_ref_is_read_only_through_authenticated_gh(self):
        hub=object.__new__(controller.GitHub);hub.repository='owner/repository'
        with patch.object(controller,'run',return_value=json.dumps({'object':{'sha':self.rev}})) as invoke:
            self.assertEqual(hub.fetch_main(),self.rev)
        invoke.assert_called_once_with(['gh','api','repos/owner/repository/git/ref/heads/main','--method','GET'])

    def test_main_prepared_revision_must_still_belong_to_remote_main(self):
        hub=object.__new__(controller.GitHub)
        state={'branch':'main','source_origin':'main','revision':self.rev}
        with patch.object(hub,'fetch_main',return_value=self.rev),patch.object(hub,'api',side_effect=AssertionError('comparison unnecessary')):
            hub.verify_release_source(state)
        # Resume may observe a newer remote commit absent from the local clone.
        with patch.object(hub,'fetch_main',return_value='unfetched-remote-main'),patch.object(hub,'api',return_value={'status':'ahead'}) as api,patch.object(controller,'run',side_effect=AssertionError('network Git must not be used')):
            hub.verify_release_source(state)
            api.assert_called_once_with('compare/'+self.rev+'...unfetched-remote-main')
        for status in ('behind','diverged','unknown'):
            with self.subTest(status=status),patch.object(hub,'fetch_main',return_value='other-main'),patch.object(hub,'api',return_value={'status':status}):
                with self.assertRaisesRegex(ValueError,'not contained in remote main'):hub.verify_release_source(state)

    def test_main_blocker_prevents_apple_access_and_all_release_phases(self):
        owner=self
        class Hub:
            def baseline(inner):return owner.baseline,[]
            def main_source(inner):raise ValueError('merge blocked')
            def reserve(inner,state):raise AssertionError('tag reserved')
        self.write('Sources/NeoAnkiIOS/Home.swift','after')
        with patch.object(controller,'ROOT',self.root),patch.object(controller,'WORK',self.root/'.build/releases'),\
             patch.object(controller,'GitHub',Hub),patch.object(controller.AppInputs,'load',return_value=self.inputs),\
             patch.object(controller,'make_api',side_effect=AssertionError('Apple accessed')),\
             patch.object(controller,'Release',side_effect=AssertionError('artifacts built')):
            with self.assertRaisesRegex(ValueError,'merge blocked'):controller.main([])


class SigningPreflightTests(unittest.TestCase):
    def test_distribution_and_installer_chains_are_checked_without_building(self):
        adapter = controller.module(Path(__file__).with_name('deploy-iphone.py'), 'preflight_fixture_adapter')
        with tempfile.TemporaryDirectory() as directory:
            signing = Path(directory)
            for name in ['Apple-Distribution.cert.pem', 'Apple-Distribution.key.pem', 'AppleWWDRCAG3.cer',
                         'Mac-Installer-Distribution.cert.pem', 'Mac-Installer-Distribution.key.pem']:
                (signing/name).touch()
            for channels in [['ios'], ['ios','mac']]:
                calls = []
                class Signer:
                    def __init__(self, output): pass
                    @contextlib.contextmanager
                    def signing_keychain(self, material, *, phase):
                        self_check = (material, phase)
                        calls.append(('enter', self_check))
                        try: yield Path('/fixture/temporary-keychain')
                        finally: calls.append(('exit', self_check))
                    def run(self, args): calls.append(args); return b''
                fake = types.SimpleNamespace(Workflow=Signer, keychain_support=adapter.keychain_support)
                with patch.object(controller, 'module', return_value=fake):
                    controller.preflight(channels, signing)
                self.assertEqual(calls[0], ('enter', (signing,'preflight')))
                self.assertEqual(calls[-1], ('exit', (signing,'preflight')))
                checks = [c for c in calls if isinstance(c,list)]
                self.assertEqual(checks, [['security','verify-cert','-c',
                    str(signing/'Mac-Installer-Distribution.cert.pem'),'-p','basic','-L']] if 'mac' in channels else [])

    def test_missing_intermediate_stops_preflight_before_loading_signer(self):
        with tempfile.TemporaryDirectory() as directory:
            signing = Path(directory)
            for name in ['Apple-Distribution.cert.pem','Apple-Distribution.key.pem']:
                (signing/name).touch()
            with patch.object(controller,'module',side_effect=AssertionError('signer loaded')):
                with self.assertRaisesRegex(ValueError,'AppleWWDRCAG3.cer'):
                    controller.preflight(['ios'],signing)


class LocalIPhoneTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(); self.addCleanup(self.temp.cleanup)
        self.directory = Path(self.temp.name)
        self.release = type('Release', (), {})()
        self.release.directory = self.directory
        self.release.source = self.directory / 'source'
        self.release.signing = self.directory / 'signing'
        self.release.state = {'revision': 'merged-sha', 'version': '1.0.322',
                              'channels': {'ios': {'version': '1.0.321', 'build': '321'}}}
        self.release.save = lambda: controller.write_json(self.directory / 'release.json', self.release.state)
        self.release.verify_source = lambda: None
        self.calls = []

    def deploy(self, command, **kwargs):
        self.calls.append(command)
        output = Path(command[command.index('--output') + 1]); output.mkdir()
        receipt = {'version': command[command.index('--version') + 1],
                   'build': command[command.index('--build') + 1], 'sourceRevision': 'merged-sha',
                   'device': 'My phone', 'deviceIdentifier': 'phone-id', 'deviceUDID': 'udid',
                   'installed': True, 'installedVersionVerified': True, 'launched': False, 'phase': 'complete'}
        controller.write_json(output / 'deployment.json', receipt)
        Path(kwargs['log']).write_text('IPHONE_DEPLOY_ELAPSED_SECONDS=12\n')

    def prepare(self, command, **kwargs):
        self.calls.append(command)
        self.assertIn('--prepare-only', command)
        output = Path(command[command.index('--output') + 1]); output.mkdir()
        controller.write_json(output / 'deployment.json', {
            'version': command[command.index('--version') + 1], 'build': command[command.index('--build') + 1],
            'sourceRevision': 'merged-sha', 'phase': 'prepared', 'installed': False})

    def test_phone_update_is_prepared_during_publication_and_then_only_installed(self):
        self.release.state.update(selected=['ios'], build='322')
        with patch.object(controller, 'WORK', self.directory), patch.object(controller, 'run', side_effect=self.prepare):
            controller.prepare_release_iphone(self.release)
            controller.prepare_release_iphone(self.release)
        self.assertEqual(len(self.calls), 1)
        command = self.calls[0]
        self.assertEqual((command[command.index('--version') + 1], command[command.index('--build') + 1]), ('1.0.322', '322'))
        self.assertEqual(self.release.state['local_iphone']['status'], 'prepared')
        # Publication then records the new iOS version; installation reuses the prepared artifact.
        self.release.state['channels']['ios'] = {'version': '1.0.322', 'build': '322'}
        path = self.directory / 'iphone-1' / 'deployment.json'
        def deliver(command, **kwargs):
            self.assertNotIn('--prepare-only', command); self.assertNotIn('--output', command)
            self.assertEqual(command[command.index('--resume') + 1], str(path.parent))
            receipt = json.loads(path.read_text())
            receipt.update(installed=True, installedVersionVerified=True, device='My phone')
            controller.write_json(path, receipt)
        with patch.object(controller, 'run', side_effect=deliver):
            controller.install_release_iphone(self.release)
        self.assertEqual(self.release.state['local_iphone']['attempt'], 1)
        self.assertEqual(self.release.state['local_iphone']['status'], 'installed')

    def test_mac_only_release_prepares_the_latest_released_ios_version(self):
        self.release.state.update(selected=['mac', 'homebrew'], build='322')
        with patch.object(controller, 'WORK', self.directory), patch.object(controller, 'run', side_effect=self.prepare):
            controller.prepare_release_iphone(self.release)
        command = self.calls[0]
        self.assertEqual((command[command.index('--version') + 1], command[command.index('--build') + 1]), ('1.0.321', '321'))

    def test_failed_preparation_defers_to_a_fresh_attempt_after_publication(self):
        self.release.state.update(selected=['ios'], build='322')
        with patch.object(controller, 'WORK', self.directory), \
             patch.object(controller, 'run', side_effect=RuntimeError('signing failed')), \
             contextlib.redirect_stdout(io.StringIO()):
            controller.prepare_release_iphone(self.release)
        local = self.release.state['local_iphone']
        self.assertEqual((local['status'], local['attempt']), ('planned', 1))
        self.assertNotIn('receipt', local)
        self.release.state['channels']['ios'] = {'version': '1.0.322', 'build': '322'}
        with patch.object(controller, 'run', side_effect=self.deploy):
            controller.install_release_iphone(self.release)
        self.assertEqual(self.calls[0][self.calls[0].index('--output') + 1], str(self.directory / 'iphone-2'))
        self.assertEqual(self.release.state['local_iphone']['status'], 'installed')

    def test_prepared_identity_mismatch_is_not_reused(self):
        self.release.state.update(selected=['ios'], build='322')
        def stale(command, **kwargs):
            self.prepare(command, **kwargs)
            path = Path(command[command.index('--output') + 1]) / 'deployment.json'
            receipt = json.loads(path.read_text()); receipt['sourceRevision'] = 'other'
            controller.write_json(path, receipt)
        with patch.object(controller, 'WORK', self.directory), patch.object(controller, 'run', side_effect=stale), \
             contextlib.redirect_stdout(io.StringIO()):
            controller.prepare_release_iphone(self.release)
        self.assertEqual(self.release.state['local_iphone']['status'], 'planned')
        self.assertNotIn('receipt', self.release.state['local_iphone'])

    def test_delivery_streams_readiness_and_preserves_the_original_log(self):
        log = self.directory / 'delivery.log'
        output = io.StringIO()
        signal = 'IPHONE_DEPLOY_STATUS=waiting_for_device'
        with contextlib.redirect_stdout(output):
            controller.run([sys.executable, '-c', 'print(' + repr(signal) + ')'], log=log, live=True)
        self.assertEqual(output.getvalue(), signal + '\n')
        self.assertEqual(log.read_text(), signal + '\n')

    def test_mac_only_installs_latest_ios_version_from_pinned_source_and_retains_receipt(self):
        with patch.object(controller, 'run', side_effect=self.deploy):
            controller.install_release_iphone(self.release, 'udid')
            controller.install_release_iphone(self.release, 'udid')
        self.assertEqual(len(self.calls), 1)
        command = self.calls[0]
        self.assertEqual(command[command.index('--source-dir') + 1], str(self.release.source))
        self.assertEqual(command[command.index('--signing-dir') + 1], str(self.release.signing))
        self.assertEqual(command[command.index('--device') + 1], 'udid')
        self.assertEqual(self.release.state['local_iphone']['version'], '1.0.321')
        self.assertEqual(self.release.state['local_iphone']['status'], 'installed')

    def test_prepared_update_resumes_the_same_artifact_without_rebuilding(self):
        path = self.directory / 'iphone-1' / 'deployment.json'
        receipt = {'version': '1.0.321', 'build': '321', 'sourceRevision': 'merged-sha',
                   'phase': 'prepared', 'installed': False}
        controller.write_json(path, receipt)
        self.release.state['local_iphone'] = {'receipt': str(path), 'status': 'blocked', 'attempt': 1, 'error': 'offline'}
        def deliver(command, **kwargs):
            self.assertIn('--resume', command); self.assertNotIn('--output', command)
            self.assertEqual(command[command.index('--resume') + 1], str(path.parent))
            self.assertTrue(kwargs['live'])
            receipt.update(installed=True, installedVersionVerified=True, launched=False, device='My phone')
            controller.write_json(path, receipt)
        with patch.object(controller, 'run', side_effect=deliver):
            controller.install_release_iphone(self.release)
        self.assertEqual(self.release.state['local_iphone']['attempt'], 1)
        self.assertEqual(self.release.state['local_iphone']['status'], 'installed')
        self.assertNotIn('error', self.release.state['local_iphone'])

    def test_crash_after_verified_install_recovers_without_another_device_mutation(self):
        with patch.object(controller, 'run', side_effect=self.deploy):
            controller.install_release_iphone(self.release)
        self.release.state['local_iphone']['status'] = 'attempting'
        with patch.object(controller, 'run', side_effect=AssertionError('device operation repeated')):
            controller.install_release_iphone(self.release)
        self.assertEqual(self.release.state['local_iphone']['status'], 'installed')

    def test_unavailable_phone_can_resume_after_connection(self):
        with patch.object(controller, 'run', side_effect=RuntimeError('No available paired iPhone')):
            with self.assertRaisesRegex(RuntimeError, 'No available'):
                controller.install_release_iphone(self.release, 'udid')
        self.assertEqual(self.release.state['local_iphone']['status'], 'blocked')
        with patch.object(controller, 'run', side_effect=self.deploy):
            controller.install_release_iphone(self.release)
        self.assertEqual(self.release.state['local_iphone']['attempt'], 2)
        self.assertEqual(self.release.state['local_iphone']['status'], 'installed')
        self.assertEqual(self.calls[0][-2:], ['--device', 'udid'])

    def test_lost_verified_receipt_never_triggers_another_install(self):
        with patch.object(controller, 'run', side_effect=self.deploy):
            controller.install_release_iphone(self.release)
        Path(self.release.state['local_iphone']['receipt']).unlink()
        with patch.object(controller, 'run', side_effect=AssertionError('device operation repeated')):
            for _ in range(2):
                with self.assertRaisesRegex(RuntimeError, 'receipt is missing'):
                    controller.install_release_iphone(self.release)

    def test_wrong_version_or_source_cannot_count_as_installed(self):
        for field in ('version', 'build', 'sourceRevision'):
            with self.subTest(field=field):
                self.release.state.pop('local_iphone', None)
                def deploy(command, **kwargs):
                    self.deploy(command, **kwargs)
                    path = Path(command[command.index('--output') + 1]) / 'deployment.json'
                    receipt = json.loads(path.read_text()); receipt[field] = 'wrong'
                    controller.write_json(path, receipt)
                output = self.directory / 'iphone-1'
                if output.exists():
                    shutil.rmtree(output)
                with patch.object(controller, 'run', side_effect=deploy):
                    with self.assertRaisesRegex(RuntimeError, 'differs from'):
                        controller.install_release_iphone(self.release)

    def test_device_details_are_excluded_from_public_checkpoint(self):
        self.release.state['local_iphone'] = {'device': 'private phone', 'status': 'installed'}
        hub = object.__new__(controller.GitHub); hub.repository = 'example/app'
        hub.published_checkpoints = {}
        with patch.object(controller, 'run'):
            hub.checkpoint(self.directory / 'release.json', self.release.state)
        public = json.loads((self.directory / controller.STATE_ASSET).read_text())
        self.assertNotIn('local_iphone', public)


class LocalMacTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(); self.addCleanup(self.temp.cleanup)
        self.directory = Path(self.temp.name)
        self.app = self.directory / 'NeoAnki2.app'
        self.release = type('Release', (), {})()
        self.release.directory = self.directory
        self.release.state = {'revision': 'merged-sha', 'version': '1.0.322', 'build': '322',
                              'selected': ['homebrew'], 'phases': {'homebrew': {'status': 'published'}}}
        self.release.save = lambda: None
        self.installed = '1.0.321'; self.running = True; self.calls = []

    def plist(self):
        (self.app / 'Contents').mkdir(parents=True, exist_ok=True)
        (self.app / 'Contents/Info.plist').write_bytes(controller.plistlib.dumps(
            {'CFBundleShortVersionString': self.installed, 'CFBundleVersion': self.installed.split('.')[-1]}))

    def fake_run(self, args, log=None, check=True, **kwargs):
        self.calls.append(args[:3])
        result = lambda code: subprocess.CompletedProcess(args, code)
        if args[0] == 'pgrep':
            return result(0 if self.running else 1)
        if args[0] == 'pkill':
            self.running = False
        if args[0] == 'spctl':
            Path(log).write_text('accepted\nsource=Notarized Developer ID\n')
        return result(0) if not check else ''

    def upgrade(self, args, **kwargs):
        self.calls.append(args[:3]); self.installed = '1.0.322'; self.plist()
        return subprocess.CompletedProcess(args, 0)

    def test_upgrade_quits_the_app_verifies_it_and_launches_it_once(self):
        self.plist()
        with patch.object(controller, 'run', side_effect=self.fake_run), \
             patch.object(controller.subprocess, 'run', side_effect=self.upgrade):
            controller.upgrade_local_mac(self.release, self.app)
            controller.upgrade_local_mac(self.release, self.app)
        local = self.release.state['local_mac']
        self.assertEqual((local['status'], local['version'], local['build']), ('upgraded', '1.0.322', '322'))
        self.assertEqual([c[0] for c in self.calls], ['brew', 'brew', 'pgrep', 'pkill', 'pgrep', 'brew', 'codesign', 'spctl', 'open'])
        receipt = json.loads(Path(local['receipt']).read_text())
        self.assertEqual((receipt['launchCountAfterUpgrade'], receipt['notarizationAccepted']), (1, True))

    def test_an_app_that_never_quits_is_not_killed(self):
        self.plist()
        never = lambda args, **kwargs: self.fake_run(args, **kwargs) if args[0] != 'pkill' else subprocess.CompletedProcess(args, 0)
        with patch.object(controller, 'run', side_effect=never), \
             patch.object(controller.time, 'monotonic', side_effect=[0, 0, 61]), patch.object(controller.time, 'sleep'):
            with self.assertRaisesRegex(RuntimeError, 'did not quit'):
                controller.upgrade_local_mac(self.release, self.app)
        self.assertEqual(self.release.state['local_mac']['status'], 'blocked')
        self.assertNotIn(['brew', 'upgrade', '--cask'], self.calls)

    def test_ios_only_release_and_missing_cask_leave_the_mac_alone(self):
        self.release.state['selected'] = ['ios']
        with patch.object(controller, 'run', side_effect=AssertionError('touched the Mac')):
            controller.upgrade_local_mac(self.release, self.app)
        self.release.state['selected'] = ['homebrew']
        with patch.object(controller, 'run', return_value=subprocess.CompletedProcess([], 1)):
            controller.upgrade_local_mac(self.release, self.app)
        self.assertEqual(self.release.state['local_mac']['status'], 'not_installed')
        self.assertTrue(controller.locally_finished({**self.release.state, 'local_iphone': {'status': 'installed'}}))


class BackgroundSubmissionTests(unittest.TestCase):
    def test_apple_processing_continues_in_a_detached_resume(self):
        with tempfile.TemporaryDirectory() as directory:
            release = type('Release', (), {})()
            release.directory, release.state = Path(directory), {'version': '1.0.322'}
            args = type('Args', (), {'config': Path('/c.json'), 'signing_dir': Path('/signing')})()
            with patch.object(controller.subprocess, 'Popen') as popen:
                controller.start_background_submission(release, args)
            command = popen.call_args.args[0]
            self.assertEqual(command[2:], ['--resume', '1.0.322', '--background-submission',
                                           '--config', '/c.json', '--signing-dir', '/signing'])
            self.assertTrue(popen.call_args.kwargs['start_new_session'])

    def test_background_submission_is_only_a_resume(self):
        with self.assertRaises(SystemExit), patch('sys.stderr'):
            controller.main(['--background-submission'])


class VersionTests(unittest.TestCase):
    def test_global_version_is_above_store_brew_and_reserved_versions(self):
        class API:
            def list(self,path,**filters):
                if path=='builds':return [{'attributes':{'version':'8'}}]
                return [{'attributes':{'versionString':'1.0.2'}},{'attributes':{'versionString':'1.0.1'}}]
        baseline={'version':'1.0.319','channels':{'homebrew':{'build':'319'}}}
        self.assertEqual(controller.allocate(baseline,[],API(),'app'),('1.0.320','320'))
        self.assertEqual(controller.allocate(baseline,[{'tagName':'v1.0.321'}],API(),'app'),('1.0.322','320'))
        with self.assertRaises(ValueError):controller.allocate(baseline,[],API(),'app','1.0.2')
        baseline['build']='321'
        self.assertEqual(controller.allocate(baseline,[],API(),'app'),('1.0.320','322'))
    def test_numeric_sort_not_lexical(self):self.assertEqual(next_version(['v1.0.9','1.0.319','1.0.20']),'1.0.320')


class EntrypointTests(unittest.TestCase):
    def test_retired_publishers_cannot_publish_or_allocate_an_independent_version(self):
        root=Path(__file__).resolve().parent.parent
        for name in ('release-ios.py','release-macos-app-store.py'):
            with self.subTest(name=name):
                command=['python3',str(root/'Scripts'/name)]
                result=subprocess.run(command,capture_output=True,text=True)
                self.assertEqual(result.returncode,2,result.stderr)
                self.assertIn('./Scripts/release.sh',result.stderr)


class AppleFake:
    def __init__(self):
        self.platform='IOS';self.mutations=[];self.counter=0;self.lag_version=False
        self.builds=[{'type':'builds','id':'binary','attributes':{'version':'320','processingState':'VALID'}}]
        self.versions=[{'type':'appStoreVersions','id':'version','attributes':{'platform':'IOS','versionString':'1.0.320','appStoreState':'PREPARE_FOR_SUBMISSION','releaseType':'AFTER_APPROVAL'}}]
        self.attached={'version':None};self.subs=[];self.children={};self.locale=[];self.detail=None
    def list(self,path,**filters):
        if path=='builds':return copy.deepcopy(self.builds)
        if path.endswith('/appStoreVersions'):return copy.deepcopy(self.versions)
        if path=='reviewSubmissions':return copy.deepcopy(self.subs)
        if path.endswith('/items'):return copy.deepcopy(self.children[path.split('/')[1]])
        if path.endswith('/appStoreVersionLocalizations'):return copy.deepcopy(self.locale)
        raise AssertionError(path)
    def request(self,path,method='GET',body=None):
        parts=path.split('/')
        if method=='GET':
            if path.endswith('/relationships/build'):return {'data':self.attached[parts[1]]}
            if path.endswith('/appStoreReviewDetail'):return {'data':self.detail}
            if parts[0]=='reviewSubmissions':return {'data':copy.deepcopy(next(s for s in self.subs if s['id']==parts[1]))}
            raise AssertionError(path)
        self.mutations.append((method,path,copy.deepcopy(body)))
        data=body['data'];attrs=data.get('attributes',{})
        if method=='PATCH':
            if path.endswith('/relationships/build'):
                self.attached[parts[1]]=data;return {'data':data}
            if parts[0]=='reviewSubmissions':
                sub=next(s for s in self.subs if s['id']==parts[1])
                if attrs.get('canceled'):sub['attributes']['state']='CANCELING'
                if attrs.get('submitted'):
                    sub['attributes']['state']='WAITING_FOR_REVIEW'
                    if not self.lag_version:self.versions[0]['attributes']['appStoreState']='WAITING_FOR_REVIEW'
                return {'data':copy.deepcopy(sub)}
            if parts[0]=='appStoreVersions':
                v=next(v for v in self.versions if v['id']==parts[1]);v['attributes'].update(attrs);return {'data':copy.deepcopy(v)}
            if parts[0]=='appStoreReviewDetails':self.detail['attributes'].update(attrs);return {'data':copy.deepcopy(self.detail)}
            if parts[0]=='appStoreVersionLocalizations':return {'data':data}
        if method=='POST':
            self.counter+=1;result=dict(data,id='new'+str(self.counter))
            if path=='reviewSubmissions':
                result['attributes']=dict(attrs,state='READY_FOR_REVIEW');self.subs.append(result);self.children[result['id']]=[]
            elif path=='reviewSubmissionItems':
                result['attributes']={'state':'READY_FOR_REVIEW'}
                self.children[data['relationships']['reviewSubmission']['data']['id']].append(result)
            elif path=='appStoreReviewDetails':self.detail=result
            elif path=='appStoreVersionLocalizations':self.locale.append(result)
            elif path=='appStoreVersions':
                result['attributes']=dict(attrs,appStoreState='PREPARE_FOR_SUBMISSION')
                self.versions.append(result);self.attached[result['id']]=None
            else:raise AssertionError(path)
            return {'data':copy.deepcopy(result)}
        raise AssertionError((method,path))
    def prior_review(self):
        self.versions[0]['attributes'].update(versionString='1.0.2',appStoreState='IN_REVIEW')
        self.attached['version']={'type':'builds','id':'old-binary'}
        self.subs=[{'id':'prior','attributes':{'state':'IN_REVIEW'}}]
        self.children={'prior':[{'id':'old-item','attributes':{'state':'IN_REVIEW'},'relationships':{'appStoreVersion':{'data':{'id':'version'}}}}]}


class StoreTests(unittest.TestCase):
    def setUp(self):
        self.api=AppleFake();self.receipt={'status':'uploaded'};self.saves=[]
        self.listing=dict(copyright='2026',locale='en-US',description='Study',keywords='study',supportUrl='https://example.test/support',marketingUrl='https://example.test',reviewNotes='NeoAnki2 1.0.2 works offline',reviewContact={
            'firstName':'Tester','lastName':'Release','emailAddress':'release@example.test','phoneNumber':'+12025550123'})
        self.publisher=AppStorePublisher(self.api,'app','IOS','1.0.320','320',self.receipt,lambda:self.saves.append(copy.deepcopy(self.receipt)),self.listing,'Sync fix')
    def test_processing_does_not_create_or_submit_anything(self):
        self.api.builds[0]['attributes']['processingState']='PROCESSING'
        with self.assertRaises(Pending):self.publisher.submit()
        self.assertEqual(self.api.mutations,[])
    def test_exact_build_and_automatic_release_with_no_ui_gate(self):
        self.publisher.submit()
        self.assertEqual(self.api.attached['version']['id'],'binary')
        self.assertEqual(self.receipt['status'],'submitted')
        self.assertEqual(self.receipt['apple_state'],'WAITING_FOR_REVIEW')
        self.assertEqual(self.api.versions[0]['attributes']['releaseType'],'AFTER_APPROVAL')
    def test_first_public_release_omits_whats_new_despite_high_marketing_version(self):
        self.publisher.submit()
        localization=next(m[2]['data']['attributes'] for m in self.api.mutations if m[1]=='appStoreVersionLocalizations')
        self.assertNotIn('whatsNew',localization)
    def test_version_update_includes_whats_new_after_public_platform_history(self):
        self.api.versions.append({'id':'public','attributes':{'versionString':'1.0.319','appStoreState':'READY_FOR_SALE'}})
        self.publisher.submit()
        localization=next(m[2]['data']['attributes'] for m in self.api.mutations if m[1]=='appStoreVersionLocalizations')
        self.assertEqual(localization['whatsNew'],'Sync fix')
    def test_listing_contact_fields_use_the_app_store_review_api_schema(self):
        self.publisher.submit()
        details=self.api.detail['attributes']
        self.assertEqual({k:v for k,v in details.items() if k.startswith('contact')},{
            'contactFirstName':'Tester','contactLastName':'Release','contactEmail':'release@example.test',
            'contactPhone':'+12025550123'})
    def test_resume_does_not_duplicate_submissions_or_edit_reviewing_version(self):
        self.publisher.submit();before=copy.deepcopy(self.api.mutations)
        self.publisher.submit();self.assertEqual(self.api.mutations,before)
        self.assertEqual(len(self.api.subs),1)
    def test_acknowledged_submission_survives_version_state_lag(self):
        self.api.lag_version=True;self.publisher.submit();before=copy.deepcopy(self.api.mutations)
        self.publisher.submit();self.assertEqual(self.api.mutations,before)
    def test_cancellation_waits_for_parent_not_just_editable_version(self):
        self.api.prior_review()
        with self.assertRaises(Pending):self.publisher.submit()
        self.assertEqual(self.api.subs[0]['attributes']['state'],'CANCELING')
        self.api.versions[0]['attributes']['appStoreState']='DEVELOPER_REJECTED'
        self.api.children['prior'][0]['attributes']['state']='REMOVED'
        before=len(self.api.mutations)
        with self.assertRaises(Pending):self.publisher.submit()
        self.assertEqual(len(self.api.mutations),before)
        self.api.subs[0]['attributes']['state']='CANCELED'
        self.publisher.submit()
        self.assertEqual(self.api.versions[0]['attributes']['versionString'],'1.0.320')
        self.assertEqual(self.api.attached['version']['id'],'binary')
        self.assertEqual(self.receipt['status'],'submitted')
    def test_cancelled_submission_can_disappear_before_the_replacement_is_submitted(self):
        self.api.prior_review()
        with self.assertRaises(Pending):self.publisher.submit()
        self.api.versions[0]['attributes']['appStoreState']='DEVELOPER_REJECTED'
        self.api.subs.clear()
        self.publisher.submit()
        self.assertEqual(self.api.versions[0]['attributes']['versionString'],'1.0.320')
        self.assertEqual(self.receipt['status'],'submitted')
    def test_cancel_does_not_remove_other_review_items(self):
        self.api.prior_review();self.api.children['prior'].append({'attributes':{'state':'IN_REVIEW'},'relationships':{'appStoreVersion':{'data':{'id':'another'}}}})
        with self.assertRaisesRegex(ValueError,'other items'):self.publisher.submit()
        self.assertEqual(self.api.mutations,[])
    def test_apple_rejection_requires_actual_remediation(self):
        self.api.versions[0]['attributes']['appStoreState']='REJECTED'
        with self.assertRaisesRegex(ValueError,'written issues'):self.publisher.submit()
        self.assertEqual(self.api.mutations,[])
    def test_newer_store_version_cannot_be_downgraded(self):
        self.api.versions[0]['attributes']['versionString']='1.0.321'
        with self.assertRaisesRegex(ValueError,'newer'):self.publisher.submit()
        self.assertEqual(self.api.mutations,[])
    def test_invalid_or_changed_binary_cannot_be_submitted(self):
        self.api.builds[0]['attributes']['processingState']='INVALID'
        with self.assertRaises(ValueError):self.publisher.submit()
        self.api.builds[0]['attributes']['processingState']='VALID';self.receipt['build_id']='different'
        with self.assertRaises(ValueError):self.publisher.submit()
        self.assertEqual(self.api.mutations,[])
    def test_uncertain_create_response_resumes_the_owned_empty_draft(self):
        self.api.subs=[{'id':'saved','attributes':{'state':'READY_FOR_REVIEW'}}];self.api.children={'saved':[]};self.receipt['submission_id']='saved'
        self.publisher.submit();self.assertEqual(len(self.api.subs),1)
        self.assertEqual(self.receipt['submission_id'],'saved')
    def test_unrelated_active_submission_is_never_reused(self):
        self.api.subs=[{'id':'other','attributes':{'state':'READY_FOR_REVIEW'}}];self.api.children={'other':[]}
        with self.assertRaisesRegex(ValueError,'duplicate'):self.publisher.submit()
        self.assertEqual(len(self.api.subs),1)
    def test_old_public_and_replaced_versions_do_not_block_a_new_version(self):
        self.api.versions[0]['attributes'].update(versionString='1.0.319',appStoreState='READY_FOR_SALE')
        self.api.versions.append({'id':'old','attributes':{'versionString':'1.0.318','appStoreState':'REPLACED_WITH_NEW_VERSION'}})
        self.publisher.submit()
        self.assertEqual(self.receipt['status'],'submitted')
        self.assertNotEqual(self.receipt['version_id'],'version')
    def test_current_apple_state_field_takes_precedence(self):
        self.publisher.submit();before=copy.deepcopy(self.api.mutations)
        self.api.versions[0]['attributes'].update(appVersionState='PROCESSING_FOR_DISTRIBUTION',appStoreState='NOT_APPLICABLE')
        self.publisher.submit()
        self.assertEqual(self.receipt['apple_state'],'PROCESSING_FOR_DISTRIBUTION')
        self.assertEqual(self.api.mutations,before)
    def test_unknown_apple_state_is_never_edited(self):
        self.api.versions[0]['attributes']['appStoreState']='SOMETHING_NEW'
        with self.assertRaisesRegex(ValueError,'not editable'):self.publisher.submit()
        self.assertEqual(self.api.mutations,[])
    def test_review_draft_with_other_items_is_never_submitted(self):
        self.api.subs=[{'id':'saved','attributes':{'state':'READY_FOR_REVIEW'}}]
        self.api.children={'saved':[{'attributes':{'state':'READY_FOR_REVIEW'},'relationships':{'appStoreVersion':{'data':{'id':'version'}}}},
                                    {'attributes':{'state':'READY_FOR_REVIEW'},'relationships':{}}]}
        with self.assertRaisesRegex(ValueError,'other items'):self.publisher.submit()
        self.assertFalse(any(m[1]=='reviewSubmissions/saved' for m in self.api.mutations))


class GitHubEvidenceTests(unittest.TestCase):
    def test_only_the_latest_passing_local_validation_for_the_exact_tree_is_reusable(self):
        revision, head, tree_id = "a" * 40, "b" * 40, "c" * 40
        hub = object.__new__(controller.GitHub)
        hub.repository = "owner/repo"
        pr = {"number": 10, "merged_at": "now", "merge_commit_sha": revision, "html_url": "https://github.com/owner/repo/pull/10",
              "base": {"ref": "main"}, "head": {"sha": head}}
        passed = {"id": 30, "context": controller.VALIDATION_CONTEXT, "state": "success"}
        other = {"id": 31, "context": "Something else", "state": "success"}
        failed = {"id": 32, "context": controller.VALIDATION_CONTEXT, "state": "failure"}
        cases = (([passed], tree_id, True), ([other, passed], tree_id, True), ([passed], "d" * 40, False),
                 ([failed, passed], tree_id, False), ([other], tree_id, False), ([], tree_id, False))
        for statuses, head_tree, reusable in cases:
            with self.subTest(statuses=[s["id"] for s in statuses], head_tree=head_tree):
                def api(path):
                    if path == f"commits/{revision}/pulls":
                        return [pr]
                    if path == f"commits/{head}/statuses?per_page=100":
                        return statuses
                    self.assertEqual(path, f"git/commits/{head}")
                    return {"tree": {"sha": head_tree}}

                with patch.object(hub, "api", side_effect=api), patch.object(controller, "run", return_value=tree_id):
                    proof = hub.unit_validation(revision)
                if reusable:
                    self.assertEqual((proof["tree"], proof["head"], proof["status"], proof["pull_request"]),
                                     (tree_id, head, 30, 10))
                else:
                    self.assertIsNone(proof)

    def test_checkpoint_only_reuploads_changed_public_state(self):
        hub = object.__new__(controller.GitHub)
        hub.repository = "owner/repo"
        hub.published_checkpoints = {}
        state = {"version": "1.0.320", "status": "uploaded"}
        with tempfile.TemporaryDirectory() as folder, patch.object(controller, "run") as upload:
            path = Path(folder) / "release.json"
            hub.checkpoint(path, state)
            state["local_iphone"] = {"status": "prepared"}
            hub.checkpoint(path, state)
            self.assertEqual(upload.call_count, 1)
            state["status"] = "submitted"
            hub.checkpoint(path, state)
            self.assertEqual(upload.call_count, 2)


class RecoveryTests(unittest.TestCase):
    def release(self,selected):
        value=object.__new__(controller.Release)
        value.lock=threading.RLock();value.directory=Path('/unused');value.source=Path('/unused/source')
        value.state={'version':'1.0.320','revision':'abc','build':'320','selected':selected,'inputs':{'ios':{'phone':'a'},'mac':{'desktop':'b'}},
                     'channels':{},'phases':{c:{'status':'uploaded'} for c in selected},'notes':'Fix'}
        value.api=object();value.app_id='app';value.save=lambda remote=False:None
        value.verify_source=lambda:None
        value.github=type('Hub',(),{'history':lambda self:[{'tagName':'v1.0.320'}],
                                    'verify_release_source':lambda self,state:None,
                                    'unit_validation':lambda self,revision:None})()
        return value
    def test_lost_main_provenance_blocks_every_publication_channel(self):
        r=self.release(['ios','mac','homebrew'])
        r.github.verify_release_source=lambda state:(_ for _ in ()).throw(ValueError('source left main'))
        r.publish_store=lambda c:(_ for _ in ()).throw(AssertionError('Store published'))
        r.publish_homebrew=lambda:(_ for _ in ()).throw(AssertionError('Homebrew published'))
        with self.assertRaisesRegex(ValueError,'source left main'):r.publish()
    def test_apple_processing_does_not_roll_back_brew_or_repeat_finished_channel(self):
        r=self.release(['ios','mac','homebrew']);calls=[]
        def store(c):
            calls.append(c)
            if c=='ios':raise Pending('processing')
            r.state['phases'][c]['status']='submitted'
            r.state['channels'][c]={'version':r.state['version']}
        def homebrew():
            calls.append('homebrew')
            r.state['phases']['homebrew'].update(status='published')
            r.state['channels']['homebrew']={'version':r.state['version']}
        r.publish_store=store;r.publish_homebrew=homebrew
        errors,pending=r.publish();self.assertEqual(errors,{})
        self.assertEqual(pending,{'ios':'processing'})
        self.assertEqual(r.state['phases']['homebrew']['status'],'published')
        self.assertFalse(r.state['complete'])
        calls.clear()
        self.assertEqual(r.publish(), ({}, {'ios':'processing'}))
        self.assertEqual(calls, ['ios'])
    def test_finishing_publication_resends_the_checkpoint_a_failed_upload_missed(self):
        r=self.release(['ios','mac','homebrew']);saves=[]
        r.save=lambda remote=False:saves.append(remote)
        r.github.repository='owner/repo'
        r.publish_store=lambda c:None;r.publish_homebrew=lambda:None
        with patch.object(controller,'run') as invoke:
            self.assertEqual(r.publish(),({},{}))
            self.assertTrue(r.state['complete'])
            # A resume of the locally complete release repeats only the checkpoint and release edit.
            r.finish_publication()
        self.assertEqual(saves,[True,True])
        edit=['gh','release','edit','v1.0.320','--repo','owner/repo','--draft=false','--latest=true']
        self.assertEqual([c.args[0] for c in invoke.call_args_list],[edit,edit])
    def test_ios_only_never_calls_mac_or_homebrew(self):
        r=self.release(['ios']);r.publish_store=lambda c:(_ for _ in ()).throw(Pending('processing'))
        r.publish_homebrew=lambda:(_ for _ in ()).throw(AssertionError('Homebrew called'))
        self.assertEqual(r.publish(),({}, {'ios':'processing'}))
    def test_uploading_phase_never_rebuilds_or_reuploads(self):
        r=self.release(['ios']);r.state['phases']['ios']['status']='uploading'
        r.builder=lambda c:(_ for _ in ()).throw(AssertionError('upload repeated'))
        r.build('ios');r.export('ios')
        class Publisher:
            def __init__(self,*args):pass
            def submit(self):raise Pending('Apple has not exposed it yet')
        with patch.object(controller,'AppStorePublisher',Publisher),patch.object(controller,'listing',return_value={}):
            with self.assertRaises(Pending):r.publish_store('ios')
    def test_a_newer_global_release_stops_old_publication(self):
        r=self.release(['ios']);r.github.history=lambda:[{'tagName':'v1.0.321'}]
        r.publish_store=lambda c:(_ for _ in ()).throw(AssertionError('stale release published'))
        with self.assertRaisesRegex(RuntimeError,'newer'):r.publish()
    def test_crash_after_submission_acknowledgment_still_advances_channel_baseline(self):
        r=self.release(['ios']);r.state['phases']['ios'].update(status='submitted',build_id='binary')
        r.builder=lambda c:(_ for _ in ()).throw(AssertionError('uploaded again'))
        r.publish_store('ios')
        self.assertEqual(r.state['channels']['ios']['inputs'],{'phone':'a'})
        self.assertEqual(r.state['channels']['ios']['version'],'1.0.320')
    def test_real_errors_are_not_polled_as_apple_readiness(self):
        r=self.release(['ios']);calls=[]
        r.publish=lambda:(calls.append('publish') or ({'ios':'invalid binary'},{}))
        with patch.object(controller.time,'sleep',side_effect=AssertionError('error retried')):
            self.assertEqual(r.publish_until_ready(600),({'ios':'invalid binary'},{}))
        self.assertEqual(calls,['publish'])
    def test_independent_packages_overlap_but_api_check_waits_for_root_tests(self):
        release = self.release(["ios", "mac"])
        with tempfile.TemporaryDirectory() as directory:
            release.directory = release.source = Path(directory)
            release.state.update(tests={"": ["RootTests"], "NeoAnkiCore": ["CoreTests"]},
                                 changed_paths=["Sources/NeoAnkiAPI/Registry.swift"])
            packages_started = threading.Barrier(2, timeout=5)
            root_finished = threading.Event()

            def run(args, *, cwd=None, log=None, env=None):
                if args[0] == "xcrun":
                    return "/SDK"
                if args[1] == "test":
                    packages_started.wait()
                    if cwd == release.source:
                        root_finished.set()
                else:
                    self.assertEqual(args, ["swift", "run", "neoanki-api-reference", "check"])
                    self.assertTrue(root_finished.is_set())
                log.write_text("passed")

            with patch.object(controller, "run", side_effect=run):
                release.validate()
            self.assertEqual([item["package"] for item in release.state["validation"]], ["", "NeoAnkiCore", ""])
            self.assertEqual([item["log"] for item in release.state["validation"]],
                             ["verify-0.log", "verify-1.log", "verify-2.log"])

    def test_resume_reuses_completed_core_check_while_root_is_pending(self):
        release = self.release(["ios"])
        with tempfile.TemporaryDirectory() as directory:
            release.directory = release.source = Path(directory)
            core_log = release.directory / "verify-1.log"
            core_log.write_text("Core checks passed")
            core_entry = {"command": ["swift", "test", "--parallel", "--filter", "CoreTests"],
                          "package": "NeoAnkiCore", "log": core_log.name, "sha256": controller.sha(core_log)}
            release.state.update(tests={"": ["RootTests"], "NeoAnkiCore": ["CoreTests"]}, changed_paths=[],
                                 validation_progress=[None, core_entry])

            def run(args, *, cwd=None, log=None, env=None):
                if args[0] == "xcrun":
                    return "/SDK"
                self.assertEqual(cwd, release.source)
                log.write_text("Root checks passed")

            with patch.object(controller, "run", side_effect=run):
                release.validate()
            self.assertEqual(release.state["validation"][1], core_entry)
            self.assertEqual(core_log.read_text(), "Core checks passed")

    def test_failed_verification_is_preserved_and_never_rerun(self):
        r=self.release(['ios'])
        with tempfile.TemporaryDirectory() as folder:
            r.directory=Path(folder);r.source=Path(folder)
            r.state.update(tests={'':['SyncTests']},changed_paths=[])
            def run(args,**kwargs):
                if args[0]=='xcrun':return '/SDK'
                Path(kwargs['log']).write_text('assertion failed')
                raise RuntimeError('assertion failed')
            with patch.object(controller,'run',side_effect=run):
                with self.assertRaisesRegex(RuntimeError,'assertion failed'):r.validate()
            self.assertIn('validation_failure',r.state)
            with patch.object(controller,'run',side_effect=AssertionError('failed check rerun')):
                with self.assertRaisesRegex(RuntimeError,'failed verification'):r.validate()

    def test_exact_tree_evidence_skips_swift_test_and_is_reused_on_resume(self):
        release = self.release(["mac", "homebrew"])
        with tempfile.TemporaryDirectory() as directory:
            release.directory = Path(directory)
            release.state.update(tests={"": ["RootTests"], "NeoAnkiCore": ["CoreTests"]}, changed_paths=[])
            receipt = {"url": "https://github.com/owner/repo/pull/1", "revision": release.state["revision"]}
            with patch.object(release.github, "unit_validation", return_value=receipt) as evidence, \
                 patch.object(controller, "run", side_effect=AssertionError("tests or SDK lookup repeated")):
                release.validate()
                release.validate()
            evidence.assert_called_once_with(release.state["revision"])
            entry, = release.state["validation"]
            self.assertEqual(entry["kind"], "local_validation")
            (release.directory / entry["log"]).write_text("changed")
            with self.assertRaisesRegex(RuntimeError, "evidence changed"):
                release.validate()

    def test_ci_unit_evidence_does_not_replace_generated_api_check(self):
        release = self.release(["mac"])
        with tempfile.TemporaryDirectory() as directory:
            release.directory = Path(directory)
            release.state.update(tests={"": ["RootTests"]}, changed_paths=["Sources/NeoAnkiAPI/Registry.swift"])
            commands = []

            def run(args, *, cwd=None, log=None, env=None):
                if args[0] == "xcrun":
                    return "/SDK"
                commands.append(args)
                log.write_text("passed")

            with patch.object(release.github, "unit_validation", return_value={"url": "run"}), \
                 patch.object(controller, "run", side_effect=run):
                release.validate()
            self.assertEqual(commands, [["swift", "run", "neoanki-api-reference", "check"]])
    def test_resume_downloads_original_homebrew_artifact_instead_of_resigning(self):
        r=self.release(['homebrew'])
        with tempfile.TemporaryDirectory() as folder:
            r.directory=Path(folder)
            content=b'original signed artifact';name='NeoAnki2-1.0.320-mac-universal.dmg'
            expected=controller.hashlib.sha256(content).hexdigest()
            r.state['phases']['homebrew'].update(status='built',artifact=name,artifact_sha256=expected)
            names=[name,name+'.sha256','notarization.json'];downloads=[]
            r.github.assets=lambda v:[{'name':n} for n in names]
            def download(v,n,path):downloads.append(n);Path(path).write_bytes(content if n==name else b'receipt')
            r.github.download=download
            with patch.object(controller,'run',side_effect=AssertionError('artifact rebuilt')):r.build('homebrew')
            self.assertEqual(downloads,names)
            self.assertEqual(controller.sha(r.directory/'homebrew'/name),expected)


if __name__=='__main__':unittest.main()
