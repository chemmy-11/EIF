"""Run only the requested batch tool on a private, non-interactive desktop.
Windows descendants that create their own consoles inherit the private desktop.
No default desktop, plugin, system or global Vivado settings are changed.
"""
import ctypes as c
import os
from pathlib import Path
import subprocess as sp
import sys
from ctypes import wintypes as wt

root = Path(__file__).resolve().parents[1]
out = root / "out"
out.mkdir(exist_ok=True)
user = c.WinDLL("user32",use_last_error=True)
user.CreateDesktopW.restype = wt.HANDLE
user.CreateDesktopW.argtypes = [wt.LPCWSTR,wt.LPCWSTR,c.c_void_p,wt.DWORD,wt.DWORD,c.c_void_p]
user.CloseDesktop.argtypes = [wt.HANDLE]
name = "EIFbatch%d" % os.getpid()
desk = user.CreateDesktopW(name,None,None,0,0x01ff,None)
if not desk:
    raise c.WinError(c.get_last_error())
try:
    # Python's STARTUPINFO wrapper omits lpDesktop. Set it explicitly via CreateProcessW.
    class Start(c.Structure):
        _fields_ = [("cb", wt.DWORD),("reserved",wt.LPWSTR),("desktop",wt.LPWSTR),
                    ("title",wt.LPWSTR),("geometry",wt.DWORD*7),("flags",wt.DWORD),
                    ("show",wt.WORD),("reserved2",wt.WORD),("res",c.c_void_p),
                    ("input",wt.HANDLE),("output",wt.HANDLE),("error",wt.HANDLE)]
    class Info(c.Structure):
        _fields_ = [("process",wt.HANDLE),("thread",wt.HANDLE),("pid",wt.DWORD),("tid",wt.DWORD)]
    import msvcrt
    k = c.WinDLL("kernel32",use_last_error=True)
    k.CreateProcessW.argtypes = [wt.LPCWSTR,wt.LPWSTR,c.c_void_p,c.c_void_p,wt.BOOL,
                                wt.DWORD,c.c_void_p,wt.LPCWSTR,c.POINTER(Start),c.POINTER(Info)]
    k.WaitForSingleObject.argtypes = [wt.HANDLE,wt.DWORD]
    k.GetExitCodeProcess.argtypes = [wt.HANDLE,c.POINTER(wt.DWORD)]
    k.CloseHandle.argtypes = [wt.HANDLE]
    label = sys.argv[1]
    if not label.replace("_","").isalnum():
        raise ValueError(label)
    temp = Path(os.environ.get("EIF_TEMP", "D:/r17c/tmp"))
    temp.mkdir(parents=True, exist_ok=True)
    os.environ.update(TEMP=str(temp),TMP=str(temp),PYTHONUTF8="1",PYTHONUNBUFFERED="1")
    args = sys.argv[2:]
    if not args:
        args = [r"D:\Xilinx\Vivado\2023.1\bin\vivado.bat","-mode","batch","-notrace",
                "-source",(root/"scripts"/(label+".tcl")).as_posix(),"-log",label+".log","-journal",label+".jou"]
    cmd = sp.list2cmdline(args)
    if args[0].lower().endswith((".bat",".cmd")):
        cmd = 'cmd.exe /d /s /c "'+cmd+'"'
    with open(os.devnull,"rb") as stdin, (out/(label+".console.log")).open("wb") as log:
        si = Start()
        si.cb,si.desktop,si.flags,si.show = c.sizeof(Start), name, 0x101, 0
        si.input = msvcrt.get_osfhandle(stdin.fileno())
        si.output = si.error = msvcrt.get_osfhandle(log.fileno())
        for handle in (si.input,si.output):
            os.set_handle_inheritable(handle,True)
        pi = Info()
        if not k.CreateProcessW(None,c.create_unicode_buffer(cmd),None,None,True,sp.CREATE_NO_WINDOW,
                                None,str(out),c.byref(si),c.byref(pi)):
            raise c.WinError(c.get_last_error())
        print(name,pi.pid,cmd,flush=True)
        k.CloseHandle(pi.thread)
        if k.WaitForSingleObject(pi.process,0xffffffff)!=0:
            raise c.WinError(c.get_last_error())
        status = wt.DWORD()
        if not k.GetExitCodeProcess(pi.process,c.byref(status)):
            raise c.WinError(c.get_last_error())
        k.CloseHandle(pi.process)
        print("exit",status.value,flush=True)
        sys.exit(status.value)
finally:
    user.CloseDesktop(desk)
