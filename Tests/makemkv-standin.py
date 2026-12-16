#!/usr/bin/env python3
"""Synthetic robot-protocol transport for tests; never decrypts or reads a disc."""
import json
import os
import signal
import shutil
import sys
import time
from pathlib import Path

base = Path(__file__).resolve().parent
config = json.loads((base / 'transport.json').read_text())
mode = (base / 'transport-mode').read_text().strip()
args = sys.argv[1:]
with (base / 'transport-calls.jsonl').open('a') as log:
    log.write(json.dumps(args) + '\n')

def record(kind, *fields):
    print(kind + ':' + ','.join(json.dumps(value, ensure_ascii=False) if isinstance(value, str) else str(value) for value in fields), flush=True)

if mode == 'signal':
    os.kill(os.getpid(), signal.SIGTERM)
if mode == 'crash':
    record('MSG', 1005, 0, 1, 'MakeMKV v2.0.0 darwin(arm64-release) started', 'ignored')
    record('MSG', 2010, 0, 0, "The program can't find any usable optical drives.", 'ignored')
    record('MSG', 3307, 0, 0, 'AACS directory not present, assuming unencrypted disc', 'ignored')
    print('Synthetic crash diagnostic on stderr', file=sys.stderr, flush=True)
    sys.exit(139)
if mode == 'error':
    record('MSG', 5000, 0, 0, 'Synthetic activation failure', 'ignored')
    sys.exit(1)
if 'info' in args:
    record('DRV', 0, 2, 999, 1, 'Synthetic USB drive', 'OTHER DISC' if mode == 'changed-disc' else 'TEST DISC', '/dev/synthetic')
    if args[-1] != 'disc:9999':
        record('TCOUNT', 2)
        for title in range(2):
            record('TINFO', title, 2, 0, 'Film, "sample"' if title == 0 else 'Bonus')
            record('TINFO', title, 9, 0, '0:00:02' if title == 0 else '0:00:01')
            record('TINFO', title, 11, 0, 1024)
            record('TINFO', title, 16, 0, '00000.mpls' if title == 0 else '00001.mpls')
            record('PRGV', 1, title + 1, 2)
    sys.exit(0)
if 'backup' in args:
    assert '--decrypt' in args and args[-2] == 'disc:0'
    stage = Path(args[-1])
    shutil.copytree(config['backup'], stage)
    if mode == 'cancel':
        (base / 'transport-started').write_text('yes')
        while True:
            time.sleep(0.05)
    record('PRGV', 100, 100, 100)
    sys.exit(0)
if 'mkv' not in args:
    sys.exit(2)
stage = Path(args[-1])
output = stage / ('sample_' + args[-2] + '.mkv')
record('PRGV', 0, 0, 100)
if mode == 'empty':
    sys.exit(0)
if mode in ('cancel', 'slow-scan'):
    output.write_bytes(b'partial')
    (base / 'transport-started').write_text('yes')
    while True:
        time.sleep(0.05)
if mode == 'corrupt':
    output.write_bytes(b'not an MKV')
else:
    shutil.copyfile(config['media'], output)
if mode == 'mutate':
    with open(config['index'], 'ab') as source:
        source.write(b'changed')
if mode == 'race':
    Path(config['race']).mkdir(exist_ok=True)
record('PRGV', 100, 100, 100)
