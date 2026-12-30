import json
import plistlib
import tempfile
import unittest
from pathlib import Path
from verify_candidate_bundle import verify


class CandidateBundleTests(unittest.TestCase):
    def fixture(self, root):
        app=root/'app';app.mkdir()
        resources=root/'SenLearn/Resources';(resources/'Licenses').mkdir(parents=True)
        model=root/'Models/Kokoro';model.mkdir(parents=True)
        (app/'Kokoro').mkdir()
        (root/'Models/kokoro.lock.json').write_text(json.dumps({'requiredFiles':['model.int8.onnx']}))
        for name in ('model.int8.onnx','LICENSE','SenLearn-model.json'):
            (model/name).write_bytes(name.encode());(app/'Kokoro'/name).write_bytes(name.encode())
        (resources/'ThirdPartyNotices.txt').write_bytes(b'notice');(app/'ThirdPartyNotices.txt').write_bytes(b'notice')
        (resources/'Licenses/Notice.txt').write_bytes(b'license');(app/'Notice.txt').write_bytes(b'license')
        info={'CFBundleIdentifier':'com.senlearn.app','CFBundleShortVersionString':'1.0.0','CFBundleVersion':'5','NSCameraUsageDescription':'camera','NSFaceIDUsageDescription':'auth'}
        (app/'Info.plist').write_bytes(plistlib.dumps(info))
        privacy={'NSPrivacyTracking':False,'NSPrivacyCollectedDataTypes':[], 'NSPrivacyAccessedAPITypes':[
            {'NSPrivacyAccessedAPIType':'NSPrivacyAccessedAPICategoryUserDefaults','NSPrivacyAccessedAPITypeReasons':['CA92.1']},
            {'NSPrivacyAccessedAPIType':'NSPrivacyAccessedAPICategoryFileTimestamp','NSPrivacyAccessedAPITypeReasons':['C617.1','3B52.1']}]}
        for path in (resources/'PrivacyInfo.xcprivacy',app/'PrivacyInfo.xcprivacy'):path.write_bytes(plistlib.dumps(privacy))
        return app

    def test_exact_identity_privacy_and_resource_bytes(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);app=self.fixture(root);proof=verify(root,app,'a'*40)
            self.assertEqual(proof['sourceCommit'],'a'*40)
            self.assertEqual(proof['build'],5);self.assertIn('Kokoro/model.int8.onnx',proof['resources'])
            (app/'Kokoro/model.int8.onnx').write_bytes(b'tampered')
            with self.assertRaisesRegex(ValueError,'resource differs'):verify(root,app,'a'*40)

    def test_wrong_version_and_tracking_fail_closed(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);app=self.fixture(root)
            info=plistlib.loads((app/'Info.plist').read_bytes());info['CFBundleVersion']='4';(app/'Info.plist').write_bytes(plistlib.dumps(info))
            with self.assertRaisesRegex(ValueError,'Wrong candidate'):verify(root,app,'a'*40)
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);app=self.fixture(root)
            p=plistlib.loads((app/'PrivacyInfo.xcprivacy').read_bytes());p['NSPrivacyTracking']=True;(app/'PrivacyInfo.xcprivacy').write_bytes(plistlib.dumps(p))
            with self.assertRaisesRegex(ValueError,'Unexpected privacy'):verify(root,app,'a'*40)

if __name__=='__main__':unittest.main()
