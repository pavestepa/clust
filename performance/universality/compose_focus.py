"""Measure the two-pass programs under A8.3, the older compilers and native controls."""
from pathlib import Path
import re
import struct
import subprocess as sp
import tempfile

import composition as c
import compose_checks as checks
import entry_focus as old
from fragment_layout import symbol
from semantic import OUT, HERE, ROOT, NAMES, digest, measure, build, emit, paired
from semantic_bench import order
from statistics import median

FOCUS = ('world', 'logs')


def second_pass(body, case, language):
    if case == 'world':
        if language != 's':
            return body.replace('32', '7')
        return (body.replace('mov x7, #32', 'mov x7, #7').replace('mov x0, #32', 'mov x0, #7')
                .replace('add x0, x0, #32', 'add x0, x0, #7'))
    return body.replace(r"'\n'", "';'").replace('!=10', '!=59').replace('&10', '&59').replace('#10', '#59')


def kernel(case, language):
    if case not in FOCUS:
        return c.builds.kernel(case, language)[1]
    if language == 'cl':
        return checks.source(case+'-'+case).replace('fn combined(', 'fn '+case+'(')
    src = old.kernel(case, language)
    if language == 'rs':
        prefix, body = src.split('    if data.len()==1 { return 61; }')
        body = body.split('\n});')[0]
        other = second_pass(body, case, language)
        return (prefix+'    let first = {'+body+'\n    };\n    if first==17 { return 61; }\n'
                '    let second = {'+other+'\n    };\n    first + 3 * second\n});\n')
    if language == 'cpp':
        prefix, body = src.split('    if (len==1) return 61;')
        body = body.split('\n}')[0]
        other = second_pass(body, case, language)
        return (prefix+'    sum first = [=](const byte *p) {'+body+'\n    }(p);\n'
                '    if (first==17) return 61;\n    sum second = [=](const byte *p) {'+other+
                '\n    }(p);\n    return first + 3 * second;\n}\n')
    assert language == 's'
    prefix, rest = src.split('_'+case+':\n')
    body = rest.split('Lguard_ok:\n')[1]
    other = re.sub(r'\bL(\w+)', r'Lsecond_\1', second_pass(body, case, language))
    # Preserve the input across the first pass, the first result across
    # the second, and the original frame and link registers across both.
    return prefix+'_'+case+''':
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    bl Lpass_one
    cmp x0, #17
    b.eq Lshort
    mov x2, x0
    ldp x0, x1, [sp, #16]
    str x2, [sp, #16]
    bl Lpass_two
    ldr x2, [sp, #16]
    add x0, x0, x0, lsl #1
    add x0, x0, x2
    b Lreturn
Lshort:
    mov x0, #61
Lreturn:
    ldp x29, x30, [sp], #32
    ret
Lpass_one:
'''+body+'\nLpass_two:\n'+other


def expected(case, data, original):
    return checks.oracle(case+'-'+case, data) if case in FOCUS else original


def answers(ref):
    path = c.e.f.WORK/'edited.bin'
    assert digest(path) == ref['answers']
    raw = path.read_bytes()
    output = c.WORK/'paired.bin'
    pos = count = 0
    with output.open('wb') as stream:
        while pos < len(raw):
            index, size, before = struct.unpack_from('<BIQ', raw, pos)
            pos += 13
            data = raw[pos:pos+size]
            pos += size
            assert len(data) == size
            stream.write(struct.pack('<BIQ', index, size, expected(NAMES[index], data, before)))
            stream.write(data)
            count += 1
    assert count == 1040
    return output


def link(info, mode, objects, layout, links, oracle):
    order = NAMES if layout == 'last' else ['graph', *NAMES[:-1]]
    args = ['-Clink-arg='+str(objects[case]) for case in order]
    dest = OUT/('composed-'+layout+'-'+mode)
    build.run(*build.RUST, '-Coverflow-checks=yes', *links, HERE/'driver.rs',
              *args, '-Clink-arg=-lc++', '-o', dest)
    info['binaries'][dest.name] = digest(dest)
    info['graph'][dest.name] = symbol(dest)
    assert int(sp.check_output([dest, 'verify', oracle], timeout=60)) == 1040


def layout_summary(raw):
    assert raw['complete'] and len(raw['samples']) == 192
    result = {}
    for layout in ('first','last'):
        groups = {}
        for mode in (c.PRIOR,c.STAGE):
            rows = [s for s in raw['samples'] if s['mode'] == 'composed-'+layout+'-'+mode]
            assert [r['round'] for r in rows] == list(range(1,49))
            assert sorted(r['position'] for r in rows) == sorted(list(range(4))*12)
            groups[mode] = rows
        divisor = raw['cases']['graph']['reps']*1000
        result[layout] = dict(us={m:round(median(r['ns'] for r in g)/divisor,5) for m,g in groups.items()},
                              ratio=list(paired(groups[c.PRIOR],groups[c.STAGE])))
    return result


def compare():
    old_info = c.read(c.WORK/'edits.json')['build']
    assert digest(c.COMPILER) == old_info['compiler']
    oracle = answers(old_info)
    info = dict(compiler=digest(c.COMPILER), script=digest(Path(__file__)), checks=digest(Path(checks.__file__)),
                cases_per_build=1040, answers=digest(oracle), sources={}, binaries={}, graph={}, objects={},
                plans={}, fixtures={}, compilation=[])
    for case in NAMES:
        fixture = old_info['fixtures'][case]
        data = OUT/(case+'.bin')
        assert digest(data) == fixture['sha256']
        info['fixtures'][case] = dict(fixture, expected=expected(case, data.read_bytes(), fixture['expected']))
    lib = 'target/release/libclust_runtime.rlib'
    assert digest(ROOT/lib) == c.read(c.ARCHIVE/(c.PRIOR+'.json'))['build']['sources'][lib]
    deps = sorted({str(p.parent) for p in (ROOT/'target/release/build').glob('*/*/out/*.rlib')
                   if p.name.startswith(('libbitflags-', 'liberrno-', 'liblibc-', 'librustix-'))})
    links = ['--extern','clust_runtime='+lib,'-Ldependency='+str(ROOT/'target/release'),
             *['-Ldependency='+p for p in deps]]
    versions = {m:{'rust':'rs','cpp':'cpp','arm64':'s'}.get(m,'cl') for m in c.MODES}
    # Reuse the same source paths across selectors. Only the two relevant
    # programs change relative to the preceding edited-source rotation.
    with tempfile.TemporaryDirectory(dir=c.WORK) as tmp:
        for mode,lang in versions.items():
            objs = {}
            for case in NAMES:
                path = Path(tmp)/(case+'.'+lang)
                path.write_text(kernel(case, lang))
                key = digest(path)
                assert key == info['sources'].setdefault(case,{}).setdefault(lang,key)
                objs[case] = path.with_suffix('.o')
                c.builds.compile_one(mode, lang, False, path, objs[case], [])
                if mode in (c.PRIOR,c.STAGE) and case in FOCUS:
                    ir, log = emit(c.COMPILER,mode,True,path)
                    assert ir == path.with_suffix('.ll').read_bytes()
                    assert ('ARCO A8.3 ' in log) == (mode == c.STAGE)
                    info['plans'].setdefault(mode,{})[case] = [s for s in log.splitlines()
                                                                if s.startswith(('LIRA A8 ', 'ARCO A8.3 '))]
            info['objects'][mode] = {case:digest(obj) for case,obj in objs.items()}
            link(info, mode, objs, 'first', links, oracle)
            if mode in (c.PRIOR, c.STAGE):
                link(info, mode, objs, 'last', links, oracle)
            print(mode, 'verified all 1040 answers', flush=True)
    for case in NAMES:
        assert (info['objects'][c.PRIOR][case] == info['objects'][c.STAGE][case]) == (case not in FOCUS)
    for case in FOCUS:
        for i in range(len(versions)+1):
            for pos,mode in enumerate(order(max(0,i-1),len(versions),c.MODES)):
                lang = versions[mode]
                with tempfile.TemporaryDirectory(dir=c.WORK) as tmp:
                    src = Path(tmp)/(case+'.'+lang)
                    src.write_text(kernel(case,lang))
                    assert digest(src)==info['sources'][case][lang]
                    stat = c.builds.compile_one(mode,lang,False,src,src.with_suffix('.o'),[])
                    if i:
                        info['compilation'].append(dict(mode=mode,case=case,round=i,position=pos,**stat))
    dest = c.WORK/'paired.json'
    plan = c.e.plan_for('composed-first-')
    measure.rotate(info, None, plan, dest, False)
    c.summarize(dest,'composed-first-')
    names = ['composed-'+k+'-'+m for k,m in (('first',c.PRIOR),('last',c.STAGE),('first',c.STAGE),('last',c.PRIOR))]
    layout = c.WORK/'layout.json'
    control = {k:info[k] for k in ('compiler','script','objects','graph','binaries','fixtures','answers')}
    measure.rotate(control, None, {'graph':dict(plan['graph'],modes=names,rounds=48)}, layout, False)
    raw = c.read(layout)
    raw['comparisons'] = layout_summary(raw)
    c.save(layout,raw)
    print(raw['comparisons'])


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('Assertions required')
    c.setup()
    compare()
