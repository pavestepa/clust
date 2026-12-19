const assert = require('node:assert/strict');
const root=require('node:path').resolve(process.argv[2] || __dirname+'/..');
const config=require(root+'/package.json').contributes;
const grammar=require(root+'/syntaxes/clust.tmLanguage.json');
assert(!Object.hasOwn(config.configuration.properties,'clust.showColiHints'));
const modifier=config.semanticTokenScopes[0].scopes.modifier[0];
assert.equal(modifier,'storage.modifier.ts');
for(const decl of ['pub fn f()', 'pub class A','pub value: i32','pub fn run(self)']) {
    const rule=grammar.patterns.find(x=>x.match && new RegExp(x.match).exec(decl)?.index===0);
    assert.equal(rule.name,modifier);
}
for (const [source, expected] of [
    ['class Box { new() {} }', modifier],
    ['struct Point { pub new (x: i32) {} }', modifier],
    ['Box.new()', 'keyword.control.ts'],
    ['super.new(1)', 'keyword.control.ts'],
    ['Point. new(1)', 'keyword.control.ts'],
]) {
    let scope;
    for (const rule of grammar.patterns) {
        if (!rule.match) continue;
        const group = new RegExp(rule.match).exec(source)?.lastIndexOf('new') ?? -1;
        if (group < 0) continue;
        scope = group === 0 ? rule.name : rule.captures[group].name;
        break;
    }
    assert.equal(scope, expected, source);
}
assert(!JSON.stringify(grammar).includes('.rust'));
console.log('Clust grammar and configuration passed');
