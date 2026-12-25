"""Small and large cases for the second PURO pass."""
from pathlib import Path
ROOT = Path(__file__).resolve().parents[3]
OUT = ROOT / 'target/puro-global'
ROW = '''class Row {
    pub a:u64; pub b:u64; pub c:u64; pub d:u64;
    pub e:u64; pub f:u64; pub g:u64; pub h:u64;
    new(x:u64){a=x;b=x+1;c=x+2;d=x+3;e=x+4;f=x+5;g=x+6;h=x+7;}
}
fn left(r:Row):u64 {return r.b+0;}
fn right(r:Row):u64 {return r.f+0;}
fn relay(op:(Row)=>u64,r:Row):u64 {return op(r);}
fn update(var r:Row){r.b+=3;}
fn next(var r:Row){r.f+=r.b;}
fn main():i32 {
    var rows:Array<Row> = [];
    var i:usize=0;
    while i<524288 {rows.push(Row.new(i as u64));i+=1;}
    var total:u64=0;
    i=0;
    while i<1048576 {
        let j=(i*397)%524288;
        BODY
        i+=1;
    }
    println(total);
    return 0;
}
'''
BODIES = {
    'dispatch':'let op:(Row)=>u64=if i%3==0 {left} else {right}; total+=relay(op,rows.at(j));',
    'direct':'total+=left(rows.at(j));',
    'editrow':'var r=rows.at_mut(j); update(r); next(r); total+=rows.at(j).f;',
    'branchrow':'var r=rows.at_mut(j); if i%3==0 {update(r);} else {next(r);} total+=rows.at(j).f;',
}
LOCAL = '''fn main():i32 {
    var data:Array<(u64,u64,u64,u64)> = [];
    var i:usize=0;
    while i<1048576 {
        let x=i as u64;
        PUSH
        i+=1;
    }
    var acc:u64=19;
    var k:usize=0;
    while k<data.len() {acc=acc OP data.at(k).2;k+=1;}
    println(acc);
    return 0;
}
'''

def save(name, source):
    (OUT/(name+'.cl')).write_text(source)

if __name__=='__main__':
    OUT.mkdir(exist_ok=True,parents=True)
    for name, body in BODIES.items():
        save(name,ROW.replace('BODY',body))
    push = 'data.push((x,x+1,x*17+2,x+3));'
    for name,op,filtering in [('localfold','+',False),('filtered','^',True),('localxor','^',False)]:
        save(name,LOCAL.replace('OP',op).replace('PUSH','if i%7<4 {'+push+'}' if filtering else push))


def frame(n, ty='i32'):
    return f'''fn child(x:{ty}):async {ty} {{
    var v=x;
    {('v+=1;'*n)}
    yieldNow();
    return v;
}}
fn main():async i32 {{
    var i:{ty}=0;
    var total:{ty}=0;
    while i<30000 {{
        total+=child(i);
        i+=1;
    }}
    println(total);
    return 0;
}}
'''


if __name__=='__main__':
    source = (OUT/'windows16.cl').read_text()
    save('overlap',source.replace('return 0;', 'println(a0.at(987)); return 0;'))
    save('crossing',source.replace('return 0;', 'println(a0.at(987)+a5.at(55)+a10.at(987)); return 0;'))
    for n in (15, 20, 23, 30, 40, 50, 56, 57, 58, 60):
        save(f'frame{n}',frame(n))
    save('bigframe',frame(40,'u64'))
