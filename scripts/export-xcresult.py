#!/usr/bin/env python3
"""Export test screenshots when xcresulttool's newer report cache is unavailable."""
import argparse
import json
from pathlib import Path
import subprocess


def walk(value):
    if isinstance(value, dict):
        yield value
        for child in value.values():
            yield from walk(child)
    elif isinstance(value, list):
        for child in value:
            yield from walk(child)


def value(node, key, default=None):
    return node.get(key, {}).get('_value', default)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('result', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)

    def read_object(identifier=None):
        command = ['xcrun', 'xcresulttool', 'get', 'object', '--legacy',
                   '--format', 'json', '--path', str(args.result)]
        if identifier:
            command += ['--id', identifier]
        return json.loads(subprocess.check_output(command))

    root = read_object()
    runs, attachments, exported = [], [], set()
    for action in root.get('actions', {}).get('_values', []):
        result = action.get('actionResult', {})
        destination = action.get('runDestination', {})
        device = destination.get('targetDeviceRecord', {})
        runs.append({
            'status': value(result, 'status'),
            'device': value(device, 'modelName'),
            'os': value(device, 'operatingSystemVersion'),
            'platform': value(device.get('platformRecord', {}), 'identifier'),
            'tests': value(result.get('metrics', {}), 'testsCount'),
            'failed': value(result.get('metrics', {}), 'testsFailedCount'),
            'warnings': [value(n, 'message') for n in walk(result.get('issues', {}))
                         if 'message' in n],
        })
        tests_ref = value(result.get('testsRef', {}), 'id')
        if not tests_ref:
            continue
        tests = read_object(tests_ref)
        for test in walk(tests):
            summary_ref = value(test.get('summaryRef', {}), 'id')
            if not summary_ref:
                continue
            summary = read_object(summary_ref)
            for attachment in walk(summary):
                if value(attachment, 'uniformTypeIdentifier') != 'public.png':
                    continue
                payload = value(attachment.get('payloadRef', {}), 'id')
                if not payload or payload in exported:
                    continue
                filename = Path(value(attachment, 'filename')).name
                subprocess.run(['xcrun', 'xcresulttool', 'export', 'object', '--legacy',
                                '--path', str(args.result), '--id', payload, '--type', 'file',
                                '--output-path', str(args.output / filename)], check=True)
                exported.add(payload)
                attachments.append({'name': value(attachment, 'name'), 'filename': filename,
                                    'test': value(test, 'identifier'),
                                    'testStatus': value(test, 'testStatus'),
                                    'timestamp': value(attachment, 'timestamp')})

    (args.output / 'manifest.json').write_text(json.dumps(attachments, indent=2) + '\n')
    (args.output.parent / 'summary.json').write_text(json.dumps({'runs': runs}, indent=2) + '\n')
    print(f'Exported {len(attachments)} screenshots to {args.output}')


if __name__ == '__main__':
    main()
