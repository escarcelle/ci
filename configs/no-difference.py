"""no-difference.py <reports>: takes out of gremlins' reports what the repository's own
.github/no-difference.txt names, and prints what is wrong with that file, as Markdown.

Each line of it is the name of a place and the reason why a change there makes no
difference. The name holds for the function and for what stands on the line and on the one
above it, wherever they move, so it never covers a place that nobody has looked at. Every
place gets its name here, for the issue.
"""

import collections
import hashlib
import json
import pathlib
import sys

reports = json.loads(pathlib.Path(sys.argv[1]).read_text())
file = pathlib.Path('.github/no-difference.txt')
known = {}
for line in file.read_text().splitlines() if file.exists() else []:
    name, _, reason = line.strip().partition(' ')
    if name and not name.startswith('#'):
        known[name] = reason.strip()

seen, unnoticed = collections.Counter(), set()
for report in reports:
    for part in report['files']:
        left = []
        for change in sorted(part['mutations'], key=lambda c: (c['line'], c['column'])):
            place = str(pathlib.Path(report['dir'], change['id'].rpartition('#')[0]))
            lines = pathlib.Path(place.partition(':')[0]).read_text().splitlines()
            text = ''.join(''.join(lines[max(0, change['line'] - 2) : change['line']]).split())
            place += '@' + hashlib.sha256(text.encode()).hexdigest()[:6]
            seen[place] += 1
            if seen[place] > 1:
                place += f'#{seen[place]}'
            if change['status'] not in ('KILLED', 'SKIPPED'):
                unnoticed.add(place)
                if known.get(place):
                    continue
            left.append(change | {'place': place})
        part['mutations'] = left
pathlib.Path(sys.argv[1]).write_text(json.dumps(reports))

faults = [
    f'- `{name}` has no reason, so it does not count.'
    for name, reason in known.items()
    if not reason
]
faults += [
    f'- `{name}` is gone, or a test notices it now. Take its line out.'
    for name, reason in known.items()
    if reason and name not in unnoticed
]
if faults:
    print('\n### .github/no-difference.txt\n', *faults, sep='\n')
