"""Check the divergent weak-vector cleanup paths on a second panic."""
from pathlib import Path
import tempfile

import lab
import c7_compare
import c9_measure as c
from c9_ownership import controls


def test(root):
    source = dict(controls())["stale-panic"]
    source = source.replace("items.set(0, Item.new(2));", "assert(false);")
    entry = root/"nested.cl"
    entry.write_text(source)
    # Give the abort edge a distinct process result without producing a crash dump.
    observer = root/"observer.c"
    observer.write_text("#include <stdlib.h>\n_Noreturn void observed_abort(void) { _Exit(86); }\n")
    data = dict(source=source, observer=observer.read_text(), expected=86, runs={})
    for mode in ("off","optimize"):
        for name in (c.R,c.ON):
            code,ir,err = c7_compare.emit(c.BINS[name],entry,mode,"on",False)
            assert code==0 and not err and b"call void @abort()" in ir
            module = root/"input.ll"
            module.write_bytes(ir.replace(b"@abort()",b"@observed_abort()"))
            app = root/"app"
            build = lab.run(["clang","-O3",module,observer,"-o",app])
            assert build.returncode==0,build.stderr
            result = lab.run([app],timeout=10)
            key = mode+"/"+name
            data["runs"][key]=dict(ir=lab.digest(ir), status=result.returncode,stdout=result.stdout.decode(),
                                   stderr=result.stderr.decode().replace(str(root),"$TMP"))
            print(key,data["runs"][key])
    c.save(c.OUT/"ownership/double-panic.json",data)


if __name__=="__main__":
    with c.lock(wait=True), tempfile.TemporaryDirectory(dir=c.ROOT) as folder:
        test(Path(folder))
