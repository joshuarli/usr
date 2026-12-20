#!/usr/bin/env python3
"""Coordinator merge: shard files -> catalog/merged.json.
Protected wins over unknown on duplicate ids. Ids are canonicalized
to the plist's internal Label where it differs from the filename.
Read-only; run from tools/debloat-mac."""
import json, pathlib, subprocess, sys
SHARDS = ['telemetry', 'system', 'media', 'hardware', 'cloud', 'desktop',
          'networking', 'intelligence', 'residual-1', 'residual-2', 'residual-3']

def plist_label(fname):
    for d in ['/System/Library/LaunchAgents', '/System/Library/LaunchDaemons']:
        p = pathlib.Path(d) / (fname + '.plist')
        if p.exists():
            out = subprocess.run(['plutil', '-extract', 'Label', 'raw', '-expect', 'string', str(p)],
                                 capture_output=True, text=True)
            return out.stdout.strip() if out.returncode == 0 else None
    return None

def main():
    merged = {}
    for n in SHARDS:
        for e in json.load(open(f'catalog/{n}.json')):
            cur = merged.get(e['id'])
            if cur is None:
                merged[e['id']] = e
            elif e['disposition'] == 'protected' and cur['disposition'] != 'protected':
                merged[e['id']] = e  # protected wins (fail-closed)
    renamed = 0
    for old, e in list(merged.items()):
        lab = plist_label(old)
        if lab and lab != old and lab not in merged:
            e['id'] = lab
            e['evidence']['detail'] += f" (filename {old} -> internal Label {lab})"
            del merged[old]; merged[lab] = e; renamed += 1
    out = sorted(merged.values(), key=lambda x: x['id'])
    pathlib.Path('catalog/merged.json').write_text(json.dumps(out, indent=1) + '\n')
    print(f"merged {len(out)} unique entries ({renamed} renamed to internal Label)")

if __name__ == '__main__':
    sys.exit(main())
