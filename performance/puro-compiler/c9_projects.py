"""C9 end-to-end project builds and the separate generated-program controls."""
from pathlib import Path
import shutil

import lab
import c9_cases
import c9_measure as c

OUT=c.OUT/"projects"
NAMES=(*c.NAMES,"R/off","C-on/off")
FLAGS=["--release","--overflow-checks=on"]
PROJECTS=("invoice","database")


def inputs(name,edit):
    if name=="invoice":
        files,answer=c9_cases.project(edit)
        return files,f"{answer}\n",b""
    source=lab.REFERENCE/c.FOCUS[name]
    golden=c.read(lab.HERE/"checkpoints/c8/tests.json")["applications"]["database"]["database-on"]
    assert lab.sha(source)==golden["source"]
    text=source.read_text()
    answer=golden["answers"]["81"]
    if edit:
        assert text.count("println(digest);")==1
        text=text.replace("println(digest);","println(digest+1);")
        first,rest=answer.split("\n",1)
        answer=f"{int(first)+1}\n{rest}"
    return {"Clust.toml":"[package]\nname='database'\n", "src/main.cl":text},answer,b"Q"


def declare():
    specs=[]
    for name in PROJECTS:
        for edit in (False,True):
            files,answer,data=inputs(name,edit)
            specs.append(dict(name=name,edit=edit,files={k:lab.digest(v.encode()) for k,v in files.items()},
                              bytes=sum(len(x.encode()) for x in files.values()),
                              input=data.hex(),status=0,stdout=answer))
    spec=dict(tasks=specs,tools=c.metadata(), variants=NAMES,rounds=c.ROUNDS,flags=FLAGS,
              command=["build","Clust.toml",*FLAGS],clang=["clang","-x","ir","-O3"],
              order=[0,1,5,2,4,3],build_columns=["wall_ns","wait4_rss_bytes","user_ns","system_ns"])
    c.save(OUT/"plan.json",spec)
    return spec


def restore(root,files):
    for key,text in files.items():
        dest=root/key
        dest.parent.mkdir(parents=True,exist_ok=True)
        if not dest.exists() or dest.read_text()!=text:
            dest.write_text(text)


def compare(spec):
    name=spec["name"]
    root=c.ROOT/"projects"/name
    manifest=root/"Clust.toml"
    product=root/"target/clust/artifacts/release"/name
    cache=c.ROOT/"build-cache"/name
    cache.mkdir(parents=True,exist_ok=True)
    files,answer,data=inputs(name,spec["edit"])
    assert answer==spec["stdout"] and data.hex()==spec["input"]
    restore(root,files)
    args=[manifest,*FLAGS]
    observed={}
    results=[]
    for i in range(-1,c.ROUNDS):
        sample={}
        order=[NAMES[(j+i+1)%6] for j in (0,1,5,2,4,3)]
        for label in order:
            compiler=c.BINS[label.split("/")[0]]
            mode="off" if label.endswith("/off") else "optimize"
            environment=c.env(mode)
            warm=cache/label.replace("/","-")
            if product.exists():
                product.unlink()
            if spec["edit"]:
                restore(root,inputs(name,False)[0])
                shutil.copy2(warm,product)
                restore(root,files)
            assert all(lab.sha(root/k)==v for k,v in spec["files"].items())
            if i<0:
                _,emission=c.run([compiler,"emit-llvm",*args],environment)
                assert emission[0]==0 and emission[2]==lab.digest(b""), (name,label,emission)
                assert observed.setdefault(mode,emission[1])==emission[1]
            values,streams,stdout,stderr=c.run([compiler,"build",*args],environment,capture=True)
            assert streams[0]==0 and not stderr and product.is_file(),(name,label,stdout,stderr)
            assert observed.setdefault("streams",streams)==streams
            sha=lab.sha(product)
            tagged=cache/sha
            if not tagged.exists():
                shutil.copy2(product,tagged)
            if i<0 and not spec["edit"]:
                shutil.copy2(product,warm)
            # The linker can embed a different temporary output name in the signature.
            # Execute every artifact outside the timed interval, including repeated hashes.
            _,run,body,error=c.run([product],environment,data=data,capture=True)
            assert run[0]==0 and body==answer.encode() and not error,(name,label,body,error)
            assert observed.setdefault("execution",run)==run
            sample[label]=dict(metrics=values,binary=sha,size=product.stat().st_size)
        results.append(dict(order=order,build=sample))
    # Run each distinct validated executable separately, excluding cold startup.
    runtime={}
    for label,record in results[0]["build"].items():
        sha=record["binary"]
        runtime[sha]=[]
    for i in range(-1,c.ROUNDS):
        keys=list(runtime)
        for sha in keys[i%len(keys):]+keys[:i%len(keys)]:
            artifact=cache/sha
            assert lab.sha(artifact)==sha
            values,obs,body,error=c.run([artifact],c.env("optimize"),data=data,capture=True)
            assert obs[0]==0 and body==answer.encode() and not error
            if i>=0:
                runtime[sha].append(values)
    return dict(task=spec,observations=observed,warm=results[0],samples=results[1:],runtime=runtime)


def main():
    spec=declare()
    for task in spec["tasks"]:
        key=task["name"]+("-edit" if task["edit"] else "-clean")
        print("starting",key,flush=True)
        result=compare(task)
        c.save(OUT/(key+".json"),result)
        print("passed",key,flush=True)
    assert c.metadata()==spec["tools"]


if __name__=="__main__":
    with c.lock(wait=True):
        main()
