"""Deterministic C9 scale cases, held-out projects, and failure controls."""
import lab
import c9_measure as bench


def fan(n):
    files={f"part{i}.cl": f"pub fn adjust(x: i32): i32 {{ return x+{i}; }}\n" for i in range(n)}
    root="".join(f"mod part{i};\n" for i in range(n))
    body="".join(f"    total = part{i}.adjust(total);\n" for i in range(n))
    files["main.cl"]=root+"fn main(): i32 {\n    var total: i32=0;\n"+body+"    println(total); return 0;\n}\n"
    return files, n*(n-1)//2


def generic(n):
    text="fn identity<T>(v: T): T { return v; }\n"
    body="fn main(): i32 {\n    var total: i32=0;\n"
    for i in range(n):
        text+=f"class Row{i} {{ pub value: i32; new(v: i32) {{ self.value=v; }} }}\n"
        body+=f"    let item{i} = Row{i}.new({i}); total += identity(item{i}).value;\n"
    return {"main.cl":text+body+"    println(total); return 0;\n}\n"}, n*(n-1)//2


def chain(n):
    text="fn step0(x: i32): i32 { return x; }\n"
    text+="".join(f"fn step{i}(x: i32): i32 {{ return step{i-1}(x+1); }}\n" for i in range(1,n))
    return {"main.cl":text+f"fn main(): i32 {{ println(step{n-1}(1)); return 0; }}\n"},n


def recursive(n):
    text="".join(f"fn hop{i}(x: i32): i32 {{ if x==0 {{ return {i}; }} return hop{(i+1)%n}(x-1); }}\n"
                 for i in range(n))
    return {"main.cl":text+f"fn main(): i32 {{ println(hop0({n+3})); return 0; }}\n"},3


def literal(n):
    values=[(i*137+17)%997 for i in range(n)]
    text="fn main(): i32 { let data = ["+",".join(map(str,values))+"];"
    return {"main.cl":text+f" println(data[{n-1}]); return 0; }}\n"},values[-1]


def project(edit=False):
    return {"Clust.toml":"[package]\nname = 'invoice'\nentry = 'src/main.cl'\n",
            "src/main.cl":"""mod invoice;
mod discount;
fn main(): i32 {
    var total: i32 = 0;
    var n: i32 = 0;
    while n<100 {
        let amount = invoice.charge(n);
        total += discount.apply(amount, n);
        n+=1;
    }
    println(total);
    return 0;
}
""",
            "src/invoice.cl":"""pub fn charge(units: i32): i32 { return units*7+40; }
""",
            "src/discount.cl":"""pub fn apply(amount: i32, units: i32): i32 {
    if units<20 { return amount; }
    return amount-""" + ("9" if edit else "5") + """;
}
"""}, 100*40+4950*7-80*(9 if edit else 5)


def inputs():
    for factory, sizes in [(fan,(4,16,64)), (generic,(4,16,64)), (chain,(16,64,256)),
                           (recursive,(4,16,64)), (literal,(128,1024,4096))]:
        for size in sizes:
            files,answer=factory(size)
            yield f"{factory.__name__}/{size}", files, (0,0,0), answer
    for changed in (False,True):
        files,answer=project(changed)
        yield "invoice/"+("edit" if changed else "clean"), files, (0,0,0), answer

    src=(lab.OUT/"assembled/postgres.cl").read_text()
    renamed=src.replace("route(", "dispatch_request(").replace("read_header(", "receive_head(")
    alternate=renamed.replace("if post { return 201; }\n    return 200;",
                              "if !post { return 200; }\n    return 201;")
    assert src!=renamed!=alternate
    yield "router/renamed", {"main.cl":renamed}, (0,0,0), None
    yield "router/reordered", {"main.cl":alternate}, (0,0,0), None
    # Deeply nested branches without HTTP, JSON, or external calls.
    for depth in (1,4,8):
        text="fn choose(x: i32): i32 {\n"+"".join(f"if x>{i} {{\n" for i in range(depth))
        text+="return 19;\n"+"}\n"*depth+"return 0;\n}\nfn main(): i32 {println(choose(18)); return 0;}\n"
        yield f"branches/{depth}", {"main.cl":text}, (0,0,0),19
    yield "negative/parse", {"main.cl":"fn main(): i32 { let total = ; return total; }\n"}, (1,1,1),None
    yield "negative/type", {"main.cl":"fn main(): i32 { return true; }\n"}, (0,1,1),None
    yield "negative/loan", {"main.cl":"""class Item { pub x: i32; new(x: i32) { self.x=x; } }
fn edit(var a: Item, var b: Item) { a.x+=b.x; }
fn main(): i32 { var item=Item.new(3); edit(item,item); return 0; }
"""}, (0,1,1),None


def materialize():
    for name, files, status, answer in inputs():
        folder=bench.ROOT/"generated"/name
        for key,text in files.items():
            dest=folder/key
            dest.parent.mkdir(parents=True,exist_ok=True)
            if dest.exists():
                assert dest.read_text()==text
            else:
                dest.write_text(text)
        entry=folder/("Clust.toml" if "Clust.toml" in files else "main.cl")
        yield name,entry,files,status,answer


def cases():
    for name,path,files,status,answer in materialize():
        for action, expected in zip(bench.ACTIONS,status):
            size=sum(len(v.encode()) for v in files.values())
            spec=bench.task(name,path,action,expected,2 if action=="syntax" or size<700 else 1)
            spec.update(files={k:lab.sha(path.parent/k) for k in files},tree_bytes=size,printed=answer)
            yield spec


if __name__=="__main__":
    with bench.lock():
        bench.measure("scale",cases())
