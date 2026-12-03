#!/usr/bin/env python3
"""Summarize HTCondor job event logs: one row per job with exit code, runtime and resource use.
Usage: python3 condor_usage.py LOG_DIR > usage.tsv
"""
import glob
import os
import re
import sys

rows = []
for path in sorted(glob.glob(os.path.join(sys.argv[1], '*.log'))):
    text = open(path, errors='replace').read()
    # split into events; each event starts with a 3-digit code and (cluster.proc.subproc)
    events = re.split(r'\n(?=\d{3} \()', text)
    jobs = {}
    for ev in events:
        m = re.match(r'(\d{3}) \((\d+)\.(\d+)\.\d+\) (\S+ \S+)', ev.strip())
        if not m:
            continue
        code, cluster, proc, when = m.group(1), m.group(2), int(m.group(3)), m.group(4)
        j = jobs.setdefault((cluster, proc), {'submitted': '', 'started': '', 'ended': '', 'exit': '', 'holds': 0})
        if code == '000':
            j['submitted'] = when
        elif code == '001':
            j['started'] = when
        elif code == '012':
            j['holds'] += 1
        elif code == '005':
            j['ended'] = when
            r = re.search(r'return value (\d+)', ev)
            j['exit'] = r.group(1) if r else 'abnormal'
            for res in ('Cpus', 'Disk \\(KB\\)', 'Memory \\(MB\\)'):
                r = re.search(res + r'\s*:\s*([\d.]*)\s+(\d+)\s+(\d+)', ev)
                key = res.split(' ')[0].lower()
                if r:
                    j[key + '_used'], j[key + '_req'] = r.group(1), r.group(2)
            r = re.search(r'TimeExecute \(s\)\s*:\s*(\d+)', ev)
            j['exec_s'] = r.group(1) if r else ''
    stage = os.path.basename(path).split('_')[0]
    for (cluster, proc), j in sorted(jobs.items(), key=lambda kv: kv[0][1]):
        rows.append([stage, cluster, str(proc), j['submitted'], j['started'], j['ended'], j['exit'],
                     j.get('exec_s', ''), j.get('cpus_used', ''), j.get('cpus_req', ''),
                     j.get('memory_used', ''), j.get('memory_req', ''),
                     j.get('disk_used', ''), j.get('disk_req', ''), str(j['holds'])])

print('\t'.join(['stage', 'cluster', 'proc', 'submitted', 'started', 'ended', 'exit_code', 'exec_seconds',
                 'cpus_used', 'cpus_req', 'memory_used_mb', 'memory_req_mb', 'disk_used_kb', 'disk_req_kb', 'holds']))
for r in rows:
    print('\t'.join(r))
