"""R5 and S5 local unpack, dependency install and driver test. No board I/O."""
from check_delivery import verify,sha
from pathlib import Path
from zipfile import ZipFile
import argparse,json,tempfile,subprocess,os,sys,venv
if not __debug__:raise RuntimeError("Run without -O")
p=argparse.ArgumentParser()
p.add_argument("directory",type=Path)
p.add_argument("--label",default="prj17_pc2_r3_20261212")
a=p.parse_args()
work=a.directory.resolve()
os.environ.update(PYTHONDONTWRITEBYTECODE="1",PIP_DISABLE_PIP_VERSION_CHECK="1",PIP_NO_INDEX="1",PYTHONNOUSERSITE="1")
for key in ["PYTHONHOME","PYTHONPATH","VIRTUAL_ENV"]:os.environ.pop(key,None)
files={}
for kind in ["kit","evidence"]:
    path=work/(a.label+"_"+kind+".zip")
    digest,name=(work/(path.name+".sha256")).read_text().strip().split()
    assert name==path.name
    verify(path,digest,kind)
    with ZipFile(path) as z:
        assert z.read("SHA256SUMS.txt")== (work/(path.stem+"_SHA256SUMS.txt")).read_bytes()
        if not files:
            files={n:z.read(n) for n in ("BUILD.json","ACCEPTANCE.md","evidence/hardware_audit.json","evidence/offline.json","scripts/check_delivery.py")}
        else:
            assert all(z.read(n)==data for n,data in files.items())
    if kind=="kit":kit=path
with tempfile.TemporaryDirectory(prefix="r5_") as temp:
    root=Path(temp)
    with ZipFile(kit) as z:z.extractall(root)
    project=root/"sources/prj/project_17"
    env=root/"venv"
    venv.EnvBuilder(with_pip=True).create(env)
    python=env/("Scripts/python.exe" if os.name=="nt" else "bin/python")
    def run(*args):
        subprocess.run([str(python),*args],cwd=root,check=True)
    run("-m","pip","install","--no-index","--find-links","wheels","-r","pc/requirements.txt")
    run("-m","pip","check")
    run("-c","import sys;sys.path.insert(0,'pc');import serial,s0c1,dual_uart;assert serial.__version__=='3.5';print('CLEAN_IMPORT_PASS',serial.__version__,dual_uart.Controller)")
    run(project/"sim/test_dual_uart.py","--log",root/"replay.jsonl")
    print("R5_S5_CLEAN_PASS",json.loads(files["BUILD.json"])["source_sha"],"no JTAG, no real serial ports")

