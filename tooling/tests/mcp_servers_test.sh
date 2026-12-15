#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
export MCP_TEST_REPO="$REPO_ROOT"
python3 - <<'PY'
import json
import os
from pathlib import Path
import shlex
import signal
import subprocess
import sys
import tempfile
import time
from types import SimpleNamespace

assert sys.version_info >= (3, 11), 'global MCP server tests require Python 3.11+'
ROOT = Path(os.environ['MCP_TEST_REPO'])
CLI = ROOT / 'tooling/scripts/mcp-servers.sh'
SCRIPT = ROOT / 'tooling/scripts/mcp_servers.py'
bytecode = ROOT / 'tooling/scripts/__pycache__'
bytecode_existed = bytecode.exists()

runtime = subprocess.run(['python3', '-c', 'import runpy, sys; sys.version_info = (3, 10); runpy.run_path(sys.argv[1], run_name="__main__")', str(SCRIPT)], capture_output=True, text=True)
assert runtime.returncode != 0 and 'Python 3.11' in runtime.stderr and 'Traceback' not in runtime.stderr

# Stands in for `claude mcp`. It mirrors the behaviour observed on Claude Code
# 2.1.336: the payload is stored as given, a duplicate add and a missing remove
# fail, CLAUDE_CONFIG_DIR relocates the config file, and a legacy .config.json
# in the config directory takes over from .claude.json.
STUB = r'''#!/usr/bin/env python3
import json, os, sys, time
from pathlib import Path
log = Path(os.environ["STUB_LOG"])
calls = log.read_text().splitlines() if log.exists() else []
log.write_text("".join(line + "\n" for line in calls + [json.dumps(sys.argv[1:])]))
print("host-output-canary")
print("host-output-canary", file=sys.stderr)
if os.environ.get("STUB_FAIL_AT") == str(len(calls) + 1):
    sys.exit("stub: injected host failure")
time.sleep(float(os.environ.get("STUB_SLEEP") or 0))
chosen = os.environ.get("CLAUDE_CONFIG_DIR")
if chosen:
    chosen = os.path.normpath(chosen)
legacy = Path(chosen or Path(os.environ["HOME"]) / ".claude") / ".config.json"
default = legacy if legacy.exists() else Path(chosen or os.environ["HOME"]) / ".claude.json"
config = Path(os.environ.get("STUB_CONFIG") or default)
text = config.read_text() if config.exists() else ""
data = json.loads(text) if text.strip() else {}
servers = data.setdefault("mcpServers", {})
arguments = sys.argv[1:]
during, _, victim = (os.environ.get("STUB_EDIT") or ":").partition(":")
if " ".join(arguments[1:2] + arguments[4:5]) == during:
    # Someone edits another server while this command is in flight.
    servers[victim] = {"command": victim + "-server", "args": ["serve", "--mine"], "env": {"TOKEN": "do-not-print"}}
if arguments[:4] == ["mcp", "add-json", "-s", "user"] and len(arguments) == 6:
    name, payload = arguments[4:]
    if name in servers:
        sys.exit(f"MCP server {name} already exists in user config")
    servers[name] = dict(json.loads(payload), **({"added": True} if os.environ.get("STUB_RESHAPE") else {}))
elif arguments[:4] == ["mcp", "remove", "-s", "user"] and len(arguments) == 5:
    name = arguments[4]
    if name not in servers:
        sys.exit(f'No MCP server named "{name}" in user scope')
    del servers[name]
else:
    sys.exit("stub: unexpected arguments")
config.write_text(json.dumps(data))
if os.environ.get("STUB_SWITCH_AFTER") == str(len(calls) + 1):
    legacy.parent.mkdir(exist_ok=True)
    legacy.write_text(json.dumps({"mcpServers": {"beta": {"command": "my-beta"}}}))
'''

with tempfile.TemporaryDirectory(prefix='dotagents-mcp-test-') as directory:
    root = Path(directory).resolve()
    stub = root / 'claude'
    stub.write_text(STUB)
    stub.chmod(0o755)
    registry_file = root / 'mcp.toml'
    private = ('CLAUDE_CONFIG_DIR', 'CLAUDE_BIN', 'CLAUDE_CODE_CUSTOM_OAUTH_URL', 'DOTAGENTS_MCP_FILE', 'DOTAGENTS_HOME', 'XDG_STATE_HOME')
    inherited = {key: value for key, value in os.environ.items() if key not in private}
    machines = []

    def server(name, **fields):
        entry = dict(hosts=['claude'], source='https://example.test/' + name, license='MIT',
                     command=name + '-server', args=['serve'])
        entry.update(fields)
        return '[[servers]]\nid = ' + json.dumps(name) + '\n' + ''.join(
            key + ' = ' + json.dumps(value) + '\n' for key, value in entry.items() if value is not None)

    def registry(*servers, header='schema_version = 1\n'):
        registry_file.write_text(header + ''.join(servers))

    def entry(name, args=('serve',), env=()):
        return {'type': 'stdio', 'command': name + '-server', 'args': list(args),
                'env': {key: '${' + key + '}' for key in env}}

    def machine(name, servers=None):
        base = root / name
        home, real_home = base / 'home', base / 'real-home'
        home.mkdir(parents=True)
        real_home.mkdir()
        env = dict(inherited, HOME=str(real_home), DOTAGENTS_HOME=str(home), XDG_STATE_HOME=str(base / 'state'),
                   DOTAGENTS_MCP_FILE=str(registry_file), CLAUDE_BIN=str(stub), STUB_LOG=str(base / 'calls.log'))
        box = SimpleNamespace(base=base, home=home, real_home=real_home, env=env, log=base / 'calls.log',
                              config=home / '.claude.json', state=base / 'state/dotagents/mcp-servers.json',
                              lock=base / 'state/dotagents/.mcp-servers.lock')
        if servers is not None:
            box.config.write_text(json.dumps({'numStartups': 7, 'mcpServers': servers}))
        machines.append(box)
        return box

    def run(box, *arguments, ok=True, **extra):
        result = subprocess.run([str(CLI), *arguments], capture_output=True, text=True, env=dict(box.env, **extra))
        output = result.stdout + result.stderr
        assert (result.returncode == 0) == ok, (arguments, result.returncode, output)
        # Neither a Python failure nor anything the host CLI printed may surface.
        assert 'Traceback' not in output and 'host-output-canary' not in output and 'injected' not in output, output
        return output

    def calls(box):
        return [json.loads(line)[1:] for line in box.log.read_text().splitlines()] if box.log.exists() else []

    def applied(box, config=None):
        config = config or box.config
        return json.loads(config.read_text()).get('mcpServers', {}) if config.exists() else {}

    def recorded(box):
        return json.loads(box.state.read_text())['hosts']['claude']['servers'] if box.state.exists() else None

    def excluded(box):
        return json.loads(box.state.read_text())['hosts']['claude'].get('excluded', []) if box.state.exists() else None

    def snapshot(box):
        return {str(path.relative_to(box.base)): path.read_bytes() if path.is_file() else None
                for path in sorted(box.base.rglob('*'))}

    def add(name, **shape):
        return ['add-json', '-s', 'user', name, json.dumps(entry(name, **shape), separators=(',', ':'))]

    def remove(name):
        return ['remove', '-s', 'user', name]

    hint = './tooling/scripts/mcp-servers.sh sync --host claude'
    judged = f'preview with DOTAGENTS_MCP_FILE={shlex.quote(str(registry_file))} {hint}'

    print('scenario: the repository declaration is valid')
    listing = subprocess.run([str(CLI), 'list'], capture_output=True, text=True, env=inherited)
    assert listing.returncode == 0, listing.stderr
    for row in listing.stdout.splitlines():
        name, hosts, launch, env, source = row.split('\t')
        assert name and hosts == 'claude' and launch and env and source.startswith('https://'), row
    bare = machine('bare')
    own = subprocess.run([str(CLI), 'status', '--host', 'claude'], capture_output=True, text=True,
                         env={key: value for key, value in bare.env.items() if key != 'DOTAGENTS_MCP_FILE'})
    assert own.returncode == 0 and own.stdout == f'skip: global MCP servers (claude) are not applied on this machine; preview with {hint}\n'

    print('scenario: malformed declarations are rejected before any host or record change')
    valid = server('alpha')
    malformed = {
        'newer schema': ('schema_version = 2\n', valid),
        'boolean schema': ('schema_version = true\n', valid),
        'unknown top-level field': ('schema_version = 1\nprofile = "all"\n', valid),
        'servers is not a list': ('schema_version = 1\nservers = "alpha"\n', ''),
        'broken TOML': ('schema_version = 1\n[[servers]\n', ''),
        'duplicate ID': ('schema_version = 1\n', valid + valid),
        'uppercase ID': ('schema_version = 1\n', server('Alpha')),
        'underscore ID': ('schema_version = 1\n', server('al_pha')),
        'missing hosts': ('schema_version = 1\n', server('alpha', hosts=None)),
        'empty hosts': ('schema_version = 1\n', server('alpha', hosts=[])),
        'unsupported host': ('schema_version = 1\n', server('alpha', hosts=['claude', 'codex'])),
        'repeated host': ('schema_version = 1\n', server('alpha', hosts=['claude', 'claude'])),
        'hosts is not a list': ('schema_version = 1\n', server('alpha', hosts='claude')),
        'missing command': ('schema_version = 1\n', server('alpha', command=None)),
        'empty command': ('schema_version = 1\n', server('alpha', command='')),
        'padded command': ('schema_version = 1\n', server('alpha', command=' alpha-server')),
        'args is not a list': ('schema_version = 1\n', server('alpha', args='serve')),
        'non-string arg': ('schema_version = 1\n', server('alpha', args=['serve', 1])),
        'env carries a value': ('schema_version = 1\n', server('alpha', env=['TOKEN=value'])),
        'repeated env name': ('schema_version = 1\n', server('alpha', env=['TOKEN', 'TOKEN'])),
        'env is not a list': ('schema_version = 1\n', server('alpha', env='TOKEN')),
        'invalid env name': ('schema_version = 1\n', server('alpha', env=['1TOKEN'])),
        'plain HTTP source': ('schema_version = 1\n', server('alpha', source='http://example.test/alpha')),
        'missing source': ('schema_version = 1\n', server('alpha', source=None)),
        'missing license': ('schema_version = 1\n', server('alpha', license=None)),
        'unsupported field': ('schema_version = 1\n', server('alpha', url='https://example.test/mcp')),
    }
    strict = machine('strict')
    for label, (header, body) in malformed.items():
        registry(body, header=header)
        for arguments in (['list'], ['sync', '--host', 'claude', '--apply']):
            assert run(strict, *arguments, ok=False).startswith('error: '), label
    registry_file.unlink()
    assert 'MCP registry is missing' in run(strict, 'sync', '--host', 'claude', '--apply', ok=False)
    assert not calls(strict) and not strict.state.exists() and not strict.config.exists()

    print('scenario: command line misuse is rejected')
    registry(server('alpha'), server('beta', args=['serve', '--port', '0']))
    assert 'alpha\tclaude\talpha-server serve\t-\thttps://example.test/alpha\n' in run(strict, 'list')
    for arguments in (['list', '--host', 'claude'], ['list', '--apply'], ['status', '--host', 'claude', '--apply'],
                      ['status'], ['sync'], ['remove'], ['sync', '--host', 'codex'],
                      ['sync', '--host', 'claude', '--a'], ['sync', '--host', 'claude', '--appl'],
                      ['sync', '--host', 'claude', '--apply', '--dry-run']):
        run(strict, *arguments, ok=False)
    assert not calls(strict) and not strict.state.exists() and not strict.config.exists()

    print('scenario: previews and diagnostics change nothing')
    fresh = machine('fresh', {'legacy': {'command': 'legacy-server', 'env': {'TOKEN': 'do-not-print'}}})
    before = snapshot(fresh)
    assert f'are not applied on this machine; {judged}' in run(fresh, 'status', '--host', 'claude')
    assert 'skip: global MCP servers (claude) are not applied on this machine\n' == run(fresh, 'remove', '--host', 'claude', '--apply')
    for arguments in (['sync', '--host', 'claude'], ['sync', '--host', 'claude', '--dry-run']):
        output = run(fresh, *arguments)
        assert 'plan: add alpha' in output and 'plan: add beta' in output and 'preview only' in output
        assert 'unmanaged user-scope MCP servers are left untouched: legacy' in output
        assert 'do-not-print' not in output
    assert before == snapshot(fresh) and not calls(fresh)

    print('scenario: apply adds the declaration through the host CLI and repeats cleanly')
    output = run(fresh, 'sync', '--host', 'claude', '--apply')
    assert 'applied: add alpha' in output and 'applied: add beta' in output and 'do-not-print' not in output
    assert calls(fresh) == [add('alpha'), add('beta', args=('serve', '--port', '0'))]
    assert applied(fresh)['alpha'] == entry('alpha')
    assert applied(fresh)['legacy'] == {'command': 'legacy-server', 'env': {'TOKEN': 'do-not-print'}}
    assert json.loads(fresh.config.read_text())['numStartups'] == 7
    state = json.loads(fresh.state.read_text())
    assert state['version'] == 1 and state['hosts']['claude']['config'] == str(fresh.config)
    assert recorded(fresh) == {'alpha': {'command': 'alpha-server', 'args': ['serve'], 'env': []},
                               'beta': {'command': 'beta-server', 'args': ['serve', '--port', '0'], 'env': []}}
    assert not fresh.lock.exists()
    before = snapshot(fresh)
    assert 'nothing to change' in run(fresh, 'sync', '--host', 'claude', '--apply')
    output = run(fresh, 'status', '--host', 'claude')
    assert 'ok: global MCP server (alpha)' in output and 'ok: global MCP server (beta)' in output
    assert 'legacy' in output and 'do-not-print' not in output
    assert before == snapshot(fresh) and len(calls(fresh)) == 2

    print('scenario: a changed declaration replaces only the unchanged applied server')
    registry(server('alpha', args=['serve', '--verbose']), server('beta', args=['serve', '--port', '0']))
    output = run(fresh, 'status', '--host', 'claude', ok=False)
    assert f'pending: global MCP server (alpha): the applied definition differs from the declaration; {judged}' in output
    assert 'ok: global MCP server (beta)' in output
    assert 'plan: update alpha' in run(fresh, 'sync', '--host', 'claude')
    assert len(calls(fresh)) == 2 and applied(fresh)['alpha'] == entry('alpha')
    run(fresh, 'sync', '--host', 'claude', '--apply')
    assert calls(fresh)[2:] == [remove('alpha'), add('alpha', args=('serve', '--verbose'))]
    assert applied(fresh)['alpha'] == entry('alpha', args=('serve', '--verbose'))
    assert recorded(fresh)['alpha']['args'] == ['serve', '--verbose']
    run(fresh, 'status', '--host', 'claude')

    print('scenario: a declared server changed outside dotagents blocks the whole sync and is preserved')
    edited = json.loads(fresh.config.read_text())
    edited['mcpServers']['beta']['args'] = ['serve', '--mine']
    fresh.config.write_text(json.dumps(edited))
    registry(server('alpha'), server('beta', args=['serve', '--port', '0']), server('gamma'))
    before = snapshot(fresh)
    assert 'conflict: global MCP server (beta)' in run(fresh, 'status', '--host', 'claude', ok=False)
    for arguments in (['sync', '--host', 'claude'], ['sync', '--host', 'claude', '--apply']):
        output = run(fresh, *arguments, ok=False)
        assert 'conflict: beta' in output and 'sync is blocked by beta' in output and 'applied:' not in output
    assert before == snapshot(fresh) and len(calls(fresh)) == 4

    print('scenario: a server removed by hand is restored, and a hand edit that matches is recorded')
    del edited['mcpServers']['beta']
    edited['mcpServers']['alpha'] = {'command': 'alpha-server', 'args': ['serve']}
    fresh.config.write_text(json.dumps(edited))
    registry(server('alpha'), server('beta', args=['serve', '--port', '0']), server('gamma'), server('delta'))
    output = run(fresh, 'sync', '--host', 'claude')
    assert 'plan: record alpha' in output and 'plan: add beta' in output and 'plan: add gamma' in output
    run(fresh, 'sync', '--host', 'claude', '--apply')
    assert calls(fresh)[4:] == [add('beta', args=('serve', '--port', '0')), add('delta'), add('gamma')]
    assert applied(fresh)['alpha'] == {'command': 'alpha-server', 'args': ['serve']}
    assert recorded(fresh)['alpha']['args'] == ['serve'] and set(recorded(fresh)) == {'alpha', 'beta', 'delta', 'gamma'}

    print('scenario: a retired server is removed if unchanged, let go if changed and forgotten if gone')
    edited = json.loads(fresh.config.read_text())
    edited['mcpServers']['gamma'] = dict(edited['mcpServers']['gamma'], command='my-gamma', cwd='/tmp')
    del edited['mcpServers']['delta']
    fresh.config.write_text(json.dumps(edited))
    registry(server('alpha'))
    before = snapshot(fresh)
    output = run(fresh, 'sync', '--host', 'claude')
    assert 'plan: remove beta' in output and 'plan: release gamma' in output and 'plan: forget delta' in output
    output = run(fresh, 'status', '--host', 'claude', ok=False)
    assert all(f'pending: global MCP server ({name})' in output for name in ('beta', 'gamma', 'delta'))
    assert before == snapshot(fresh) and len(calls(fresh)) == 7
    output = run(fresh, 'sync', '--host', 'claude', '--apply')
    assert all(line in output for line in ('applied: remove beta', 'applied: release gamma', 'applied: forget delta'))
    assert calls(fresh)[7:] == [remove('beta')]
    assert applied(fresh)['gamma']['command'] == 'my-gamma' and set(applied(fresh)) == {'alpha', 'gamma', 'legacy'}
    assert set(recorded(fresh)) == {'alpha'}
    assert 'left untouched: gamma, legacy' in run(fresh, 'status', '--host', 'claude')

    print('scenario: remove takes back unchanged servers and lets go of changed ones')
    registry(server('alpha'), server('beta'), server('delta'))
    run(fresh, 'sync', '--host', 'claude', '--apply')
    registry_file.unlink()  # removal owns applied state and needs no declaration
    edited = json.loads(fresh.config.read_text())
    edited['mcpServers']['beta']['env'] = {'TOKEN': 'do-not-print'}
    del edited['mcpServers']['delta']
    fresh.config.write_text(json.dumps(edited))
    before, count = snapshot(fresh), len(calls(fresh))
    output = run(fresh, 'remove', '--host', 'claude')
    assert 'plan: remove alpha' in output and 'plan: release beta' in output and 'plan: forget delta' in output
    assert 'preview only' in output and 'do-not-print' not in output and before == snapshot(fresh)
    output = run(fresh, 'remove', '--host', 'claude', '--apply')
    assert all(line in output for line in ('applied: remove alpha', 'applied: release beta', 'applied: forget delta'))
    assert 'do-not-print' not in output and calls(fresh)[count:] == [remove('alpha')]
    assert set(applied(fresh)) == {'beta', 'gamma', 'legacy'} and applied(fresh)['beta']['env'] == {'TOKEN': 'do-not-print'}
    assert not fresh.state.exists() and not fresh.lock.exists()
    assert 'skip: global MCP servers (claude) are not applied' in run(fresh, 'status', '--host', 'claude')
    assert len(calls(fresh)) == count + 1

    print('scenario: identical existing servers are recorded without a host command')
    registry(server('alpha'), server('beta'))
    adopted = machine('adopted', {'alpha': entry('alpha'), 'beta': {'command': 'beta-server', 'args': ['serve']}})
    host_before = adopted.config.read_bytes()
    assert 'plan: record alpha (already matches the declaration; it becomes managed' in run(adopted, 'sync', '--host', 'claude')
    run(adopted, 'sync', '--host', 'claude', '--apply', CLAUDE_BIN=str(root / 'missing-claude'))
    assert not calls(adopted) and adopted.config.read_bytes() == host_before
    assert set(recorded(adopted)) == {'alpha', 'beta'}
    run(adopted, 'status', '--host', 'claude')

    print('scenario: an unrecorded server with another definition blocks the first apply')
    for label, occupant in {'other args': entry('alpha', args=('other',)),
                            'extra field': dict(entry('alpha'), cwd='/tmp'),
                            'remote type': {'type': 'http', 'url': 'https://example.test/mcp'},
                            'literal env': dict(entry('alpha'), env={'TOKEN': 'do-not-print'})}.items():
        occupied = machine('occupied-' + label.replace(' ', '-'), {'alpha': occupant})
        before = snapshot(occupied)
        for arguments in (['sync', '--host', 'claude'], ['sync', '--host', 'claude', '--apply']):
            output = run(occupied, *arguments, ok=False)
            assert 'conflict: alpha' in output and 'do-not-print' not in output, label
        # The plan stays ahead of the diagnostics when one reader captures both streams.
        merged = subprocess.run([str(CLI), 'sync', '--host', 'claude'], stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                text=True, env=occupied.env).stdout
        assert merged.index('config: ') < merged.index('conflict: alpha') < merged.index('error: '), (label, merged)
        assert before == snapshot(occupied) and not calls(occupied), label

    print('scenario: an excluded server is left to this machine and the choice is remembered')
    registry(server('alpha'), server('beta'), server('gamma'))
    mine = {'command': 'my-alpha', 'args': ['--mine'], 'env': {'TOKEN': 'do-not-print'}}
    choosy = machine('choosy', {'alpha': mine, 'beta': entry('beta'), 'other': {'command': 'other-server'}})
    before = snapshot(choosy)
    output = run(choosy, 'sync', '--host', 'claude', ok=False)
    assert 'sync is blocked by alpha' in output and '--exclude NAME' in output and 'claude mcp remove -s user NAME' in output
    assert output.index('plan: record beta') < output.index('conflict: alpha') < output.index('error: sync is blocked')
    # alpha keeps its own definition, the identical beta is not adopted and gamma is added.
    output = run(choosy, 'sync', '--host', 'claude', '--exclude', 'alpha', '--exclude', 'beta')
    assert "plan: exclude alpha (kept out of this machine's sync by choice; only the apply record changes)" in output
    assert 'plan: exclude beta' in output and 'plan: add gamma' in output and 'preview only' in output
    assert 'conflict' not in output and 'record beta' not in output and 'do-not-print' not in output
    assert 'left untouched: other\n' in output
    assert before == snapshot(choosy) and not calls(choosy)
    output = run(choosy, 'sync', '--host', 'claude', '--exclude', 'alpha', '--exclude', 'beta', '--apply')
    assert all(line in output for line in ('applied: exclude alpha', 'applied: exclude beta', 'applied: add gamma'))
    assert calls(choosy) == [add('gamma')]
    assert applied(choosy)['alpha'] == mine and applied(choosy)['beta'] == entry('beta')
    assert set(recorded(choosy)) == {'gamma'} and excluded(choosy) == ['alpha', 'beta']
    # Later runs and the diagnosis follow the recorded choice without the option.
    before = snapshot(choosy)
    output = run(choosy, 'sync', '--host', 'claude', '--apply')
    assert 'excluded: alpha (this machine keeps its own server under this name)' in output and 'nothing to change' in output
    assert run(choosy, 'sync', '--host', 'claude', '--exclude', 'alpha', '--apply').endswith('nothing to change\n')
    output = run(choosy, 'status', '--host', 'claude')
    assert 'ok: global MCP server (gamma)' in output and 'left untouched: other\n' in output
    assert 'excluded: global MCP server (alpha): this machine keeps its own server under this name' in output
    assert 'excluded: global MCP server (beta)' in output and 'do-not-print' not in output
    assert before == snapshot(choosy) and len(calls(choosy)) == 1

    print('scenario: including a server again brings back the ordinary rules')
    output = run(choosy, 'sync', '--host', 'claude', '--include', 'alpha', '--apply', ok=False)
    assert 'plan: include alpha' in output and 'sync is blocked by alpha' in output and 'applied:' not in output
    assert before == snapshot(choosy)
    output = run(choosy, 'sync', '--host', 'claude', '--include', 'beta', '--apply')
    assert 'applied: include beta' in output and 'applied: record beta' in output
    assert set(recorded(choosy)) == {'beta', 'gamma'} and excluded(choosy) == ['alpha'] and len(calls(choosy)) == 1

    print('scenario: excluding a server dotagents applied lets go of it without a host command')
    output = run(choosy, 'sync', '--host', 'claude', '--exclude', 'gamma')
    assert 'plan: exclude gamma' in output
    assert 'plan: release gamma (excluded on this machine; kept on the host and no longer managed)' in output
    output = run(choosy, 'sync', '--host', 'claude', '--exclude', 'gamma', '--apply')
    assert 'applied: exclude gamma' in output and 'applied: release gamma' in output
    assert applied(choosy)['gamma'] == entry('gamma') and set(recorded(choosy)) == {'beta'}
    assert excluded(choosy) == ['alpha', 'gamma'] and len(calls(choosy)) == 1
    edited = json.loads(choosy.config.read_text())
    del edited['mcpServers']['alpha'], edited['mcpServers']['beta']
    choosy.config.write_text(json.dumps(edited))
    output = run(choosy, 'sync', '--host', 'claude', '--exclude', 'beta')
    assert 'plan: forget beta (excluded on this machine and already absent; only the apply record changes)' in output
    assert 'excluded: alpha (the declared server is not applied on this machine)' in output
    run(choosy, 'sync', '--host', 'claude', '--exclude', 'beta', '--apply')
    assert recorded(choosy) == {} and excluded(choosy) == ['alpha', 'beta', 'gamma'] and len(calls(choosy)) == 1
    assert set(applied(choosy)) == {'gamma', 'other'}

    print('scenario: an exclusion that cannot be meant is rejected before any change')
    before = snapshot(choosy)
    refused = {
        ('sync', '--host', 'claude', '--exclude', 'undeclared'): 'cannot exclude undeclared: it is not declared for claude',
        ('sync', '--host', 'claude', '--include', 'undeclared'): 'cannot include undeclared: it is not excluded on this machine',
        ('sync', '--host', 'claude', '--include', 'delta'): 'cannot include delta: it is not excluded on this machine',
        ('sync', '--host', 'claude', '--exclude', 'alpha', '--include', 'alpha'): 'cannot be excluded and included in the same run',
        ('sync', '--host', 'claude', '--exclude', 'Not_An_ID'): '--exclude and --include take a server ID',
        ('status', '--host', 'claude', '--exclude', 'alpha'): '--exclude and --include require sync',
        ('remove', '--host', 'claude', '--include', 'alpha'): '--exclude and --include require sync',
        ('list', '--exclude', 'alpha'): '--exclude and --include require sync',
    }
    registry(server('alpha'), server('beta'), server('gamma'), server('delta'))
    for arguments, message in refused.items():
        assert message in run(choosy, *arguments, ok=False), arguments
        if arguments[0] == 'sync':
            assert message in run(choosy, *arguments, '--apply', ok=False), arguments
    registry(server('alpha'), server('beta'), server('gamma'))
    assert before == snapshot(choosy) and len(calls(choosy)) == 1

    print('scenario: removal ends the exclusions with the record and a retired name stays excluded')
    registry(server('beta'), server('gamma'))  # alpha is no longer declared; its exclusion is kept but not shown
    output = run(choosy, 'status', '--host', 'claude')
    assert 'excluded: global MCP server (beta)' in output and 'alpha' not in output
    output = run(choosy, 'sync', '--host', 'claude', '--include', 'gamma', '--apply')
    assert 'applied: include gamma' in output and 'applied: record gamma' in output
    assert excluded(choosy) == ['alpha', 'beta'] and set(recorded(choosy)) == {'gamma'}
    registry_file.unlink()
    output = run(choosy, 'remove', '--host', 'claude')
    assert 'plan: include alpha (the exclusion ends with the apply record; the host is not changed)' in output
    assert 'plan: include beta' in output and 'plan: remove gamma' in output and 'preview only' in output
    run(choosy, 'remove', '--host', 'claude', '--apply')
    assert calls(choosy)[1:] == [remove('gamma')] and set(applied(choosy)) == {'other'}
    assert not choosy.state.exists() and not choosy.lock.exists()

    print('scenario: exclusions alone are a recorded choice and survive a host failure')
    registry(server('alpha'))
    only = machine('only', {'alpha': mine})
    output = run(only, 'sync', '--host', 'claude', '--exclude', 'alpha', '--apply', CLAUDE_BIN=str(root / 'missing-claude'))
    assert 'applied: exclude alpha' in output and recorded(only) == {} and excluded(only) == ['alpha'] and not calls(only)
    assert 'excluded: global MCP server (alpha)' in run(only, 'status', '--host', 'claude')
    assert 'plan: include alpha' in run(only, 'remove', '--host', 'claude')
    run(only, 'remove', '--host', 'claude', '--apply')
    assert not only.state.exists() and applied(only) == {'alpha': mine} and not calls(only)
    registry(server('alpha'), server('beta'))
    firm = machine('firm', {'alpha': mine})
    output = run(firm, 'sync', '--host', 'claude', '--exclude', 'alpha', '--apply', ok=False, STUB_FAIL_AT='1')
    assert 'applied: exclude alpha' in output and 'host command failed' in output
    assert excluded(firm) == ['alpha'] and recorded(firm) == {} and applied(firm) == {'alpha': mine}
    assert 'applied: add beta' in run(firm, 'sync', '--host', 'claude', '--apply')
    assert set(recorded(firm)) == {'beta'} and excluded(firm) == ['alpha'] and applied(firm)['alpha'] == mine
    # A record that names a server as both applied and excluded lets go of it.
    torn = machine('torn', {'alpha': entry('alpha')})
    torn.state.parent.mkdir(parents=True)
    torn.state.write_text(json.dumps({'version': 1, 'hosts': {'claude': {
        'config': str(torn.config), 'excluded': ['alpha'],
        'servers': {'alpha': {'command': 'alpha-server', 'args': ['serve'], 'env': []}}}}}))
    registry(server('alpha', args=['serve', '--new']), server('beta'))
    before = snapshot(torn)
    assert 'sync is blocked by alpha' in run(torn, 'sync', '--host', 'claude', '--include', 'alpha', '--apply', ok=False)
    assert before == snapshot(torn)
    registry(server('alpha'), server('beta'))
    assert 'pending: global MCP server (alpha): excluded on this machine; kept on the host' in run(torn, 'status', '--host', 'claude', ok=False)
    assert 'plan: release alpha (excluded on this machine' in run(torn, 'remove', '--host', 'claude')
    run(torn, 'sync', '--host', 'claude', '--apply')
    assert set(recorded(torn)) == {'beta'} and excluded(torn) == ['alpha'] and applied(torn)['alpha'] == entry('alpha')
    assert calls(torn) == [add('beta')]

    print('scenario: failed sync and removal both preserve a released server across retries')
    registry(server('alpha'), server('beta'))
    retry = machine('retry')
    run(retry, 'sync', '--host', 'claude', '--apply')
    registry(server('alpha'), server('beta'), server('gamma'))
    run(retry, 'sync', '--host', 'claude', '--exclude', 'beta', '--apply', ok=False, STUB_FAIL_AT='3')
    assert set(recorded(retry)) == {'alpha'} and excluded(retry) == ['beta']
    run(retry, 'remove', '--host', 'claude', '--apply', ok=False, STUB_FAIL_AT='4')
    assert set(recorded(retry)) == {'alpha'} and excluded(retry) == ['beta']
    assert 'excluded: beta' in run(retry, 'sync', '--host', 'claude')
    run(retry, 'remove', '--host', 'claude', '--apply')
    assert not retry.state.exists() and applied(retry) == {'beta': entry('beta')}
    assert calls(retry) == [add('alpha'), add('beta'), add('gamma'), remove('alpha'), remove('alpha')]

    print('scenario: a failed last inclusion stays diagnosable and accepts the same retry')
    registry(server('alpha'), server('beta'))
    including = machine('including')
    run(including, 'sync', '--host', 'claude', '--exclude', 'alpha', '--exclude', 'beta', '--apply')
    include_both = ('sync', '--host', 'claude', '--include', 'alpha', '--include', 'beta', '--apply')
    run(including, *include_both, ok=False, STUB_FAIL_AT='1')
    assert recorded(including) == {} and excluded(including) == []
    before = snapshot(including)
    status = run(including, 'status', '--host', 'claude', ok=False)
    assert 'pending: global MCP server (alpha)' in status and 'pending: global MCP server (beta)' in status
    assert 'apply record belongs to' in run(including, *include_both, ok=False, CLAUDE_CONFIG_DIR=str(including.base))
    assert snapshot(including) == before
    run(including, *include_both, ok=False, STUB_FAIL_AT='3')
    assert set(recorded(including)) == {'alpha'}
    status = run(including, 'status', '--host', 'claude', ok=False)
    assert 'ok: global MCP server (alpha)' in status and 'pending: global MCP server (beta)' in status
    run(including, *include_both)
    assert calls(including) == [add('alpha'), add('alpha'), add('beta'), add('beta')]
    assert set(recorded(including)) == {'alpha', 'beta'}
    run(including, 'status', '--host', 'claude')
    assert 'not excluded' in run(including, *include_both, ok=False)

    print('scenario: unfinished inclusions grant no ownership and can be cancelled')
    for action in ('remove', 'retire', 'exclude', 'sync'):
        registry(server('alpha'))
        pending = machine('pending-' + action)
        run(pending, 'sync', '--host', 'claude', '--exclude', 'alpha', '--apply')
        run(pending, 'sync', '--host', 'claude', '--include', 'alpha', '--apply', ok=False, STUB_FAIL_AT='1')
        if action == 'sync':
            run(pending, 'sync', '--host', 'claude', '--apply')
            assert set(recorded(pending)) == {'alpha'} and calls(pending) == [add('alpha'), add('alpha')]
            continue
        pending.config.write_text(json.dumps({'mcpServers': {'alpha': entry('alpha')}}))
        if action == 'retire':
            registry()
        extra = ['--exclude', 'alpha'] if action == 'exclude' else []
        run(pending, 'remove' if action == 'remove' else 'sync', '--host', 'claude', *extra, '--apply')
        assert calls(pending) == [add('alpha')] and applied(pending) == {'alpha': entry('alpha')}
        if action == 'exclude':
            assert excluded(pending) == ['alpha'] and recorded(pending) == {}
        else:
            assert not pending.state.exists()

    print('scenario: environment variables are declared by name and applied as references')
    registry(server('alpha', env=['ALPHA_TOKEN', 'ALPHA_HOME']))
    keyed = machine('keyed')
    assert 'alpha\tclaude\talpha-server serve\tALPHA_TOKEN,ALPHA_HOME\t' in run(keyed, 'list')
    output = run(keyed, 'sync', '--host', 'claude', '--apply', ALPHA_TOKEN='do-not-print')
    assert applied(keyed)['alpha']['env'] == {'ALPHA_HOME': '${ALPHA_HOME}', 'ALPHA_TOKEN': '${ALPHA_TOKEN}'}
    assert recorded(keyed)['alpha']['env'] == ['ALPHA_HOME', 'ALPHA_TOKEN']
    assert not any(b'do-not-print' in content for content in snapshot(keyed).values() if content) and 'do-not-print' not in output
    run(keyed, 'status', '--host', 'claude', ALPHA_TOKEN='do-not-print')
    literal = json.loads(keyed.config.read_text())
    literal['mcpServers']['alpha']['env']['ALPHA_TOKEN'] = 'do-not-print'
    keyed.config.write_text(json.dumps(literal))
    output = run(keyed, 'status', '--host', 'claude', ok=False)
    assert 'conflict: global MCP server (alpha)' in output and 'do-not-print' not in output

    print('scenario: additions run before any removal')
    registry(server('alpha'), server('beta'))
    ordered = machine('ordered')
    run(ordered, 'sync', '--host', 'claude', '--apply')
    registry(server('beta', args=['serve', '--verbose']), server('gamma'))
    run(ordered, 'sync', '--host', 'claude', '--apply')
    assert calls(ordered)[2:] == [add('gamma'), remove('alpha'), remove('beta'), add('beta', args=('serve', '--verbose'))]

    print('scenario: a host failure stops the run with a record of what was applied')
    registry(server('alpha'), server('beta'))
    failing = machine('failing')
    output = run(failing, 'sync', '--host', 'claude', '--apply', ok=False, STUB_FAIL_AT='2')
    assert 'applied: add alpha' in output and 'host command failed with exit status 1; run it yourself to see why: ' in output
    assert shlex.join([str(stub), 'mcp', *add('beta')]) in output
    assert set(applied(failing)) == {'alpha'} and set(recorded(failing)) == {'alpha'} and not failing.lock.exists()
    assert 'plan: add beta' in run(failing, 'sync', '--host', 'claude')
    run(failing, 'sync', '--host', 'claude', '--apply')
    assert set(applied(failing)) == set(recorded(failing)) == {'alpha', 'beta'}
    registry(server('alpha', args=['serve', '--verbose']), server('beta'))
    output = run(failing, 'sync', '--host', 'claude', '--apply', ok=False, STUB_FAIL_AT='5')
    assert 'host command failed with exit status 1' in output and 'add-json -s user alpha' in output
    # The replaced server stays recorded, so the gap is reported instead of forgotten.
    assert set(applied(failing)) == {'beta'} and set(recorded(failing)) == {'alpha', 'beta'}
    assert 'pending: global MCP server (alpha): declared but missing' in run(failing, 'status', '--host', 'claude', ok=False)
    assert 'applied: add alpha' in run(failing, 'sync', '--host', 'claude', '--apply')
    assert applied(failing)['alpha'] == entry('alpha', args=('serve', '--verbose')) and set(recorded(failing)) == {'alpha', 'beta'}
    lone = machine('lone')
    registry(server('alpha'))
    run(lone, 'sync', '--host', 'claude', '--apply')
    registry(server('alpha', args=['serve', '--verbose']))
    run(lone, 'sync', '--host', 'claude', '--apply', ok=False, STUB_FAIL_AT='3')
    assert not applied(lone) and set(recorded(lone)) == {'alpha'}
    assert 'pending: global MCP server (alpha)' in run(lone, 'status', '--host', 'claude', ok=False)

    print('scenario: a server edited during the run is left alone')
    registry(server('alpha'), server('beta'))
    racing = machine('racing')
    run(racing, 'sync', '--host', 'claude', '--apply')
    registry(server('alpha', args=['serve', '--verbose']), server('beta', args=['serve', '--verbose']))
    output = run(racing, 'sync', '--host', 'claude', '--apply', ok=False, STUB_EDIT='remove alpha:beta')
    assert 'applied: update alpha' in output and 'beta changed on the host while this run was in progress' in output
    assert 'do-not-print' not in output and len(calls(racing)) == 4 and not racing.lock.exists()
    assert applied(racing)['beta'] == {'command': 'beta-server', 'args': ['serve', '--mine'], 'env': {'TOKEN': 'do-not-print'}}
    assert recorded(racing)['beta']['args'] == ['serve'] and recorded(racing)['alpha']['args'] == ['serve', '--verbose']
    assert 'sync is blocked by beta' in run(racing, 'sync', '--host', 'claude', ok=False)

    print('scenario: a new legacy config cannot redirect the next host command')
    for action in ('remove', 'sync'):
        switched = machine('switched-' + action)
        registry(server('alpha'), server('beta'))
        run(switched, 'sync', '--host', 'claude', '--apply')
        # Switch after removing alpha. The next command would remove beta on
        # uninstall, or re-add alpha to finish its update on sync.
        registry(server('alpha', args=['new']), server('beta'))
        output = run(switched, action, '--host', 'claude', '--apply', ok=False, STUB_SWITCH_AFTER='3')
        assert 'the Claude config changed from' in output and calls(switched)[2:] == [remove('alpha')]
        assert applied(switched, switched.home / '.claude/.config.json') == {'beta': {'command': 'my-beta'}}
        assert set(applied(switched)) == {'beta'} and not switched.lock.exists()
        assert set(recorded(switched)) == ({'beta'} if action == 'remove' else {'alpha', 'beta'})

    print('scenario: a host change that lands elsewhere or in another form is not recorded')
    registry(server('alpha'))
    astray = machine('astray')
    elsewhere = astray.base / 'elsewhere.json'
    output = run(astray, 'sync', '--host', 'claude', '--apply', ok=False, STUB_CONFIG=str(elsewhere))
    assert 'does not show the change; check CLAUDE_CONFIG_DIR' in output
    assert 'alpha' in applied(astray, elsewhere) and not astray.state.exists() and not astray.lock.exists()
    reshaped = machine('reshaped')
    output = run(reshaped, 'sync', '--host', 'claude', '--apply', ok=False, STUB_RESHAPE='1')
    assert 'the host stored alpha in a form this command does not recognise' in output
    assert 'alpha' in applied(reshaped) and not reshaped.state.exists() and not reshaped.lock.exists()
    assert 'sync is blocked by alpha' in run(reshaped, 'sync', '--host', 'claude', ok=False)

    def apply_at_lock(box, **extra):
        probe = '''import os, runpy, signal, sys
from pathlib import Path
mkdir = Path.mkdir
def at_lock(path, *args, **kwargs):
    mkdir(path, *args, **kwargs)
    if path.name == ".mcp-servers.lock":
        if "STUB_REGISTRY" in os.environ:
            Path(os.environ["DOTAGENTS_MCP_FILE"]).write_text(os.environ["STUB_REGISTRY"])
        elif "STUB_SWITCH" in os.environ:
            legacy = Path(os.environ["DOTAGENTS_HOME"]) / ".claude/.config.json"
            legacy.parent.mkdir()
            legacy.write_text("{}")
        else:
            os.kill(os.getpid(), signal.SIGHUP)
Path.mkdir = at_lock
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
'''
        return subprocess.run(['python3', '-c', probe, str(SCRIPT), 'sync', '--host', 'claude', '--apply'],
                              capture_output=True, text=True, env=dict(box.env, **extra))

    print('scenario: SIGHUP at lock acquisition releases the lock before any host change')
    interrupted = machine('interrupted-acquisition')
    result = apply_at_lock(interrupted)
    assert result.returncode == 1 and result.stderr == 'error: terminated\n', result.stderr
    assert not interrupted.lock.exists() and not interrupted.state.exists() and not calls(interrupted)

    print('scenario: apply refuses a changed plan or profile at lock acquisition')
    stale = machine('stale', {'alpha': entry('alpha')})
    run(stale, 'sync', '--host', 'claude', '--apply')
    before = snapshot(stale)
    for replacement in ('', server('alpha') + server('beta', args=['other'])):
        registry(server('alpha'), server('beta'))
        result = apply_at_lock(stale, STUB_REGISTRY='schema_version = 1\n' + replacement)
        assert result.returncode == 1 and 'plan: add beta' in result.stdout and 'plan changed' in result.stderr
        assert before == snapshot(stale)
    registry(server('alpha'))
    switched = machine('switch-before-record', {'alpha': entry('alpha')})
    result = apply_at_lock(switched, STUB_SWITCH='1')
    assert result.returncode == 1 and 'plan: record alpha' in result.stdout and 'config changed' in result.stderr
    assert not switched.state.exists() and not switched.lock.exists() and not calls(switched)

    print('scenario: a stop request waits for the host command in flight, and a hung one is ended')
    registry(server('alpha'), server('beta'))
    paused = machine('paused')
    process = subprocess.Popen([str(CLI), 'sync', '--host', 'claude', '--apply'], stdout=subprocess.PIPE,
                               stderr=subprocess.STDOUT, text=True, env=dict(paused.env, STUB_SLEEP='1.5'))
    deadline = time.monotonic() + 30
    while not calls(paused) and time.monotonic() < deadline:
        time.sleep(0.05)
    assert calls(paused), 'the host command never started'
    process.send_signal(signal.SIGTERM)
    output, _ = process.communicate(timeout=60)
    assert process.returncode == 1 and 'applied: add alpha' in output and 'error: terminated' in output, output
    assert 'applied: add beta' not in output and 'Traceback' not in output and len(calls(paused)) == 1
    assert set(applied(paused)) == set(recorded(paused)) == {'alpha'} and not paused.lock.exists()
    # A stop request while reading the config ends the run immediately.
    stalled = machine('stalled', {})
    probe = r'''
import os, runpy, signal, sys
from pathlib import Path
read = Path.read_bytes
def stop_at_config(path):
    if path.name == ".claude.json":
        os.kill(os.getpid(), signal.SIGTERM)
    return read(path)
Path.read_bytes = stop_at_config
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
'''
    result = subprocess.run(['python3', '-c', probe, str(SCRIPT), 'sync', '--host', 'claude', '--apply'],
                            capture_output=True, text=True, env=stalled.env, timeout=30)
    assert result.returncode == 1 and not result.stdout and result.stderr == 'error: terminated\n', result
    assert not calls(stalled) and not stalled.state.exists() and not stalled.lock.exists()
    hung = machine('hung')
    probe = ('import sys\nsys.path.insert(0, sys.argv[1])\nimport mcp_servers\nmcp_servers.HOST_TIMEOUT = 0.5\n'
             'sys.argv = ["mcp-servers", "sync", "--host", "claude", "--apply"]\n'
             'try:\n    mcp_servers.main()\nexcept RuntimeError as error:\n    sys.exit("error: " + str(error))\n')
    stuck = subprocess.run(['python3', '-B', '-c', probe, str(SCRIPT.parent)], capture_output=True, text=True,
                           env=dict(hung.env, STUB_SLEEP='20'))
    assert stuck.returncode == 1 and 'error: host command did not finish within 0.5 seconds' in stuck.stderr, stuck.stderr
    assert len(calls(hung)) == 1 and not applied(hung) and not hung.state.exists() and not hung.lock.exists()

    print('scenario: the config file follows the host CLI and the record stays bound to it')
    registry(server('alpha'))
    relocated = machine('relocated', {'home-only': {'command': 'home-only'}})
    config_dir = relocated.home / '.claude'
    config_dir.mkdir()
    output = run(relocated, 'sync', '--host', 'claude', '--apply', CLAUDE_CONFIG_DIR=str(config_dir))
    assert f'config: {config_dir}/.claude.json' in output and 'home-only' not in output.replace(str(relocated.home), '')
    assert f'another Claude config exists at {relocated.config}' in output
    assert set(applied(relocated, config_dir / '.claude.json')) == {'alpha'} and set(applied(relocated)) == {'home-only'}
    assert json.loads(relocated.state.read_text())['hosts']['claude']['config'] == str(config_dir / '.claude.json')
    run(relocated, 'status', '--host', 'claude', CLAUDE_CONFIG_DIR=str(config_dir))
    before = snapshot(relocated)
    for arguments in (['status', '--host', 'claude'], ['sync', '--host', 'claude', '--apply'], ['remove', '--host', 'claude', '--apply']):
        assert 'the apply record belongs to' in run(relocated, *arguments, ok=False)
    assert before == snapshot(relocated) and len(calls(relocated)) == 1
    redirected = machine('redirected', {'alpha': entry('alpha')})
    run(redirected, 'sync', '--host', 'claude', '--apply')
    original = redirected.base / 'original.json'
    redirected.config.rename(original)
    other_profile = redirected.base / 'other-profile.json'
    other_profile.write_bytes(original.read_bytes())
    redirected.config.symlink_to(other_profile)
    before = snapshot(redirected)
    for action in ('status', 'sync', 'remove'):
        flags = [] if action == 'status' else ['--apply']
        assert 'the apply record belongs to' in run(redirected, action, '--host', 'claude', *flags, ok=False)
    assert before == snapshot(redirected) and not calls(redirected)
    plain = machine('plain', {'alpha': entry('alpha')})
    (plain.home / '.claude').mkdir()
    (plain.home / '.claude/.claude.json').write_text('{}')
    assert f"another Claude config exists at {plain.home / '.claude/.claude.json'}" in run(plain, 'sync', '--host', 'claude')
    aged = machine('aged', {'stale': {'command': 'stale-server'}})
    (aged.home / '.claude').mkdir()
    old = aged.home / '.claude/.config.json'
    old.write_text(json.dumps({'mcpServers': {'kept': {'command': 'kept-server'}}}))
    output = run(aged, 'sync', '--host', 'claude', '--apply')
    assert f'config: {old}' in output and f'another Claude config exists at {aged.config}' in output
    assert 'left untouched: kept' in output and 'stale' not in output
    assert set(applied(aged, old)) == {'alpha', 'kept'} and set(applied(aged)) == {'stale'}
    assert json.loads(aged.state.read_text())['hosts']['claude']['config'] == str(old)
    # The CLI normalizes the config directory before probing .config.json.
    # Resolving the symlink first would inspect .claude.json and remove the
    # unrelated server in .config.json.
    alias = machine('alias', {'alpha': entry('alpha')})
    (alias.home / 'nested/dir').mkdir(parents=True)
    (alias.home / 'link').symlink_to('nested/dir')
    old_profile = alias.home / '.config.json'
    old_profile.write_text(json.dumps({'mcpServers': {'alpha': {'command': 'keep'}}}))
    location = str(alias.home / 'link/..')
    before = snapshot(alias)
    output = run(alias, 'sync', '--host', 'claude', '--apply', ok=False, CLAUDE_CONFIG_DIR=location)
    assert f'config: {old_profile}' in output and 'conflict: alpha' in output
    assert before == snapshot(alias) and not calls(alias)
    blank = machine('blank')
    (blank.home / '.claude').mkdir()
    (blank.home / '.claude/.config.json').write_text('')
    run(blank, 'sync', '--host', 'claude', '--apply')
    assert set(applied(blank, blank.home / '.claude/.config.json')) == {'alpha'} and not blank.config.exists()
    for arguments in (['status', '--host', 'claude'], ['sync', '--host', 'claude', '--apply'], ['remove', '--host', 'claude', '--apply']):
        assert 'CLAUDE_CODE_CUSTOM_OAUTH_URL' in run(aged, *arguments, ok=False, CLAUDE_CODE_CUSTOM_OAUTH_URL='https://example.test')
    assert 'skip: ' in run(bare, 'status', '--host', 'claude', CLAUDE_CODE_CUSTOM_OAUTH_URL='https://example.test')
    assert set(applied(aged, old)) == {'alpha', 'kept'} and len(calls(aged)) == 1

    print('scenario: a missing host CLI, a held lock and damaged state fail before any change')
    unreadable = machine('unreadable-state')
    unreadable.state.parent.parent.mkdir()
    unreadable.state.parent.write_text('not a directory')
    before = snapshot(unreadable)
    for action in ('status', 'remove', 'sync'):
        flags = [] if action == 'status' else ['--apply']
        output = run(unreadable, action, '--host', 'claude', *flags, ok=False)
        assert 'error:' in output and 'skip:' not in output and before == snapshot(unreadable)

    absent = machine('absent')
    assert 'Claude Code CLI was not found' in run(absent, 'sync', '--host', 'claude', '--apply', ok=False, CLAUDE_BIN=str(root / 'missing-claude'))
    assert not absent.state.exists() and not absent.config.exists()
    absent.lock.mkdir(parents=True)
    assert 'another mcp-servers run holds' in run(absent, 'sync', '--host', 'claude', '--apply', ok=False)
    assert absent.lock.is_dir() and not calls(absent) and not absent.state.exists()
    absent.lock.rmdir()
    absent.config.write_text('{"mcpServers": ["alpha"]}')
    assert 'no readable mcpServers object' in run(absent, 'sync', '--host', 'claude', '--apply', ok=False)
    absent.config.write_text('not json')
    assert 'host config is not valid JSON' in run(absent, 'sync', '--host', 'claude', '--apply', ok=False)
    absent.config.write_text('{"mcpServers":{"alpha":{"command":"do-not-print"}},"mcpServers":{}}')
    output = run(absent, 'sync', '--host', 'claude', '--apply', ok=False)
    assert 'host config is not valid JSON' in output and 'do-not-print' not in output
    absent.config.unlink()
    os.mkfifo(absent.config)
    result = subprocess.run([str(CLI), 'sync', '--host', 'claude', '--apply'], capture_output=True,
                            text=True, env=absent.env, timeout=10)
    assert result.returncode == 1 and 'host config must be a regular file' in result.stderr, result
    absent.config.unlink()

    def record(version=1, host='claude', **changes):
        fields = dict(config=str(absent.config), servers={}, excluded=['alpha'])
        fields.update(changes)
        return json.dumps({'version': version, 'hosts': {host: fields}})

    def definition(**changes):
        fields = dict(command='beta-server', args=['serve'], env=[])
        fields.update(changes)
        return record(servers={'beta': fields})

    for damaged in ('not json', '{"version": 1, "hosts": {}}', record(2), record(True), record(1.0),
                    record(host='codex'), record(config='relative'), record(servers={'alpha': {'command': 'x'}}),
                    record().replace(', "excluded": ["alpha"]', ''), record(excluded=[]), record(excluded='alpha'),
                    record(excluded=['alpha', 'alpha']), record(excluded=['Not_An_ID']), record(servers=[]), record(kept=[]),
                    record(pending_include=[]), record(pending_include='beta'), record(pending_include=['alpha']),
                    record(pending_include=['beta', 'beta']), record(pending_include=['Not_An_ID']),
                    record().replace('"excluded":', '"excluded": ["beta"], "excluded":'),
                    definition(command=''), definition(command=' beta-server'), definition(command='beta\nserver'),
                    definition(env=['KEY', 'KEY']), definition(env=['B', 'A'])):
        absent.state.write_text(damaged)
        for arguments in (['status', '--host', 'claude'], ['sync', '--host', 'claude', '--apply'], ['remove', '--host', 'claude', '--apply']):
            assert 'invalid MCP apply record' in run(absent, *arguments, ok=False)
        assert absent.state.read_text() == damaged
    assert not calls(absent) and not absent.config.exists()

    for box in machines:
        assert not list(box.real_home.iterdir()), 'the real home must stay untouched'

assert bytecode_existed or not bytecode.exists(), 'the command must not leave bytecode in the checkout'
print('All global MCP server scenarios passed.')
PY
