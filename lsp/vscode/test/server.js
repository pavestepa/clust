// Protocol regression tests against the same JSON-RPC client used by the extension.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {spawn} = require('node:child_process');
const rpc = require('vscode-jsonrpc/node');
const root = fs.mkdtempSync(path.join(fs.realpathSync(os.tmpdir()), 'clust language '));
const child = spawn(process.argv[2]);
const client = rpc.createMessageConnection(new rpc.StreamMessageReader(child.stdout),new rpc.StreamMessageWriter(child.stdin));
const diagnostics = new Map();
client.onNotification('textDocument/publishDiagnostics', p => diagnostics.set(p.uri,p));
const refreshed = new Set();
for (const name of ['semanticTokens', 'inlayHint']) {
    client.onRequest('workspace/'+name+'/refresh',()=>{refreshed.add(name);return null;});
}
client.listen();
const uri = pathToFileURL(path.join(root,'main.cl')).href;
const other = pathToFileURL(path.join(root,'math.cl')).href;
const source = 'mod math;\nuse crate.math.twice;\nfn main():i32 {\nlet result = twice(2);\nreturn result;\n}';
const moduleText = 'pub fn twice(x:i32):i32 { return x+x; }';
function open(u,text){return client.sendNotification('textDocument/didOpen',{textDocument:{uri:u,text,version:1,languageId:'clust'}})}
function change(u,text,version){return client.sendNotification('textDocument/didChange',{textDocument:{uri:u,version},contentChanges:[{text}]})}
function query(method,line,character,extra={}){
    return client.sendRequest('textDocument/'+method,{textDocument:{uri},position:{line,character},...extra});
}
async function wait(check){
    for(let i=0;i<1200;i++){if(check())return;await new Promise(r=>setTimeout(r,25))}
    throw Error('Timed out: '+JSON.stringify([...diagnostics]));
}
async function run(){
    fs.writeFileSync(path.join(root,'main.cl'),source);
    fs.writeFileSync(path.join(root,'math.cl'),moduleText);
    fs.writeFileSync(path.join(root,'Clust.toml'),'[package]\nname="sample"\nentry="main.cl"\n');
    const init = await client.sendRequest('initialize',{capabilities:{workspace:{semanticTokens:{refreshSupport:true},inlayHint:{refreshSupport:true}}},initializationOptions:{showColiHints:true}});await client.sendNotification('initialized',{});
    await open(uri,source);await wait(()=>diagnostics.has(uri));assert.deepEqual(diagnostics.get(uri).diagnostics,[]);
    await wait(()=>refreshed.size===2);
    assert.equal((await query('definition',0,5)).uri,other);
    const definition=await query('definition',3,14);assert.equal(definition.uri,other);
    assert.match((await query('hover',3,14)).contents.value,/twice\(x:i32\)/);
    assert.equal((await query('signatureHelp',3,19)).signatures[0].parameters.length,1);
    assert.equal((await query('references',3,14,{context:{includeDeclaration:true}})).length,3);
    const rename=await query('rename',3,14,{newName:'double'});assert.equal(rename.documentChanges.length,2);
    await assert.rejects(query('rename',3,14,{newName:'main'}));
    assert((await query('formatting',0,0,{options:{tabSize:4,insertSpaces:true}})).length>0);
    const full={start:{line:0,character:0},end:{line:5,character:1}};
    assert((await query('inlayHint',0,0,{range:full})).some(h=>h.label.includes('i32')));
    await open(other,moduleText);await change(other,moduleText.replace('x:i32','x:bool'),2);
    await wait(()=>diagnostics.get(other)?.version===2);
    assert([...diagnostics.values()].some(d=>d.diagnostics.length>0));
    await change(other,moduleText,3);await wait(()=>diagnostics.get(other)?.version===3);
    await change(uri,source.replace('use crate.math.twice;',''),2);
    await wait(()=>diagnostics.get(uri)?.version===2);
    const fixes=await query('codeAction',0,0,{range:full,context:{diagnostics:diagnostics.get(uri).diagnostics}});
    assert.equal(fixes.find(a=>a.title==='Import crate.math.twice').edit.changes[uri][0].newText,'use crate.math.twice;\n');
    await change(uri,'fn main(): async i32 {return false;}',3);
    await wait(()=>diagnostics.get(uri)?.version===3);assert(diagnostics.get(uri).diagnostics.length>0);
    const counter = fs.readFileSync(path.join(__dirname,'../../../examples/clust_counter/main.cl'),'utf8');
    await change(uri, counter+'{',4);
    await change(uri, counter,5);
    await wait(()=>diagnostics.get(uri)?.version===5);assert.deepEqual(diagnostics.get(uri).diagnostics,[]);
    const lines=counter.split('\n');
    const call=lines.findIndex(l=>l.includes('counter.add('));
    const members=await query('completion',call,lines[call].indexOf('.')+1);
    assert(members.some(m=>m.label==='add'),JSON.stringify([members,await query('hover',call,5)]));assert(!members.some(m=>m.label==='value'));
    const noSemi=counter.replace('return counter.read();','return counter.read()');
    await change(uri,noSemi,6);await wait(()=>diagnostics.get(uri)?.version===6);
    const missing=await query('codeAction',0,0,{range:full,context:{diagnostics:diagnostics.get(uri).diagnostics}});
    assert(missing.some(a=>a.title==='Insert missing semicolon'));
    const modern = [
        'fn main():i32 {',
        '    let count = shared 0;',
        '    count.edit(n => { n += 1; });',
        '    let text = "é";',
        '    let part = text.slice(0,2);',
        '    var items = [1,2];',
        '    items.push(3);',
        '    return count.read(n => n);',
        '}'
    ];
    await change(uri,modern.join('\n'),7);
    await wait(()=>diagnostics.get(uri)?.version===7);
    assert.deepEqual(diagnostics.get(uri).diagnostics,[]);
    const keywords=await query('completion',0,0);
    for(const word of ['shared','struct','type','Array','string','Copy','Eq']){
        assert(keywords.some(item=>item.label===word),word);
    }
    for(const [line,method] of [[2,'read'],[2,'edit'],[4,'slice'],[6,'push']]){
        const suggestions=await query('completion',line,modern[line].indexOf('.')+1);
        assert(suggestions.some(item=>item.label===method),JSON.stringify(suggestions));
    }
    const tips=await query('inlayHint',0,0,{range:{start:full.start,end:{line:8,character:1}}});
    const labels=tips.map(t=>t.label).join(' ');
    assert.doesNotMatch(labels,/synchronization|storage|borrow|move|COLI/);
    assert(labels.includes("Array<i32>"),labels);
    assert.doesNotMatch(labels,/\$/);
    assert.match((await query('hover',4,9)).contents.value,/string/);
    assert.equal((await query('signatureHelp',4,modern[4].indexOf(',')+1)).activeParameter,1);
    const tokens=await query('semanticTokens/full',0,0);
    assert(tokens.data.length>0 && tokens.data.length%5===0);
    const legend=init.capabilities.semanticTokensProvider.legend.tokenTypes;
    assert(tokens.data.some((v,i)=>i%5===3 && legend[v]==='method'));
    const shared = [
        'fn pass(n:shared i32, state:shared {a:{n:i32}, b:bool}) {',
        '    state.edit(s=>{s.a.n += 1;});',
        '    n.edit(v=>{v+=1;});',
        '}',
        'fn main(){',
        '    let count=shared 0;',
        '    let stats=shared {a:{n:1}, b:false};',
        '    pass(count,stats);',
        '}'
    ];
    await change(uri,shared.join('\n'),8);
    await wait(()=>diagnostics.get(uri)?.version===8);
    assert.deepEqual(diagnostics.get(uri).diagnostics,[]);
    const fields=await query('completion',1,shared[1].indexOf('.n')+1);
    assert.deepEqual(fields.map(f=>f.label),['n']);
    assert.doesNotMatch((await query('hover',7,10)).contents.value,/AtomicU64|COLI/);
    assert.doesNotMatch((await query('hover',7,16)).contents.value,/mutex|COLI/);
    const duplicate = source.replace('mod math;', 'mod math; mod alt;');
    fs.mkdirSync(path.join(root,'alt'));
    fs.writeFileSync(path.join(root,'alt','mod.cl'),moduleText);
    await change(uri,duplicate,9);
    await wait(()=>diagnostics.get(uri)?.version===9);
    assert.deepEqual(diagnostics.get(uri).diagnostics,[]);
    assert.equal((await query('definition',3,14)).uri,other);
    assert.equal((await query('references',3,14,{context:{includeDeclaration:true}})).length,3);
    await change(uri,duplicate.replace('crate.math','crate.alt'),10);
    await wait(()=>diagnostics.get(uri)?.version===10);
    assert.deepEqual(diagnostics.get(uri).diagnostics,[]);
    assert.equal((await query('definition',3,14)).uri,pathToFileURL(path.join(root,'alt','mod.cl')).href);
    assert.equal((await query('definition',1,11)).uri,pathToFileURL(path.join(root,'alt','mod.cl')).href);
    const mutable=[
        'pub class Box {',
        '    pub value: i32',
        '    new() { self.value = 1; }',
        '    pub fn read(self): i32 { return self.value; }',
        '}',
        'pub fn bump(var n: i32, by: i32) { n += by; }',
        'fn main(): i32 {',
        '    var x = 1;',
        '    bump(x, 2);',
        '    var box = Box.new();',
        '    bump(box.value, x);',
        '    return box.read();',
        '}',
        'struct Point {',
        '    pub new () {}',
        '}'
    ].join('\n');
    const all={start:full.start,end:{line:12,character:1}};
    await change(uri,mutable,11);
    await wait(()=>diagnostics.get(uri)?.version===11);
    assert.deepEqual(diagnostics.get(uri).diagnostics,[]);
    const vars=await query('inlayHint',0,0,{range:all});
    assert.deepEqual(vars.filter(h=>h.kind===2).map(h=>[h.label,h.position.line,h.position.character]),[['var',8,9],['var',10,9]],JSON.stringify(vars));
    const data=(await query('semanticTokens/full',0,0)).data;
    let line=0, column=0;
    const modifiers=[];
    for(let i=0;i<data.length;i+=5){
        line+=data[i];column=(data[i]?0:column)+data[i+1];
        if(legend[data[i+3]]==='modifier') modifiers.push([line,column]);
    }
    assert.deepEqual(modifiers,[[0,0],[1,4],[2,4],[3,4],[5,0],[14,4],[14,8]]);
    await change(uri,mutable.replace('bump(x, 2)','bump(x + 1, 2)'),12);
    await wait(()=>diagnostics.get(uri)?.version===12);
    assert(diagnostics.get(uri).diagnostics.some(d=>d.code==='E0317'));
    assert((await query('inlayHint',0,0,{range:all})).some(h=>h.label==='var' && h.position.line===8 && h.position.character===9));
    // Imports are resolved by path, including aliases and modules in name/mod.cl.
    const alt = pathToFileURL(path.join(root,'alt','mod.cl')).href;

    let version = 12;
    for (const [binding, call] of [['twice as double','double'], ['{twice}','twice'], ['*','twice']]) {
        const input = duplicate.replace('math.twice','alt.'+binding).replace('twice(2)',call+'(2)');
        await change(uri,input,++version);
        await wait(()=>diagnostics.get(uri)?.version===version);
        assert.deepEqual(diagnostics.get(uri).diagnostics,[]);
        assert.equal((await query('definition',3,14)).uri,alt);
        const names=(await query('completion',3,13)).map(item=>item.label);
        assert.equal(names.filter(n=>n===call).length,1);
        if(call==='double') assert(!names.includes('twice'));
        const refs=await query('references',3,14,{context:{includeDeclaration:false}});
        assert(refs.some(r=>r.uri===uri && r.range.start.line===3));
        assert(!refs.some(r=>r.uri===other || r.uri===alt));
    }
    await change(uri,duplicate.replace('math.twice','math.missing'),++version);
    await wait(()=>diagnostics.get(uri)?.version===version);
    assert(diagnostics.get(uri).diagnostics.some(d=>d.message.includes('missing')));
    assert.equal(await query('definition',3,14),null);
    const indirect = `fn bump(var n: i32) { n += 1; }
fn run(f: (var i32) => (), var n: i32) {
    f(n);
}
fn main(): i32 {
    var x = 1;
    run(bump, x);
    return x;
}
`;
    await change(uri,indirect,++version);
    await wait(()=>diagnostics.get(uri)?.version===version);
    assert.deepEqual(diagnostics.get(uri).diagnostics,[]);
    const args = await query('inlayHint',0,0,{range:all});
    assert.deepEqual(args.filter(h=>h.kind===2).map(h=>[h.label,h.position.line,h.position.character]),[['var',2,6],['var',6,14]],JSON.stringify(args));
    const indexed = `fn bump(var n: i32) { n += 1; }
fn main():i32 {
    var items = [1,2];
    bump(items[0]);
    return items[0];
}
`;
    await change(uri,indexed,++version);
    await wait(()=>diagnostics.get(uri)?.version===version);
    assert.deepEqual(diagnostics.get(uri).diagnostics,[]);
    const indexedHints=await query('inlayHint',0,0,{range:all});
    assert.deepEqual(indexedHints.filter(h=>h.kind===2).map(h=>[h.label,h.position.line,h.position.character]),[['var',3,9]],JSON.stringify(indexedHints));
    const copy = `[Copy] class Item { pub n:i32; new(n:i32){self.n=n;} }
fn main(): i32 {
    let item = Item.new(1);
    let other = item.clone();
    return other.n;
}`;
    await change(uri,copy,++version);
    await wait(()=>diagnostics.get(uri)?.version===version);
    const warnings=diagnostics.get(uri).diagnostics;
    assert.deepEqual(warnings.map(w=>[w.code,w.severity,w.range.start.line]),[['W0001',2,3]]);
    const alias = `class C { pub x: i32; new(v: i32) { self.x = v; } }
fn relay(c: C): C { return c; }
fn twice(var c: C) { c.x = c.x + c.x; }
fn main(): i32 {
    var c = C.new(4);
    let view = relay(c);
    twice(c);
    return view.x;
}`;
    for (const [body, code] of [
        [alias, null],
        [alias.replace('twice(c);','c = C.new(8);'), null],
        [alias.replace('let view = relay(c);','var d = C.new(1); let view = if c.x == 4 { c } else { d };'), null],
        [alias.replace('main(): i32','main(): async i32').replace('twice(c);','yield_now(); twice(c);'), null],
        [alias.replace('twice(c);','if c.x == 4 { c = C.new(8); }'), null],
        [alias.replace('twice(c);','twice(view);'), 'E0317'],
        [alias, null]
    ]) {
        await change(uri,body,++version);
        await wait(()=>diagnostics.get(uri)?.version===version);
        const issues = diagnostics.get(uri).diagnostics;
        if (code) assert(issues.some(d=>d.code===code && d.range.start.line===6),JSON.stringify(issues));
        else assert.deepEqual(issues,[]);
    }
    await change(uri,source,++version);
    await wait(()=>diagnostics.get(uri)?.version===version);
    assert.deepEqual(diagnostics.get(uri).diagnostics,[]);
    await client.sendNotification('textDocument/didClose',{textDocument:{uri:other}});
    fs.renameSync(path.join(root,'math.cl'),path.join(root,'moved.cl'));
    await client.sendNotification('workspace/didChangeWatchedFiles',{changes:[{uri:other,type:3}]});
    await wait(()=>diagnostics.get(uri)?.diagnostics.some(e=>e.message.includes('module file not found')));
    await client.sendRequest('shutdown');await client.sendNotification('exit');
}
run().then(()=>console.log('Clust LSP integration passed')).catch(e=>{console.error(e);process.exitCode=1}).finally(()=>{client.dispose();child.kill();fs.rmSync(root,{recursive:true,force:true})});
