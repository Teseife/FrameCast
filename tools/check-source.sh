#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift test
for source in Sources/FrameCastApp/*.swift; do
  swiftc -frontend -parse "$source"
done
python3 - <<'PY'
import json
from pathlib import Path
icon = Path('Resources/AppIcon.icon')
groups = json.loads((icon / 'icon.json').read_text())['groups']
layers = [layer['image-name'] for group in groups for layer in group['layers']]
assert layers, 'The app icon has no layers'
for name in layers:
    assert (icon / 'Assets' / name).is_file(), f'Missing icon layer {name}'
# Every Swift package the app links must be credited in About FrameCast (tools/make-credits.py).
import re
credits = Path('Resources/Credits.html').read_text()
packages = re.findall(r'^  (\w+):\n    url: ', Path('project.yml').read_text(), re.M)
assert packages, 'No Swift packages found in project.yml'
for name in packages:
    assert f'<h2>{name}' in credits, f'{name} is not in Resources/Credits.html. Run tools/make-credits.py.'
print('Swift source parses, the app icon is complete and every package is credited.')
PY
