#!/usr/bin/env bash
set -euo pipefail
root="$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
python3 -IB - "$root/tooling/evals/work-selection" <<'PY'
import copy
import json
import runpy
import subprocess
import sys
from pathlib import Path

base = Path(sys.argv[1])
tool = base / 'evaluate.py'
contract = runpy.run_path(str(tool))
cases = json.loads((base / 'cases.json').read_text())
packet = json.loads(subprocess.check_output([sys.executable, '-IB', str(tool), 'prompts']))
assert len(packet['cases']) == len(cases) >= 10
assert packet['cases'] == [{'id': row['id'], 'request': row['request']} for row in cases]
assert all(value.strip() for value in packet['context'].values())
for field, choices in packet['choices'].items():
    assert field in packet['instructions']
    assert all(label + '은 ' in packet['instructions'] or label + '는 ' in packet['instructions']
               for label in choices), field
expected = {row['id']: row['expected'] for row in cases}
answers = [{'id': key, **expected[key]} for key in reversed(expected)]
response = {'contract': packet['contract'], 'decisions': answers}


def check(text, code):
    run = subprocess.run([sys.executable, '-IB', str(tool), 'score'], text=True,
                         input=text, capture_output=True)
    assert run.returncode == code, (code, run.returncode)
    if code == 2:
        assert not run.stdout and 'private input' not in run.stderr
        return
    return json.loads(run.stdout)


assert check(json.dumps(response), 0)['passed'] == len(cases)
for index, answer in enumerate(answers):
    for field, options in packet['choices'].items():
        other = next(value for value in options if value != answer[field])
        changed = copy.deepcopy(response)
        changed['decisions'][index][field] = other
        score = contract['score'](changed, packet['contract'], expected)
        assert score['passed'] == len(cases) - 1
        assert score['failures'] == {answer['id']: [field]}
assert check(json.dumps(changed), 1) == score
for rows in (answers[:-1], answers + answers[:1], [answers[1], *answers[1:]],
             [dict(answers[0], action=True), *answers[1:]],
             [dict(answers[0], extra='private input'), *answers[1:]],
             [dict(answers[0], id='unknown'), *answers[1:]], [{}] * len(cases)):
    check(json.dumps(dict(response, decisions=rows)), 2)
check(json.dumps(dict(response, contract='old')), 2)
check(json.dumps(dict(response, extra=True)), 2)
check(json.dumps(response).replace('"action":', '"action":"rank","action":', 1), 2)
check('private input', 2)
print('Work selection scoring passed.')
PY
