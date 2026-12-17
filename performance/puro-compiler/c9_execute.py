"""Independent execution checks for the C9 scale cases. Excluded from timings."""
from pathlib import Path
import tempfile

import lab
import c9_cases
import c9_measure as c
from c8_applications import ok, message


def verify(root):
    checks = {}
    client = lab.HERE/"fixtures/todo_client.c"
    manifest = c.read(c.OUT/"scale/plan.json")["tasks"]
    assert list(c9_cases.cases()) == manifest
    for name, path, _, status, answer in c9_cases.materialize():
        if status[-1]:
            continue
        args = [c.BINS[c.ON],"build",path,"--release","--overflow-checks=on"]
        exe = root/"program"
        if name.startswith("router/"):
            obj = root/"router.o"
            ok([*args,"--emit=object","-o",obj])
            ok(["clang","-O2","-Wall","-Wextra","-Werror",client,obj,"-o",exe])
            row = b'{"id":17}'
            error = b'{"error":true}'
            expected = (message("200 OK",row)+message("201 Created",row)+
                        message("404 Not Found",error)+message("400 Bad Request",error))
        else:
            assert answer is not None
            expected = f"{answer}\n".encode()
            ok([*args,"-o",exe])
        run = ok([exe])
        assert (run.stdout,run.stderr)==(expected,b""), (name,run.stdout,run.stderr)
        checks[name] = dict(source=lab.sha(path),binary=lab.sha(exe),stdout=run.stdout.decode(),status=0)
        print(name,"passed",flush=True)
    assert len(checks)==sum(t["expected"]==0 and t["command"]=="emit-llvm" for t in manifest)
    c.save(c.OUT/"scale/execution.json",dict(driver=lab.sha(c.BINS[c.ON]),client=lab.sha(client),cases=checks))


def graph(seed):
    index = seed
    total = 0
    for i in range(1048576):
        node = 257 if index==seed else index
        total += node*7+11
        index = ((node//2)*22695477+1 if i%4==0 else node*1664525+1013904223)%262147
    return f"{total}\n{index}\n"


def sweep(root):
    golden = c.read(lab.HERE/"checkpoints/c8/tests.json")["applications"]
    client = lab.HERE/"fixtures/todo_client.c"
    assert lab.sha(client)==golden["todo"]["native-http"]["client"]
    answers = {"graph":graph(81), "database":golden["database"]["database-on"]["answers"]["81"],
               "todo-http":golden["todo"]["native-http"]["output"]}
    cases = {}
    for suite in ("focus","sweep"):
        for t in c.read(c.OUT/suite/"plan.json")["tasks"]:
            if t["name"] not in answers or t["command"]!="emit-llvm":
                continue
            c.verify_source(t)
            mode = t["mode"]
            key = "/".join([t["name"],mode,t["overflow"]])
            args = ["emit-llvm", t["path"], "--release","--overflow-checks="+t["overflow"]]
            result = ok([c.BINS[c.ON],*args],mode=mode)
            assert [0,lab.digest(result.stdout),lab.digest(result.stderr)]==t["golden"]
            exe = root/"app"
            obj = root/"module.o"
            ok(["clang","-O3","-x","ir","-c","-","-o",obj],data=result.stdout)
            command = ["clang","-O2"]
            if t["name"]=="todo-http":
                command.extend(["-DHTTP_CLIENT",client])
            ok([*command,obj,"-o",exe])
            run = ok([exe],data=b"" if t["name"]=="todo-http" else b"Q")
            assert run.stdout==answers[t["name"]].encode() and not run.stderr,key
            cases[key] = dict(ir=t["golden"][1], binary=lab.sha(exe), stdout=run.stdout.decode())
            print(key,"passed",flush=True)
    assert len(cases)==12
    c.save(c.OUT/"sweep/execution.json",dict(driver=lab.sha(c.BINS[c.ON]),cases=cases))


if __name__=="__main__":
    with c.lock(wait=True), tempfile.TemporaryDirectory(dir=c.ROOT) as folder:
        verify(Path(folder))
        sweep(Path(folder))
