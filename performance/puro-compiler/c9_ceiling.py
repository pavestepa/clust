"""C9 build ceiling against standalone equivalent Rust applications."""
import shutil
import statistics
import subprocess

import c9_measure as c
import c9_projects as p
import c9_summary as summary
import lab

OUT = c.OUT/"ceiling"
NAMES = ("Clust", "Clust-off", "Rust", "Rust-checked")
RUSTC = ["--edition=2021", "-Copt-level=3", "-Ccodegen-units=1"]


def rust(name, edit):
    if name=="database":
        code = (lab.ROOT/"performance/puro-db/database.rs").read_text()
        assert code.count('println!("{digest}");')==1
        if edit:
            code = code.replace('println!("{digest}");','println!("{}", digest+1);')
        return {"main.rs":code}
    return {"main.rs":"""mod invoice;
mod discount;
fn main() {
    let mut total = 0i32;
    for n in 0..100 {
        total += discount::apply(invoice::charge(n), n);
    }
    println!("{total}");
}
""", "discount.rs":"""pub fn apply(amount: i32, units: i32) -> i32 {
    if units < 20 { return amount; }
    amount - """ + ("9" if edit else "5") + """
}
""", "invoice.rs":"pub fn charge(units: i32) -> i32 { units * 7 + 40 }\n"}


def declare():
    tasks = []
    for project in p.PROJECTS:
        for edit in (False,True):
            files,answer,request = p.inputs(project,edit)
            files.update(rust(project,edit))
            tasks.append(dict(project=project, edit=edit, request=request.hex(), stdout=answer,
                              files={k:lab.digest(v.encode()) for k,v in files.items()}))
    spec = dict(tasks=tasks, order=NAMES, rounds=c.ROUNDS, metadata=c.metadata(),
                rustc=subprocess.check_output(["rustup","which","rustc"],text=True).strip(),
                rust_flags=RUSTC, clust_flags=p.FLAGS, metrics=["wall_ns","rss_bytes","user_ns","system_ns"])
    c.save(OUT/"plan.json",spec)
    return spec


def compare(task, spec):
    name = task["project"]
    root = c.ROOT/"ceiling"/name
    manifest = root/"Clust.toml"
    files,answer,request = p.inputs(name,task["edit"])
    files.update(rust(name,task["edit"]))
    initial = {**p.inputs(name,False)[0], **rust(name,False)}
    assert task["request"]==request.hex() and task["stdout"]==answer
    previous = root/"previous"
    previous.mkdir(exist_ok=True,parents=True)
    records = []
    for i in range(-1,spec["rounds"]):
        order = [NAMES[j] for j in c.ORDERS[(i+1)%4]]
        sample = dict(order=order, builds={})
        for label in order:
            if label.startswith("Rust"):
                product = root/"rust-app"
                flag = "yes" if label=="Rust-checked" else "no"
                cmd = [spec["rustc"],*RUSTC,"-Coverflow-checks="+flag,root/"main.rs","-o",product]
            else:
                product = root/"target/clust/artifacts/release"/name
                cmd = [c.BINS[c.ON],"build",manifest,*p.FLAGS]
            if product.exists():
                product.unlink()
            if task["edit"]:
                p.restore(root,initial)
                shutil.copy2(previous/label, product)
            p.restore(root,files)
            assert all(lab.sha(root/k)==value for k,value in task["files"].items())
            environment = c.env("off" if label=="Clust-off" else "optimize")
            values,obs,stdout,stderr = c.run(cmd,environment,capture=True)
            assert obs[0]==0 and not stderr and product.is_file(), (cmd,stdout,stderr)
            if not task["edit"] and i<0:
                shutil.copy2(product,previous/label)
            _,found,body,error = c.run([product],environment,data=request,capture=True)
            assert found[0]==0 and body==answer.encode() and not error,(label,body,error)
            sample["builds"][label] = dict(metrics=values, command=list(map(str,cmd)),
                                             sha256=lab.sha(product), size=product.stat().st_size, run=found)
        records.append(sample)
    return dict(task=task, warm=records[0], samples=records[1:])


def tabulate():
    spec = c.read(OUT/"plan.json")
    for task in spec["tasks"]:
        key = task["project"]+("-edit" if task["edit"] else "-clean")
        record = c.read(OUT/(key+".json"))
        samples = record["samples"]
        assert record["task"]==task and len(samples)==spec["rounds"]
        for i,sample in enumerate(samples):
            assert sample["order"]==[NAMES[j] for j in c.ORDERS[(i+1)%4]]
            for item in sample["builds"].values():
                assert item["run"]==[0,lab.digest(task["stdout"].encode()),lab.digest(b"")]
        item = dict(project=key)
        series = {}
        for label in NAMES:
            rows = [s["builds"][label] for s in samples]
            series[label] = [row["metrics"][0]/1e6 for row in rows]
            a,b,d = statistics.quantiles(series[label],n=4,method="inclusive")
            item.update({label+"_q1":a,label+"_ms":b,label+"_q3":d,
                         label+"_bytes":statistics.median(r["size"] for r in rows)})
            if label!="Clust":
                mid,lo,hi = summary.interval(series["Clust"],series[label])
                item.update({label+"_ratio":mid,label+"_lo":lo,label+"_hi":hi})
        item["ceiling_ratio"] = item["Clust_ms"]/min(item["Clust-off_ms"],item["Rust_ms"])
        item["pass"] = item["ceiling_ratio"]<=1.5
        yield item


if __name__=="__main__":
    with c.lock(wait=True):
        spec = declare()
        for task in spec["tasks"]:
            key = task["project"]+("-edit" if task["edit"] else "-clean")
            print("starting", key, flush=True)
            c.save(OUT/(key+".json"),compare(task,spec))
        assert c.metadata()==spec["metadata"]
        summary.save("ceiling.csv", list(tabulate()))
