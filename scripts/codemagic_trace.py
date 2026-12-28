"""Trace-only manual preflight. The Apple integration stays inside the CLI."""
import base64
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys

APP = '6852564378'
BUNDLE = 'de.khonager.trace'
PROFILE = 'Trace Codemagic App Store 2026'


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def asc(group, action, *args):
    command = ['app-store-connect', group, action, *args, '--json',
               '--api-server-error-retries', '1', '--api-unauthorized-retries', '1']
    # Never echo CLI JSON, an API response, private keys, or signing material.
    result = subprocess.run(command, capture_output=True, timeout=90)
    require(result.returncode == 0, f'Apple {group} {action} failed. Check integration permissions and existing records before retrying.')
    try:
        return json.loads(result.stdout)
    except ValueError:
        sys.exit(f'Unexpected CLI response for {group} {action}. Check Apple before retrying.')


def one(items, label):
    matches = list(items)
    require(len(matches) == 1, f'Expected exactly one {label}. Stopping without guessing.')
    return matches[0]


def number(builds, counter):
    major = 20  # GitHub run 20 is independently eligible for retry.
    for build in builds:
        attrs = build['attributes']
        version = attrs['version']
        require(re.fullmatch(r'[0-9]+(?:\.[0-9]+){0,2}', version), 'Review Apple build numbering.')
        current = int(version.split('.')[0])
        major = max(major, current)
        require(attrs['processingState'] != 'PROCESSING', 'An Apple build is processing.')
        require(not (attrs['processingState'] == 'VALID' and current > 15 and not attrs['expired']),
                'A newer valid Trace build already exists. Review it in TestFlight.')
    candidate = max(major + 1, int(counter))
    require(20 < candidate <= 9999, 'Review Apple build numbering.')
    return f'{candidate}.2'


def check_build():
    apps = asc('apps', 'list', '--bundle-id-identifier', BUNDLE, '--strict-match-identifier')
    app = one(apps, 'Trace App Store Connect record')
    require(app['id'] == APP and app['attributes']['bundleId'] == BUNDLE, 'Unexpected Apple app.')
    builds = asc('builds', 'list', '--app-id', APP, '--platform', 'IOS',
                 '--pre-release-version', os.environ['BUILD_NAME'])
    return number(builds, os.environ['PROJECT_BUILD_NUMBER'])


def match_identity(identities, certs):
    # security find-identity reports a SHA-1 certificate fingerprint for
    # identities that have a local private key. No private key is exported.
    fingerprint = one(re.findall(r'\) ([A-F0-9a-f]{40}) "(?:Apple Distribution|iPhone Distribution):', identities),
                      'installed distribution identity').lower()
    matches = []
    for cert in certs:
        attrs = cert['attributes']
        if attrs['certificateType'] not in ('DISTRIBUTION', 'IOS_DISTRIBUTION'):
            continue
        der = base64.b64decode(attrs['certificateContent'], validate=True)
        if hashlib.sha1(der, usedforsecurity=False).hexdigest() == fingerprint:
            matches.append((cert['id'], der))
    return one(matches, 'matching Apple distribution certificate')


def provision():
    identity = subprocess.check_output(['security', 'find-identity', '-v', '-p', 'codesigning'], text=True)
    certificate, der = match_identity(identity, asc('certificates', 'list', '--profile-type', 'IOS_APP_STORE'))
    bundle = one(asc('bundle-ids', 'list', '--bundle-id-identifier', BUNDLE,
                     '--strict-match-identifier'), 'explicit Trace bundle ID')
    require(bundle['attributes']['identifier'] == BUNDLE and
            bundle['attributes']['platform'] in ('IOS', 'UNIVERSAL'), 'Wrong Apple bundle ID.')
    profiles = asc('profiles', 'list', '--name', PROFILE)
    if not profiles:
        # The only mutation. Never create certificates, replace or revoke anything.
        entry = asc('profiles', 'create', bundle['id'], '--type', 'IOS_APP_STORE',
                    '--name', PROFILE, '--certificate-ids', certificate)
        print('Created the separate Trace Codemagic App Store 2026 profile.')
    else:
        entry = one(profiles, 'dedicated Trace profile')
    attrs = asc('profiles', 'get', entry['id'])['attributes']
    require(attrs['name'] == PROFILE and attrs['profileType'] == 'IOS_APP_STORE'
            and attrs['profileState'] == 'ACTIVE', 'Dedicated profile is invalid. No replacement attempted.')
    path = Path(os.environ['RUNNER_TEMP']) / 'Trace.mobileprovision'
    path.write_bytes(base64.b64decode(attrs['profileContent'], validate=True))
    raw = subprocess.check_output(['security', 'cms', '-D', '-i', str(path)], stderr=subprocess.DEVNULL)
    profile = plistlib.loads(raw)
    ent = profile['Entitlements']
    team = one(profile['TeamIdentifier'], 'profile team')
    require(profile['DeveloperCertificates'] == [der] and
            profile['ExpirationDate'] > dt.datetime.now(dt.timezone.utc).replace(tzinfo=None) and
            ent['application-identifier'] == team + '.' + BUNDLE and
            ent['com.apple.developer.team-identifier'] == team and not ent.get('get-task-allow')
            and not profile.get('ProvisionsAllDevices') and 'ProvisionedDevices' not in profile,
            'Profile does not authorize the selected Trace distribution identity.')
    (path.parent / 'profile.plist').write_bytes(raw)
    destination = Path.home() / 'Library/Developer/Xcode/UserData/Provisioning Profiles'
    destination.mkdir(parents=True, exist_ok=True)
    (destination / (profile['UUID'] + '.mobileprovision')).write_bytes(path.read_bytes())
    print('Verified exact Trace profile, team and distribution certificate match.')


def main():
    os.umask(0o077)
    require(os.environ.get('CM_TRIGGER_SOURCE') == 'api' and
            os.environ.get('CM_BRANCH') == 'ci/trace-codemagic' and
            os.environ.get('BUILD_NAME') == '0.1.0', 'Use the dedicated manual Trace branch.')
    candidate = check_build()
    if sys.argv[1:] == ['preflight']:
        provision()
        with open(os.environ['CM_ENV'], 'a') as env:
            print(f'TRACE_BUILD_NUMBER={candidate}', file=env)
    elif sys.argv[1:] == ['verify']:
        require(candidate == os.environ['TRACE_BUILD_NUMBER'], 'Apple build history changed during qualification.')
        tmp = Path(os.environ['RUNNER_TEMP'])
        embedded = tmp / 'verified/Payload/Runner.app/embedded.mobileprovision'
        require(embedded.read_bytes() == (tmp / 'Trace.mobileprovision').read_bytes(),
                'IPA contains a different provisioning profile.')
    else:
        sys.exit('Specify preflight or verify.')


if __name__ == '__main__':
    main()
