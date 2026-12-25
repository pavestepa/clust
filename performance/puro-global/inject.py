"""Stage deliberately inconsistent planner output in a test-only source copy."""
import json
from compare import OUT, PERF, ENV, run, digest
from verify import emit

d = OUT / 'faults'
d.mkdir(exist_ok=True)
package = d / 'package'
run(['python3', PERF.parent / 'compiler/bundle.py', '--check', '--stage', package])
regions = package / 'puro_regions.cl'
needle = '            if !actual.pack(mask)'
body = regions.read_text()
assert body.count(needle) == 1
regions.write_text(body.replace(needle, """            if m.checked { m.columns[p.call].width += 1; }
            else { actual.calls[0].slot += 1; }
""" + needle))
fields = package / 'puro_fields.cl'
fields.write_text(fields.read_text().replace('if round>=128', 'if sweep.cyclic && round>=1'))
with (d / 'driver.ll').open('wb') as out:
    import subprocess
    subprocess.run([OUT / 'g0/clust','emit-llvm',package / 'driver.cl','--release'],stdout=out,check=True,env=ENV)
run(['clang','-Wno-override-module','-O0', d / 'driver.ll', PERF.parent / 'compiler/io.c','-o',d / 'clust'])
data = {}
for check in ['on','off']:
    src = OUT / 'wide32.cl'
    expected = emit('faults',src,'off',check)
    actual = emit('faults',src,'optimize',check)
    lines = [line for line in actual.stderr.decode().splitlines() if line.startswith('PURO rejected')]
    print(check, lines, actual.stdout==expected.stdout, flush=True)
    assert len(lines)==2 and actual.stdout==expected.stdout
    data[check] = dict(ir=digest(actual.stdout),rejection=lines)
src = d / 'component.cl'
src.write_text('''class Row {
    pub a: u64;
    pub b: u64;
    new() { a=11; b=18; }
}
fn left(x:Row,n:usize):u64 { if n==0 { return x.a+0; } return right(x,n-1); }
fn right(x:Row,n:usize):u64 { return left(x,n); }
fn sibling(x:Row):u64 { return x.b+0; }
fn main():i32 {
    let x = Row.new();
    println(left(x,3)+sibling(x));
    return 0;
}
''')
r = emit('faults',src,'optimize')
data['scc'] = [line for line in r.stderr.decode().splitlines()
               if 'field budget' in line or 'field effects' in line]
print(data['scc'],flush=True)
assert any('field budget' in line for line in data['scc'])
assert any('sibling' in line and 'Read' in line for line in data['scc'])
assert sum('Unknown' in line for line in data['scc'])>=2
(OUT/'injection.json').write_text(json.dumps(data,indent=1)+'\n')
