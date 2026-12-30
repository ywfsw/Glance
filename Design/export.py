# Run only when updating the artwork: uv run --with resvg-py python Design/export.py
from pathlib import Path
import json
import resvg_py

root = Path(__file__).resolve().parent
icons = root.parent / 'Glance/Assets.xcassets/AppIcon.appiconset'
for image in json.loads((icons / 'Contents.json').read_text())['images']:
    size = int(image['size'].split('x')[0]) * int(image['scale'][0])
    (icons / image['filename']).write_bytes(resvg_py.svg_to_bytes(
        svg_path=str(root / 'Glance.svg'), width=size, height=size))
