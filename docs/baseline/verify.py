"""Check the #12 beta fixtures. Optional arguments replay a capture or discarded draft."""
import argparse
import base64
from copy import deepcopy
from hashlib import sha256
import json
from pathlib import Path
import subprocess

from jsonschema import Draft202012Validator
from referencing import Registry, Resource

HERE = Path(__file__).resolve().parent
BETA = '0b4508a0f69db07203ddabf1dd0a2f818a90e453'
SCHEMAS = {
    'request': 'pairing', 'pair': 'pairing', 'status': 'pairing',
    'initial': 'ws-envelope', 'license': 'license', 'payload': 'license',
}


def beta_schemas():
    # Read the original contracts even after a protocol upgrade.
    def git(*args):
        return subprocess.check_output(['git', *args], cwd=HERE.parents[1])

    tree = BETA + ':packages/protocol-schemas'
    for name in git('ls-tree', '--name-only', tree).decode().splitlines():
        if name.endswith('.schema.json'):
            yield json.loads(git('show', tree + '/' + name))


def validators(schemas):
    resources = {}
    for schema in schemas:
        Draft202012Validator.check_schema(schema)
        resources[schema['$id']] = Resource.from_contents(schema)
    registry = Registry().with_resources(resources.items())
    return {
        uri.split('/')[-1].split('.')[0]: Draft202012Validator(
            resource.contents, registry=registry, format_checker=Draft202012Validator.FORMAT_CHECKER)
        for uri, resource in resources.items()
    }


def check(label, schema, data, expected=True):
    if schema.is_valid(data) != expected:
        raise SystemExit(f'{label}: expected valid={expected}')
    print(label, 'accepted' if expected else 'rejected')


def run(beta, draft, capture):
    frames = {name: json.loads((HERE / 'beta' / f'{name}.json').read_bytes()) for name in SCHEMAS}
    for name, kind in SCHEMAS.items():
        data = frames[name]
        check(f'beta → beta {name}', beta[kind], data)
        if capture and kind != 'license':
            if json.loads((capture / f'{name}.json').read_bytes()) != data:
                raise SystemExit(f'{name}: capture differs')
        # Historical draft only. Never use this transformation in a client.
        changed = name in ('pair', 'status', 'initial')
        if draft:
            check(f'beta → draft {name}', draft[kind], data, not changed)
        if changed:
            probe = deepcopy(data)
            state = probe.get('state', probe)
            state.pop('license_key', None)
            state.update(license_tier='pro', trial_days_remaining=None)
            check(f'draft → beta {name}', beta[kind], probe, False)
            if draft:
                check(f'draft → draft {name}', draft[kind], probe)

    key = frames['license']
    if sha256(key.encode()).hexdigest() != '78f059431b6eb9d9d5255243894b761b06ba208471373c14f7a5889fb8b8d32b':
        raise SystemExit('Expected shared V1 test vector')
    if key != frames['pair']['license_key'] or key != frames['status']['license_key']:
        raise SystemExit('License mismatch')
    encoded = key.split('.')[1]
    if json.loads(base64.urlsafe_b64decode(encoded + '=' * (-len(encoded) % 4))) != frames['payload']:
        raise SystemExit('Payload mismatch')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--draft', type=Path)
    parser.add_argument('--capture', type=Path)
    args = parser.parse_args()
    draft = None
    if args.draft:
        draft = validators(json.loads(p.read_bytes()) for p in args.draft.glob('*.schema.json'))
    run(validators(beta_schemas()), draft, args.capture)
