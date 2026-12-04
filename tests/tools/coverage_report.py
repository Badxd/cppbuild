#!/usr/bin/env python3
"""Turn the xtrace files written by tests/coverage.sh into a coverage summary (see the limits stated there)."""
import glob, os, re, sys

root, out = sys.argv[1], sys.argv[2]
targets = sorted(
    [f for f in glob.glob(os.path.join(root, 'lib', '*.sh'))]
    + [os.path.join(root, 'bin', b) for b in os.listdir(os.path.join(root, 'bin'))]
    + [os.path.join(root, 'vendor', b) for b in os.listdir(os.path.join(root, 'vendor'))]
)
targets = [t for t in targets if os.path.isfile(t)]
rel = {t: os.path.relpath(t, root) for t in targets}
by_base = {}
for t in targets:
    by_base.setdefault(os.path.basename(t), []).append(t)

def map_path(p):
    """Map a path seen in a trace (repository file or a sandbox copy) to a repository file."""
    m = re.search(r'/(bin|lib|vendor)/([^/]+)$', p)
    if m:
        cand = os.path.join(root, m.group(1), m.group(2))
        if cand in rel:
            return cand
    base = os.path.basename(p)
    # files the buildpack copies into the slug (.heroku/cpp/bin/cpp-launch, .profile.d/WEB_CONCURRENCY.sh)
    if base in by_base and len(by_base[base]) == 1 and by_base[base][0].startswith(os.path.join(root, 'vendor')):
        return by_base[base][0]
    return None

hit_lines, hit_funcs = {}, {}
pat = re.compile(r'^\+*@@(.+?):(\d+):([^@]*)@@ ')
for f in glob.glob(os.path.join(out, 'raw', '*.log')):
    with open(f, errors='replace') as fh:
        for line in fh:
            m = pat.match(line)
            if not m:
                continue
            tgt = map_path(m.group(1))
            if tgt is None:
                continue
            hit_lines.setdefault(tgt, set()).add(int(m.group(2)))
            hit_funcs.setdefault(tgt, set()).add(m.group(3))

struct = re.compile(r'^(\}|\)|fi|done|esac|else|then|do|;;|;&|\{|in)\s*(;|#.*)?$')
func_def = re.compile(r'^\s*(?:function\s+)?([A-Za-z_][\w:.-]*)\s*\(\)\s*\{?\s*(#.*)?$|^\s*function\s+([A-Za-z_][\w:.-]*)\s*(\(\))?\s*\{?\s*(#.*)?$')
case_label = re.compile(r'^\s*[^\s()]+(\s*\|\s*[^\s()]+)*\)\s*(#.*)?$')

def analyse(path):
    lines = open(path, errors='replace').read().split('\n')
    candidates, funcs = set(), []
    here = None
    prev_cont = False
    for i, raw in enumerate(lines, 1):
        s = raw.strip()
        if here is not None:
            if s == here:
                here = None
            continue
        cont = prev_cont
        prev_cont = raw.rstrip().endswith('\\')
        m = re.search(r"<<-?\s*['\"]?([A-Za-z_]+)['\"]?", raw)
        if m and not s.startswith('#'):
            here = m.group(1)
        if not s or s.startswith('#') or cont or struct.match(s) or case_label.match(s):
            continue
        fm = func_def.match(raw)
        if fm:
            funcs.append((fm.group(1) or fm.group(3), i))
            continue
        candidates.add(i)
    return candidates, funcs

rows, uncovered, uncovered_lines = [], [], []
tot_hit = tot_cand = tot_f = tot_fh = 0
for t in targets:
    cands, funcs = analyse(t)
    hits = hit_lines.get(t, set())
    denom = cands | hits
    covered = len(hits & denom)
    fhit = hit_funcs.get(t, set())
    f_cov = [(n, l) for n, l in funcs if n in fhit]
    for n, l in funcs:
        if n not in fhit:
            uncovered.append(f"{rel[t]}:{l}: {n}")
    src = open(t, errors='replace').read().split('\n')
    for ln in sorted(cands - hits):
        uncovered_lines.append(f"{rel[t]}:{ln}: {src[ln - 1].strip()[:140]}")
    rows.append((rel[t], covered, len(denom), len(f_cov), len(funcs)))
    tot_hit += covered; tot_cand += len(denom); tot_f += len(funcs); tot_fh += len(f_cov)

with open(os.path.join(out, 'summary.txt'), 'w') as fh:
    fh.write("Approximate coverage of bin/, lib/ and vendor/ (xtrace-based; FUNCTION coverage is exact, LINE coverage is a lower bound)\n\n")
    fh.write(f"{'file':<28}{'lines hit':>10}{'est. lines':>12}{'line %':>9}{'funcs hit':>11}{'funcs':>7}{'func %':>9}\n")
    for name, h, c, fhh, ff in rows:
        lp = f"{100.0 * h / c:5.1f}" if c else "  n/a"
        fp = f"{100.0 * fhh / ff:5.1f}" if ff else "  n/a"
        fh.write(f"{name:<28}{h:>10}{c:>12}{lp:>9}{fhh:>11}{ff:>7}{fp:>9}\n")
    fh.write(f"\n{'TOTAL':<28}{tot_hit:>10}{tot_cand:>12}{100.0 * tot_hit / max(tot_cand, 1):>9.1f}{tot_fh:>11}{tot_f:>7}{100.0 * tot_fh / max(tot_f, 1):>9.1f}\n")
with open(os.path.join(out, 'uncovered-functions.txt'), 'w') as fh:
    fh.write('\n'.join(uncovered) + ('\n' if uncovered else ''))
with open(os.path.join(out, 'uncovered-lines.txt'), 'w') as fh:
    fh.write('\n'.join(uncovered_lines) + ('\n' if uncovered_lines else ''))
print(open(os.path.join(out, 'summary.txt')).read())
print(f"{len(uncovered)} function(s) never entered; list: {os.path.join(out, 'uncovered-functions.txt')}")
