// Exercise the Clust frame reader without a JSON-RPC library normalizing headers.
const {spawnSync} = require('node:child_process');
const assert = require('node:assert/strict');

function frame(message) {
    const body = JSON.stringify({jsonrpc:'2.0', ...message});
    return 'Content-Type: application/vscode-jsonrpc; charset=utf-8\r\n' +
        'cOnTeNt-LeNgTh:\t' + Buffer.byteLength(body) + '\r\n\r\n' + body;
}
function exchange(input) {
    const run = spawnSync(process.argv[2], [], {input, timeout:5000});
    assert.equal(run.status, 0, String(run.error || run.stderr));
    return run.stdout;
}
let output = exchange(
    frame({method:'initialize',id:'🧪',params:{}}) +
    frame({method:'shutdown',id:0}) +
    frame({method:'exit'})
);
for (const id of ['🧪',0]) {
    const end = output.indexOf('\r\n\r\n');
    assert(end>0);
    const header = /^Content-Length: (\d+)$/.exec(output.subarray(0,end).toString());
    assert(header);
    const size = Number(header[1]);
    const body = output.subarray(end+4,end+4+size);
    assert.equal(body.length,size);
    assert.equal(JSON.parse(body).id,id);
    output = output.subarray(end+4+size);
}
assert.equal(output.length,0);
for (const header of ['Content-Length: -1','Content-Length: 7x','Content-Length: 99999999999','Content-Length: 1\r\nContent-Length: 2']) {
    assert.equal(exchange(header+'\r\n\r\n{}').length,0);
}
console.log('Clust LSP framing passed');
