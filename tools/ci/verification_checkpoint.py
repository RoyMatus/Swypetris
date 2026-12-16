"""Explicit immutable local stage snapshots; never discover success from old logs.

This has the same local trust boundary as evidence.json: hashes detect accidental
changes, not an operator forging both a manifest and its expected digest.
"""
import argparse
import hashlib
import json
import math
from pathlib import Path, PureWindowsPath
import shutil
import stat
import time

SCHEMA = 1
REUSABLE = ('python', 'pester', 'quality', 'quality-reports')
DEPENDENCIES = {
    'whitespace': (), 'source-inventory': (), 'python': (), 'pester': (),
    'quality': (), 'quality-reports': ('quality',),
    'sonar': ('quality', 'quality-reports'), 'install-debug': ('quality',),
    'launcher-smoke': ('install-debug',), 'android': ('quality', 'launcher-smoke'),
}
RUNTIME_KEYS = {'python', 'powershell', 'java', 'adb', 'sdkApi', 'device', 'sonar', 'maxWorkers'}


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def load(path):
    def unique(pairs):
        result = dict(pairs)
        if len(result) != len(pairs):
            raise ValueError('Duplicate checkpoint field')
        return result

    return json.loads(path.read_text(encoding='utf-8-sig'), object_pairs_hook=unique)


def write(path, doc):
    path.write_text(json.dumps(doc, indent=2, sort_keys=True, allow_nan=False) + '\n', encoding='utf-8')


def check_link(item):
    try:
        info = item.lstat()
    except FileNotFoundError:
        return
    if (stat.S_ISLNK(info.st_mode) or getattr(info, 'st_file_attributes', 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT
            or (stat.S_ISREG(info.st_mode) and info.st_nlink > 1)):
        raise ValueError('Unsafe checkpoint link: ' + item.name)


def checked_root(directory):
    directory = directory.absolute()
    for parent in reversed(directory.parents):
        check_link(parent)
    check_link(directory)
    return directory


def bound(directory, name):
    if (not isinstance(name, str) or not name or any(ch in name for ch in '\\:\x00')
            or any(part in ('', '.', '..') or part.endswith((' ', '.')) or PureWindowsPath(part).is_reserved()
                   for part in name.split('/'))):
        raise ValueError('Unsafe checkpoint report path')
    item = directory
    check_link(item)
    for part in name.split('/'):
        item = item / part
        check_link(item)
    return item


def snapshot_files(directory):
    # Reject reparse points before descending. Path.rglob alone can hide a linked directory.
    for child in directory.iterdir():
        check_link(child)
        if child.is_dir():
            yield from snapshot_files(child)
        elif child.is_file():
            yield child
        else:
            raise ValueError('Invalid checkpoint file type')


def require_eligible(stage):
    if stage not in REUSABLE:
        raise ValueError('Checkpoint stage is not eligible for reuse')


def fingerprint(root, head, base, mode, runtime):
    from local_verification import clean, git, selection, tree
    clean(root, head, base)
    if mode not in {'PR', 'Full'} or not isinstance(runtime, dict):
        raise ValueError('Invalid checkpoint fingerprint scope/runtime')
    if not {'python', 'powershell'} <= runtime.keys() or runtime.keys() - RUNTIME_KEYS:
        raise ValueError('Missing or unsupported checkpoint runtime metadata')
    selected = selection(root, mode, head, base)
    if selected['mode'] != 'none' and not {'java', 'adb', 'sdkApi', 'device', 'sonar', 'maxWorkers'} <= runtime.keys():
        raise ValueError('Incomplete Android checkpoint runtime metadata')
    if any(value is None or value == '' for value in runtime.values()):
        raise ValueError('Incomplete checkpoint runtime metadata')
    inputs = {}
    for name in git(root, 'ls-files').splitlines():
        if name.startswith(('tools/', 'gradle/', 'config/', '.agents/skills/ci-policy/', '.agents/skills/android-test-selection/')) or name in {'build.gradle.kts', 'settings.gradle.kts', 'gradle.properties', 'gradlew', 'gradlew.bat', 'app/build.gradle.kts'}:
            item = bound(root, name)
            if item.is_file():
                inputs[name] = digest(item)
    return dict(schema=SCHEMA, head=head, base=base, sourceTree=tree(root, head),
                mode=mode, selection=selected, platform='Windows', inputs=inputs, runtime=runtime)


def validate_fingerprint(doc):
    if not isinstance(doc, dict) or type(doc.get('schema')) is not int or doc['schema'] != SCHEMA or doc.get('platform') != 'Windows' or doc.get('mode') not in {'PR', 'Full'}:
        raise ValueError('Invalid checkpoint fingerprint')
    for name in ('head', 'base', 'sourceTree'):
        if not isinstance(doc.get(name), str) or len(doc[name]) != 40 or any(c not in '0123456789abcdef' for c in doc[name]):
            raise ValueError('Invalid checkpoint source identity')
    if not isinstance(doc.get('selection'), dict) or not isinstance(doc.get('inputs'), dict) or not isinstance(doc.get('runtime'), dict):
        raise ValueError('Incomplete checkpoint fingerprint')
    runtime = doc['runtime']
    if not {'python', 'powershell'} <= runtime.keys() <= RUNTIME_KEYS or not all(runtime.values()):
        raise ValueError('Incomplete checkpoint runtime')
    if doc['selection'].get('mode') not in {'none', 'selected', 'full'}:
        raise ValueError('Invalid checkpoint selection')
    if doc['selection']['mode'] != 'none' and runtime.keys() != RUNTIME_KEYS:
        raise ValueError('Missing Android checkpoint runtime')
    if not doc['inputs'] or any(not isinstance(value, str) or len(value) != 64 or
                                any(c not in '0123456789abcdef' for c in value) for value in doc['inputs'].values()):
        raise ValueError('Missing or invalid checkpoint inputs')


def validate_dependencies(stage, dependencies):
    if stage not in DEPENDENCIES or not isinstance(dependencies, dict) or set(dependencies) != set(DEPENDENCIES[stage]):
        raise ValueError('Incomplete checkpoint stage dependencies')
    if any(not isinstance(value, str) or len(value) != 64 or any(c not in '0123456789abcdef' for c in value) for value in dependencies.values()):
        raise ValueError('Invalid checkpoint dependency hash')


def record(store, identity, stage, check, reports, files, dependencies=None, origin=None):
    """Record passed/failed attempts without overwriting previous diagnostics."""
    validate_fingerprint(identity)
    dependencies = dependencies or {}
    validate_dependencies(stage, dependencies)
    if check.get('name') != stage or check.get('result') not in {'passed', 'failed'} or 'reuse' in check:
        raise ValueError('Invalid original checkpoint result')
    duration = check.get('durationSeconds')
    if type(duration) not in (int, float) or not math.isfinite(duration) or duration < 0:
        raise ValueError('Invalid original checkpoint duration')
    if not isinstance(files, list) or not files or len(files) != len(set(files)) or check.get('log') not in files:
        raise ValueError('Missing or duplicated checkpoint reports')
    store, reports = checked_root(store), checked_root(reports)
    if store.exists():
        raise ValueError('Checkpoint snapshot already exists')
    store.mkdir(parents=True)
    try:
        hashes = {}
        for name in files:
            source = bound(reports, name)
            if not source.is_file():
                raise ValueError('Missing checkpoint report: ' + name)
            target = bound(store / 'files', name)
            target.parent.mkdir(parents=True, exist_ok=True)
            hashes[name] = digest(source)
            copy_verified(source, target, hashes[name], [])
        path = store / 'checkpoint.json'
        write(path, dict(schema=SCHEMA, fingerprint=identity, stage=stage, check=check,
                         files=hashes, dependencies=dependencies, origin=origin or str(reports.resolve())))
        return dict(checkpoint=str(path), checkpointSha256=digest(path))
    except BaseException:
        shutil.rmtree(store)
        raise


def validate_snapshot(path, expected_hash, identity, dependencies):
    checked_root(path)
    if path.name != 'checkpoint.json' or not path.is_file() or digest(path) != expected_hash:
        raise ValueError('Missing or altered checkpoint manifest')
    doc = load(path)
    if not isinstance(doc, dict):
        raise ValueError('Invalid checkpoint manifest')
    validate_fingerprint(doc.get('fingerprint'))
    if type(doc.get('schema')) is not int or doc['schema'] != SCHEMA or doc['fingerprint'] != identity:
        raise ValueError('Incompatible checkpoint inputs/runtime')
    stage = doc.get('stage')
    validate_dependencies(stage, doc.get('dependencies'))
    if doc['dependencies'] != dependencies:
        raise ValueError('Incompatible checkpoint dependency results')
    require_eligible(stage)
    check = doc.get('check', {})
    if check.get('name') != stage or check.get('result') != 'passed' or 'reuse' in check:
        raise ValueError('Checkpoint stage did not pass')
    duration = check.get('durationSeconds')
    if type(duration) not in (int, float) or not math.isfinite(duration) or duration < 0:
        raise ValueError('Invalid checkpoint original duration')
    files = doc.get('files', {})
    if not isinstance(files, dict) or not files or check.get('log') not in files:
        raise ValueError('Incomplete checkpoint reports')
    if not isinstance(doc.get('origin'), str) or not doc['origin'].strip():
        raise ValueError('Missing checkpoint origin')
    if len({name.casefold() for name in files}) != len(files):
        raise ValueError('Duplicate checkpoint output path')
    check_outputs(stage, files, check['log'])
    for name, value in files.items():
        item = bound(path.parent / 'files', name)
        if not item.is_file() or digest(item) != value:
            raise ValueError('Missing or altered checkpoint report: ' + name)
        if name == check['log'] and not item.read_text(encoding='utf-8-sig').strip():
            raise ValueError('Empty checkpoint log')
    actual = {p.relative_to(path.parent).as_posix() for p in snapshot_files(path.parent)}
    if actual != {'checkpoint.json'} | {'files/' + name for name in files}:
        raise ValueError('Unbound checkpoint report files')
    return doc


def check_outputs(stage, files, log):
    if log != stage + '.log':
        raise ValueError('Foreign checkpoint log')
    if stage != 'quality':
        if set(files) != {log}:
            raise ValueError('Unbound checkpoint stage output')
        return
    from full_regression_proof import quality_names
    quality_names({'quality/' + name.removeprefix('app/build/') for name in files})
    if not {'app/build/outputs/apk/debug/app-debug.apk',
            'app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk'} <= files.keys():
        raise ValueError('Missing checkpoint APK')
    allowed = ('app/build/outputs/apk/', 'app/build/reports/jacoco/', 'app/build/reports/detekt/',
               'app/build/test-results/testDebugUnitTest/')
    if any(name not in {log, 'app/build/reports/lint-results-debug.xml'} and not name.startswith(allowed)
           for name in files):
        raise ValueError('Foreign quality checkpoint output')


def check_live_outputs(root, files):
    if not root:
        raise ValueError('Live build root required for quality reuse')
    root = checked_root(root)
    for name, value in files.items():
        if name.startswith('app/build/'):
            live = bound(root, name)
            if not live.is_file() or digest(live) != value:
                raise ValueError('Live quality output changed: ' + name)


def copy_verified(source, target, expected, created):
    target.parent.mkdir(parents=True, exist_ok=True)
    with source.open('rb') as src, target.open('xb') as dst:
        created.append(target)
        shutil.copyfileobj(src, dst)
    if digest(target) != expected:
        raise ValueError('Checkpoint changed during copy')


def reuse(path, expected_hash, identity, destination, dependencies=None, *, root=None, stage=None):
    """Export a validated snapshot or remove this attempt's partial copies."""
    started = time.monotonic()
    dependencies = dependencies or {}
    doc = validate_snapshot(path, expected_hash, identity, dependencies)
    if stage is not None and doc['stage'] != stage:
        raise ValueError('Foreign checkpoint stage')
    stage = doc['stage']
    destination = checked_root(destination)
    if destination.is_relative_to(path.parent.absolute()) or path.parent.absolute().is_relative_to(destination):
        raise ValueError('Checkpoint export requires disjoint paths')
    target = bound(destination, 'checkpoints/' + stage)
    if target.exists():
        raise ValueError('Destination checkpoint already exists')
    if stage == 'quality':
        check_live_outputs(root, doc['files'])
    elif stage == 'quality-reports':
        quality = bound(destination, 'checkpoints/quality/checkpoint.json')
        parent = validate_snapshot(quality, dependencies['quality'], identity, {})
        if parent['stage'] != 'quality':
            raise ValueError('Wrong quality dependency')
        check_live_outputs(root, parent['files'])
        for name, value in parent['files'].items():
            if digest(bound(destination, name)) != value:
                raise ValueError('Stale exported quality dependency')

    exports = []
    for name, value in doc['files'].items():
        report = bound(destination, name)
        if report.exists():
            if not report.is_file() or digest(report) != value:
                raise ValueError('Conflicting checkpoint export: ' + name)
        else:
            exports.append((name, report, value))
    created = []
    directories = set()
    for _, report, _ in exports:
        for directory in report.parents:
            if directory == destination or directory.exists():
                break
            directories.add(directory)
    target.mkdir(parents=True)
    try:
        for name, value in doc['files'].items():
            copy_verified(bound(path.parent / 'files', name), bound(target / 'files', name), value, created)
        for name, report, value in exports:
            copy_verified(bound(target / 'files', name), report, value, created)
        # Publish the manifest last. An interrupted copy is never a reusable snapshot.
        copy_verified(path, target / 'checkpoint.json', expected_hash, created)
        return dict(doc['check'], reuse=dict(checkpoint=f'checkpoints/{stage}/checkpoint.json',
                    checkpointSha256=expected_hash, origin=doc['origin'], originalDurationSeconds=doc['check']['durationSeconds'],
                    validationSeconds=time.monotonic() - started))
    except BaseException:
        for item in reversed(created):
            item.unlink(missing_ok=True)
        shutil.rmtree(target)
        for directory in sorted(directories, key=lambda p: len(p.parts), reverse=True):
            if directory.is_dir() and not any(directory.iterdir()):
                directory.rmdir()
        raise


def validate_reused_checks(path, doc):
    """Additional integrity validation; final schema-one gate remains mandatory."""
    checks = {check['name']: check for check in doc['checks']}

    def validate_stage(stage, identity):
        dependency_hashes = {}
        for name in DEPENDENCIES.get(stage, ()):
            dependency_path = f'checkpoints/{name}/checkpoint.json'
            if dependency_path not in doc['files']:
                raise ValueError('Missing reused checkpoint dependency')
            dependency_hashes[name] = doc['files'][dependency_path]
            validate_stage(name, identity)
        relative = f'checkpoints/{stage}/checkpoint.json'
        if relative not in doc['files'] or stage not in checks:
            raise ValueError('Missing reused checkpoint stage')
        original = validate_snapshot(bound(path.parent, relative), doc['files'][relative], identity, dependency_hashes)
        if original['stage'] != stage:
            raise ValueError('Foreign checkpoint stage')
        if {k: v for k, v in checks[stage].items() if k != 'reuse'} != original['check']:
            raise ValueError('Reused checkpoint result/provenance changed')
        for name, value in original['files'].items():
            if doc['files'].get(name) != value:
                raise ValueError('Reused checkpoint exported report changed')
        return original

    for check in doc['checks']:
        claim = check.get('reuse')
        if 'reuse' not in check:
            continue
        require_eligible(check['name'])
        if not isinstance(claim, dict) or claim.get('checkpoint') not in doc['files'] or doc['files'][claim['checkpoint']] != claim.get('checkpointSha256'):
            raise ValueError('Unbound reuse checkpoint')
        if 'fingerprint.json' not in doc['files']:
            raise ValueError('Missing bound current checkpoint fingerprint')
        validation_time = claim.get('validationSeconds', 0)
        if type(validation_time) not in (int, float) or not math.isfinite(validation_time) or validation_time < 0:
            raise ValueError('Invalid checkpoint validation time')
        identity = load(bound(path.parent, 'fingerprint.json'))
        validate_fingerprint(identity)
        if 'runtime.json' in doc['files'] and load(bound(path.parent, 'runtime.json')) != identity['runtime']:
            raise ValueError('Incompatible checkpoint runtime metadata')
        # Promotion intentionally changes head to the identical-tree main commit;
        # copied original evidence still validates its exact source identity.
        expected_head = doc.get('promotion', {}).get('sourceHead', doc['head'])
        if any(identity.get(key) != value for key, value in dict(head=expected_head, base=doc['base'], mode=doc['mode'], selection=doc['selection']).items()):
            raise ValueError('Reuse checkpoint source/scope mismatch')
        if claim['checkpoint'] != f'checkpoints/{check["name"]}/checkpoint.json':
            raise ValueError('Reuse checkpoint stage/path mismatch')
        original = validate_stage(check['name'], identity)
        if claim.get('originalDurationSeconds') != original['check']['durationSeconds'] or claim.get('origin') != original['origin']:
            raise ValueError('Reused checkpoint result/provenance changed')


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('action', choices=['fingerprint', 'record', 'reuse'])
    for name in ('root', 'runtime', 'fingerprint', 'store', 'check', 'reports', 'files', 'dependencies', 'checkpoint', 'destination'):
        parser.add_argument('--' + name, type=Path)
    for name in ('head', 'base', 'mode', 'stage', 'checkpoint-sha256', 'origin'):
        parser.add_argument('--' + name)
    args = parser.parse_args()
    if args.action == 'fingerprint':
        result = dict(fingerprint(args.root, args.head, args.base, args.mode, load(args.runtime)),
                      reusableStages=REUSABLE)
    elif args.action == 'record':
        result = record(args.store, load(args.fingerprint), args.stage, load(args.check), args.reports,
                        load(args.files), load(args.dependencies) if args.dependencies else {}, args.origin)
    else:
        if args.stage not in REUSABLE or args.root is None:
            parser.error('reuse requires an eligible stage and project root')
        result = reuse(args.checkpoint, args.checkpoint_sha256, load(args.fingerprint), args.destination,
                       load(args.dependencies) if args.dependencies else {}, root=args.root, stage=args.stage)
    print(json.dumps(result, allow_nan=False))


if __name__ == '__main__':
    main()
