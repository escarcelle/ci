"""settled.py <reports> <bodies of closed issues>: gives each change in the reports the name of
its place, and takes out those that one of the issues names already.

The name is the file, in Go the function, the kind of change, and a checksum of its lines, of
the one above them, and of what was changed into what. It holds wherever these lines move, and
ends when one of them changes.
"""

import collections
import hashlib
import json
import pathlib
import re
import sys

found, bodies = map(pathlib.Path, sys.argv[1:])
settled = set(re.findall(r'^- \[Line .* `([^`\n]+)`$', bodies.read_text(), re.MULTILINE))
reports = json.loads(found.read_text())
seen, left_out = collections.Counter(), 0
for report in reports:
    for part in report['files']:
        kept = []
        for change in sorted(part['mutations'], key=lambda c: (c['line'], c['column'])):
            place = str(pathlib.Path(report['dir'], change['id'].rpartition('#')[0]))
            text = '\n'.join(
                [change.pop('text'), change.get('original', ''), change.get('mutated', '')]
            )
            place += '@' + hashlib.sha256(' '.join(text.split()).encode()).hexdigest()[:6]
            seen[place] += 1
            if seen[place] > 1:
                place += f'#{seen[place]}'
            if place in settled and change['status'] in {'LIVED', 'FLAKY', 'NOT COVERED'}:
                left_out += 1
            else:
                kept.append(change | {'place': place})
        part['mutations'] = kept
found.write_text(json.dumps(reports))
if left_out:
    print(
        f'\n{left_out} more stand in an earlier issue, which somebody closed because they make no difference.'
    )
