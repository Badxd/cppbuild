#!/usr/bin/env python3
"""ShellCheck-style scan for a few bug classes that matter under `set -e`. NOT a replacement for ShellCheck.
Known false positives live in tests/tools/lint-allow.txt (file<TAB>code<TAB>text that must appear in the line).
Exit status: 0 = no unexpected findings, 1 = unexpected findings."""
import re, sys, glob, os
files = sorted(glob.glob('lib/*.sh') + glob.glob('bin/*') + glob.glob('vendor/*'))
findings = []
def add(f, n, code, msg, line): findings.append((f, n, code, msg, line.strip()[:110]))
for f in files:
    if not os.path.isfile(f): continue
    L = open(f).read().split('\n')
    in_here = None
    for i, line in enumerate(L, 1):
        if in_here:
            if line.strip() == in_here: in_here = None
            continue
        m = re.search(r"<<-?\s*['\"]?([A-Za-z_]+)['\"]?", line)
        s = line.strip()
        if s.startswith('#'): 
            if m: in_here = m.group(1)
            continue
        if m and not s.startswith('#'): in_here = m.group(1)
        if re.search(r'\blocal\s+-?[a-zA-Z]*\s*\w+=\$\(', line): add(f,i,'SC2155','declare and assign separately (masks the exit status)', line)
        if re.search(r'\bread\s+(?!-[a-zA-Z]*r)[^-|<]', line) and re.search(r'\bwhile\s+read\b|\bread\s+\w', line) and not re.search(r'read\s+-[a-zA-Z]*r', line): add(f,i,'SC2162','read without -r', line)
        if re.search(r'\becho\s+-e\b', line): add(f,i,'SC2039','echo -e is not portable; use printf', line)
        if re.search(r'for \w+ in \$\(ls', line): add(f,i,'SC2045','iterating over ls output', line)
        if re.search(r'\[\s[^\]]*\s-a\s', line) and '[[' not in line: add(f,i,'SC2166','-a inside [ ] is not portable', line)
        if re.search(r'(?<![\"\w$])\$\*', line) and 'printf' not in line: add(f,i,'SC2048','unquoted $*', line)
        if re.search(r'\bcd\s+[^|;&]*$', line) and '||' not in line and '&&' not in line and 'if ' not in line and not re.search(r'\$\(\s*cd', line): add(f,i,'SC2164','cd without || exit', line)
        if re.search(r'\brm\s+-rf?\s+[^|;]*\$\{?[A-Za-z_]+\}?/\*', line): add(f,i,'SC2115','rm of $var/* without :?', line)
    # last statement of a function being `[[ ... ]] && ...` (non-zero return under set -e)
    for i in range(1, len(L)):
        if L[i].rstrip() == '}':
            j = i - 1
            while j > 0 and (L[j].strip() == '' or L[j].strip().startswith('#')): j -= 1
            t = L[j].strip()
            if re.match(r'^\[\[.*\]\]\s*&&\s', t) or re.match(r'^\[\s.*\]\s*&&\s', t) or re.match(r'^(test|\[)\s.*&&', t):
                add(f, j+1, 'RET1', 'last statement of a function is `test && cmd`: returns non-zero when the test is false (aborts under set -e)', L[j])
# SC2034-like: a `local` variable that is assigned but never read inside its function.
for f in files:
    if not os.path.isfile(f):
        continue
    text = open(f).read().split('\n')
    i = 0
    while i < len(text):
        m = re.match(r'^\s*(?:function\s+)?([A-Za-z_][\w:.-]*)\s*\(\)\s*\{', text[i])
        if not m:
            i += 1
            continue
        start = i
        depth = 0
        j = i
        while j < len(text):
            depth += text[j].count('{') - text[j].count('}')
            if depth <= 0 and j > start:
                break
            j += 1
        body = '\n'.join(text[start:j + 1])
        for ln in range(start, j + 1):
            lm = re.match(r'^\s*local\s+(.*)$', text[ln])
            if not lm:
                continue
            for tok in lm.group(1).split():
                if tok.startswith('-'):
                    continue                      # an option (local -a / -A / -r), not a variable
                name = tok.split('=')[0]
                if not re.match(r'^[A-Za-z_]\w*$', name):
                    break
                stop = '=(' in tok               # an array literal: the rest of the line is its contents
                reads = len(re.findall(r'\$\{?[#!]?' + re.escape(name) + r'\b|\$\(\(.*\b' + re.escape(name) + r'\b|\[\[.*\b' + re.escape(name) + r'\b|\(\(.*\b' + re.escape(name) + r'\b|\b' + re.escape(name) + r'\[|-v ' + re.escape(name) + r'\b', body))
                if reads == 0:
                    findings.append((f, ln + 1, 'SC2034', f"local variable '{name}' is never read in {m.group(1)}", text[ln]))
                if stop:
                    break
        i = j + 1
allow = []
ap = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'lint-allow.txt')
if os.path.exists(ap):
    for l in open(ap):
        l = l.rstrip('\n')
        if l and not l.startswith('#'):
            allow.append(l.split('\t'))
unexpected = []
for f, n, code, msg, line in findings:
    if any(a[0] == f and a[1] == code and a[2] in line for a in allow if len(a) >= 3):
        continue
    unexpected.append((f, n, code, msg, line))
for f, n, code, msg, line in unexpected:
    print(f"{f}:{n}: {code}: {msg}\n      {line}")
print(f"{len(unexpected)} unexpected finding(s), {len(findings) - len(unexpected)} allow-listed, {len(files)} files scanned")
sys.exit(1 if unexpected else 0)
