"""settled.py <reports> <bodies of closed issues>: gives each change in the reports the name of
its place, and takes out those whose place one of the issues names already.

The name is the file, in Go the function, the kind of change, and a checksum of the line and
the one above it. It holds wherever these two lines move, and ends when one of them changes.
"""

import collections
import hashlib
import json
import pathlib
import re
import sys

found, bodies = map(pathlib.Path, sys.argv[1:])
settled = set(re.findall(r'`(\S+@[0-9a-f]{6}(?:#\d+)?)`', bodies.read_text()))
reports = json.loads(found.read_text())
seen, left_out = collections.Counter(), 0
for report in reports:
    for part in report['files']:
        kept = []
        for change in sorted(part['mutations'], key=lambda c: (c['line'], c['column'])):
            place = str(pathlib.Path(report['dir'], change['id'].rpartition('#')[0]))
            text = change.pop('text', None)  # stryker.sh brings it along
            if text is None:
                lines = pathlib.Path(place.partition(':')[0]).read_text().splitlines()
                text = ''.join(lines[max(0, change['line'] - 2) : change['line']])
            place += '@' + hashlib.sha256(''.join(text.split()).encode()).hexdigest()[:6]
            seen[place] += 1
            if seen[place] > 1:
                place += f'#{seen[place]}'
            if place in settled and change['status'] in {'LIVED', 'FLAKY'}:
                left_out += 1
            else:
                kept.append(change | {'place': place})
        part['mutations'] = kept
found.write_text(json.dumps(reports))
if left_out:
    print(
        f'\n{left_out} more stand in an earlier issue, which somebody closed because they make no difference.'
    )
