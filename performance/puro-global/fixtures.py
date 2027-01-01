"""Generate deterministic cases on both sides of PURO resource limits."""
from compare import PERF, OUT


def save(name, source):
    (OUT / (name + '.cl')).write_text(source)


def windows(n):
    src = (PERF / 'puro-db/windows.cl').read_text()
    prefix = src[:src.index('    var a:')]
    body = src[src.index('    while i'):src.index('    i = 0;', src.index('    println(sum);'))]
    rows = []
    for k in range(n):
        rows.append('    i = 0;\n' + body.replace('a.', f'a{k}.').replace('sum', f'sum{k}'))
    return (prefix + ''.join(f'    var a{k}: Array<u64> = [];\n' for k in range(n)) +
            '    var i: usize = 0;\n' + ''.join(rows) + '    return 0;\n}\n').replace('1048576', '65536')


def wide(n):
    fields = ','.join(['u64']*n)
    values = ','.join('x+' + str(i) for i in range(n))
    return f'''fn main(): i32 {{
    var rows: Array<({fields})> = [];
    var i: usize = 0;
    while i < 131072 {{
        let x = i as u64;
        rows.push(({values}));
        i += 1;
    }}
    var value: u64 = 0;
    i = 0;
    while i < 524288 {{
        let j = (i * 397) % 131072;
        value += rows.at(j).{n-1} + rows.at(j).1;
        i += 1;
    }}
    println(value);
    return 0;
}}
'''


def competing(n):
    src = (PERF / 'puro-graph/growth.cl').read_text()
    small = '''fn cold_index(x: u64): u64 {
    var a: Array<u64> = [];
    var i: usize = 0;
    while i < 6 { a.push(x); i += 1; }
    return a.at(1) + 0;
}
'''
    return (''.join(small.replace('_index', str(i)) for i in range(n)) +
            src.replace('    var a:', ''.join(
                f'    state = cold{i}(state);\n' for i in range(n))+'    var a:'))


if __name__ == '__main__':
    OUT.mkdir(exist_ok=True, parents=True)
    for n in (12, 13, 16, 24):
        save(f'windows{n}', windows(n))
    for n in (32, 33, 48, 63, 64, 65):
        save(f'wide{n}', wide(n))
    for n in (127, 128, 129):
        save(f'late{n}', competing(n))
        src = (PERF / 'bench/puro/reduce.cl').read_text()
        save(f'reduce{n}', src[:src.index('        seed,')] + ', '.join(['seed'] * n)
             + src[src.index('    ];'):].replace('< 64', '< ' + str(n)))
    for n in (8, 9, 16):
        src = (PERF / 'logquery/retention.cl').read_text()
        line = '    append_range(field, original, 97, length);'
        save(f'copies{n}', src.replace(line, '\n'.join([line]*n)).replace(
            'field.len() == length', f'field.len() == length * {n}'))
    fold = (PERF / 'puro-study/fold.cl').read_text()
    save('forward', fold.replace('return sum(rows);', 'let value = sum(rows); return value;'))
    for name, ty in [('shared', ''), ('shared64', 'u64')]:
        save(name, '''fn main(): async i32 {
    let stats = shared {a:0TYPE, b:0TYPE};
    var i = 0;
    while i < 1000000 {
        stats.edit(s => { s.a += 1; s.b += 2; });
        i += 1;
    }
    assert(stats.read(s => s.a) == 1000000);
    println(stats.read(s => s.b));
    return 0;
}
'''.replace('TYPE', ty))
    for name, ty, zero in [('pair', 'i32', '0'), ('pair64', 'u64', '0u64')]:
        save(name, '''fn update(stats: shared {a:TYPE,b:TYPE}): async i32 {
    var i = 0;
    while i < 250000 {
        stats.edit(s => { s.a += 1; s.b += 2; });
        if i % 1024 == 0 { assert(stats.read(s => s.b == s.a * 2)); yield_now(); }
        i += 1;
    }
    return 0;
}
fn main(): async i32 {
    let stats = shared {a:ZERO,b:ZERO};
    let x = spawn(update(stats));
    let y = spawn(update(stats));
    x.join();
    y.join();
    assert(stats.read(s => s.a) == 500000);
    println(stats.read(s => s.b));
    return 0;
}
'''.replace('TYPE', ty).replace('ZERO', zero))

    # Reserved input variants for the combined comparison.
    save('wide57', wide(57).replace('131072', '65536').replace('397', '331'))
    save('windows14', windows(14).replace('65536', '32768'))
    save('late92', competing(92).replace('300001', '195007'))
    save('relayed', fold.replace('return sum(rows);', 'let a = sum(rows); let b = a; return b + 1;'))
    save('smallfold', fold.replace('return sum(rows);', 'let a = sum(rows); let b = a; return b;')
         .replace('1048576', '65536').replace('rows', 'entries'))
