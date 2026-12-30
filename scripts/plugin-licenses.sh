#!/bin/bash
# Copies the licenses of the plugins whose native libraries a package carries
# into a folder, from wherever pub resolved them.
# Usage: scripts/plugin-licenses.sh <absolute folder>
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - "$1" media_kit_video melon_libtorrent <<'PY'
import json, pathlib, shutil, sys, urllib.parse
folder, *plugins = sys.argv[1:]
config = pathlib.Path('.dart_tool/package_config.json')
roots = {package['name']: package['rootUri']
         for package in json.loads(config.read_text())['packages']}
for plugin in plugins:
    uri = urllib.parse.urlparse(roots[plugin])
    root = (pathlib.Path(urllib.parse.unquote(uri.path)) if uri.scheme == 'file'
            else (config.parent / roots[plugin]).resolve())
    shutil.copyfile(root / 'LICENSE', pathlib.Path(folder) / f'{plugin}.txt')
PY
