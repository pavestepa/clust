"""Check the first peak, reallocation versions and integrity failures independently."""
from pathlib import Path
import os
import subprocess
import tempfile
from p9_peaks import parse, SRC


def test(root):
    (root/"sites.h").write_text("#define SITES 5\nstatic const unsigned char core[6] = {0};\n")
    (root/"phases.h").write_text("static const unsigned char driver[6] = {0,1,1};\n")
    exe=root/"test"
    subprocess.run(["clang","-O2","-std=c11","-Wall","-Wextra","-Werror","-I",root,
                    SRC/"peak.c",SRC/"test_peak.c","-o",exe],check=True)
    env=dict(os.environ,PURO_P9_PEAK="50")
    lines=subprocess.run([exe],env=env,check=True,capture_output=True,text=True).stderr.splitlines()
    ref=dict(count=5,requested=120,peak=50,final=0)
    sites={i:dict(file="driver.cl" if i<3 else "helper.cl") for i in range(1,6)}
    peak,records=parse(lines,ref,sites)
    assert peak==dict(request=3,blocks=2,peak=50,high_blocks=2,phase=2,site=4,stack="2 4",
        escaped=30,small=50,earlier=30,end_same_phase=50,immediately_retired=30)
    assert records["O"]==[[3,1,30,30,30,30,30,30,30],[5,1,20,20,0,20,0,20,0]]
    assert records["L"]==[[4,*records["O"][0][1:]],records["O"][1]]
    assert records["D"]==[[1,*records["O"][0][1:]],[2,*records["O"][1][1:]]]
    assert records["B"]==[[1,1,0,0],[2,1,1,20]]
    for invalid in [lines[:-1],lines+[lines[-1]],lines+[next(x for x in lines if x.startswith("K "))],
                    [x.replace("T 5 120","T 5 121") for x in lines]]:
        try:
            parse(invalid,ref,sites)
        except (ValueError, AssertionError):
            continue
        raise AssertionError("Corrupt peak report accepted")
    print("Validated peak counter and four corrupt reports")


if __name__=="__main__":
    with tempfile.TemporaryDirectory() as folder:
        test(Path(folder))
