// Model just the assembly subset used by kernels.S. This does not time the host CPU.
import { readFileSync } from 'node:fs';
const source = readFileSync(new URL('./kernels.S', import.meta.url), 'utf8');
const verify = ()=>{
const mask = v=>BigInt.asUintN(64,v);
const oracle = (kind,s,n)=>{
 let a=s,b=s^101n;
 const rot=x=>mask((x>>11n)|(x<<53n));
 for(;n>0;n--){
  if(kind==="local"){
    a=mask(a^(a<<13n)); a^=a>>7n; a=mask(a^(a<<17n));
  } else if (kind==="alternate"){
    a=mask(a^(b<<11n)); b^=(a>>3n)^n;
  } else {
    a=rot(a)^n; a=rot(a)^(a>>19n);
  }
 }
 return kind==="alternate"?a^b:a;
};
const compile = kind=>{
 let active=true, cond=[], lines=[], isMacro=false, macro=[], loop=null;
 const match=expr=>expr.includes("defined("+kind+")");
 for (const raw of source.split("\n")){
   const l=raw.trim();
   if(l.startsWith("#if ")){active=match(l);cond.push(active);continue;}
   if(l.startsWith("#elif ")){active=!cond.at(-1)&&match(l);if(active)cond[cond.length-1]=true;continue;}
   if(l==="#else"){active=!cond.at(-1);continue;}
   if(l==="#endif"){cond.pop();active=true;continue;}
   if(!active||l===""||l.startsWith("//")||l.startsWith("#"))continue;
   if(l.startsWith(".macro")){isMacro=true;continue;}
   if(l===".endm"){isMacro=false;continue;}
   if(l.startsWith(".rept")){loop={cnt:+l.split(" ")[1],body:[]};continue;}
   if(l===".endr"){for(let j=0;j<loop.cnt;j++) lines.push(...loop.body);loop=null;continue;}
   if(l.startsWith("."))continue;
   (isMacro?macro:loop?loop.body:lines).push(...(l==="step_once"?macro:[l]));
 }
 const labels={};let ins=[];
 for (let l of lines){if(l.endsWith(":")){labels[l.slice(0,-1)]=ins.length;continue;}ins.push(l.split(/[,\s]+/));}
 return function(s,n) {
    const x={x0:s,x1:n,x2:undefined};let i=0,z=false;
    const imm=s=>BigInt(s.slice(1));
    for(let t=0;t<500000;t++){
      let [op,a,b,c,d,e]=ins[i++];
      switch(op){
      case "mov":x[a]=imm(b);break;
      case "eor":{let y=x[c];if(d==="lsl")y<<=imm(e);else if(d==="lsr")y>>=imm(e);else if(d==="ror")y=(y>>imm(e))|(y<<(64n-imm(e)));else if(d)throw d;x[a]=mask(x[b]^y);break;}
      case "ror": x[a]=mask((x[b]>>imm(c))|(x[b]<<(64n-imm(c))));break;
      case "sub":case "subs":x[a]=mask(x[b]-imm(c));if(op==="subs") z=x[a]===0n;break;
      case "tst": z=(x[a]&imm(b))===0n;break;
      case "b.eq":if(z)i=labels[a];break;
      case "b.ne":if(!z)i=labels[a];break;
      case "cbz":if(x[a]===0n)i=labels[b];break;
      case "ret": return x.x0;
      default: throw op;
      }
    }
    throw "timeout";
 };
};
let data={};
for(const kind of ["local","alternate","forward"]){
 const run=compile(kind);let count=0;
 for(const n of [...Array.from({length:66},(_,i)=>BigInt(i)),127n,128n,129n,4095n,4096n,4097n]){
  for(const seed of [0n,1n,5n,0xaaaaaaaaaaaaaaaan,0xfedcba9876543210n,1n<<63n,(1n<<64n)-1n]){
    const want=oracle(kind,seed,n),got=run(seed,n);
    if(want!==got)throw [kind,seed,n,want,got].join(" ");
    count++;
  }
 }
 data[kind]={count,check:run(0xfedcba9876543210n,4097n).toString()};
}
return data;
};
console.log(verify());
