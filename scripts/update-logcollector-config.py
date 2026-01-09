#!/usr/bin/env python3
"""Update log-collector config with sandbox_id from E2B_SANDBOX_ID env var."""

import os
import re
import sys
from pathlib import Path

config_path = Path('/usr/local/logcollector/etc/logcollector.yml')
sandbox_id = os.environ.get('E2B_SANDBOX_ID')

if not sandbox_id:
    print("Error: E2B_SANDBOX_ID not set", file=sys.stderr)
    sys.exit(1)

if not config_path.exists():
    print(f"Error: Config file not found: {config_path}", file=sys.stderr)
    sys.exit(1)

os.chmod(config_path, 0o755)

with open(config_path, 'r') as f:
    content = f.read()

if 'processors:' in content:
    if 'sandbox_id:' in content:
        content = re.sub(r'sandbox_id:\s*.*', f'sandbox_id: {sandbox_id}', content)
    else:
        if not content.rstrip().endswith('\n'):
            content += '\n'
        content += '  - add_kvs:\n'
        content += '      fields:\n'
        content += f'        sandbox_id: {sandbox_id}\n'
else:
    if not content.rstrip().endswith('\n'):
        content += '\n'
    content += 'processors:\n'
    content += '  - add_kvs:\n'
    content += '      fields:\n'
    content += f'        sandbox_id: {sandbox_id}\n'

with open(config_path, 'w') as f:
    f.write(content)

print(f"Updated {config_path} with sandbox_id: {sandbox_id}")

