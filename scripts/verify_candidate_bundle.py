"""Verify actual built candidate identity, local model resources and privacy manifest.

This gate never signs or distributes an app. It compares packaged bytes to the
source/locally verified pinned resources; preparation verifies source archives.
"""
import argparse
import hashlib
import json
import plistlib
from pathlib import Path


def digest(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest() if hasattr(hashlib, 'file_digest') else _stream_hash(stream)


def _stream_hash(stream):
    h = hashlib.sha256()
    for chunk in iter(lambda: stream.read(1024 * 1024), b''):
        h.update(chunk)
    return h.hexdigest()


def compare(source, packaged):
    if not source.is_file() or not packaged.is_file() or packaged.is_symlink() or not source.stat().st_size:
        raise ValueError(f'Missing or invalid candidate resource: {packaged.name}')
    expected = digest(source)
    if digest(packaged) != expected or source.stat().st_size != packaged.stat().st_size:
        raise ValueError(f'Candidate resource differs: {packaged.name}')
    return {'size': packaged.stat().st_size, 'sha256': expected}


def verify(root, app, commit):
    info = plistlib.loads((app / 'Info.plist').read_bytes())
    if (info.get('CFBundleIdentifier'), info.get('CFBundleShortVersionString'), str(info.get('CFBundleVersion'))) != ('com.senlearn.app', '1.0.0', '5'):
        raise ValueError('Wrong candidate app identity/version/build')
    if not info.get('NSCameraUsageDescription') or not info.get('NSFaceIDUsageDescription') or info.get('NSAppTransportSecurity', {}).get('NSAllowsArbitraryLoads'):
        raise ValueError('Missing permission purpose or permissive networking')
    privacy = plistlib.loads((app / 'PrivacyInfo.xcprivacy').read_bytes())
    if privacy.get('NSPrivacyTracking') is not False or privacy.get('NSPrivacyCollectedDataTypes') != [] or privacy.get('NSPrivacyTrackingDomains', []):
        raise ValueError('Unexpected privacy tracking/data declaration')
    reasons = {x['NSPrivacyAccessedAPIType']: set(x['NSPrivacyAccessedAPITypeReasons']) for x in privacy['NSPrivacyAccessedAPITypes']}
    if reasons != {'NSPrivacyAccessedAPICategoryUserDefaults': {'CA92.1'}, 'NSPrivacyAccessedAPICategoryFileTimestamp': {'C617.1', '3B52.1'}}:
        raise ValueError('Unexpected required reason API declarations')
    resources = {'PrivacyInfo.xcprivacy': compare(root/'SenLearn/Resources/PrivacyInfo.xcprivacy',app/'PrivacyInfo.xcprivacy')}
    lock = json.loads((root/'Models/kokoro.lock.json').read_text())
    for name in [*lock['requiredFiles'], 'LICENSE', 'SenLearn-model.json']:
        resources['Kokoro/'+name] = compare(root/'Models/Kokoro'/name,app/'Kokoro'/name)
    for source in sorted((root/'SenLearn/Resources/Licenses').glob('*.txt')):
        resources[source.name] = compare(source,app/source.name)
    resources['ThirdPartyNotices.txt'] = compare(root/'SenLearn/Resources/ThirdPartyNotices.txt',app/'ThirdPartyNotices.txt')
    return {'product':'SenLearn','version':'1.0.0','build':5,'sourceCommit':commit,'bundleIdentifier':'com.senlearn.app',
            'privacyTracking':False,'privacyCollectedDataTypes':[],'modelLockSHA256':digest(root/'Models/kokoro.lock.json'),
            'resources':resources,'status':'built candidate resources verified; not signing or physical-device acceptance'}


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root',type=Path,default=Path('.'));parser.add_argument('--app',type=Path,required=True)
    parser.add_argument('--commit',required=True);parser.add_argument('--output',type=Path,required=True)
    a=parser.parse_args();result=verify(a.root,a.app,a.commit)
    a.output.write_text(json.dumps(result,indent=2,ensure_ascii=False)+'\n')
    print(f'Verified actual {result["version"]} build {result["build"]}, {len(result["resources"])} bundled resources and privacy declaration')

if __name__=='__main__':main()
