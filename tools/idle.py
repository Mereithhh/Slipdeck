"""Compare 60s of per-process accounting, without requesting power metrics privileges."""
import ctypes as c,os,subprocess as sp,time,pathlib,tempfile,statistics
lib=c.CDLL(None)
base=(c.c_uint32*2)()
if lib.mach_timebase_info(c.byref(base)): raise RuntimeError("timebase unavailable")
def snapshot(pid):
    r=(c.c_uint64*64)()
    if lib.proc_pid_rusage(pid,2,c.byref(r)): raise RuntimeError("rusage unavailable")
    return time.monotonic(), r[8], (r[2]+r[3])*base[0]/base[1]/1e9, r[18],r[19],r[4],r[5]
def report(name,rows):
    delta=lambda i:rows[-1][i]-rows[0][i]
    print(name,'samples',len(rows),'RSS median MiB',round(statistics.median(r[1] for r in rows)/1048576,2),
          'CPU %',round(100*delta(2)/delta(0),3),'read/write',delta(3),delta(4),'wakeups pkg/interrupt',delta(5),delta(6))
root=pathlib.Path(tempfile.gettempdir())
root.mkdir(parents=True,exist_ok=True)
with tempfile.TemporaryDirectory(dir=root) as tmp:
    with sp.Popen(['build/Slipdeck.app/Contents/MacOS/Slipdeck','--idle-lab',tmp+'/data']) as proc:
        names={'Slipdeck isolated':proc.pid}
        pid=sp.run(['pgrep','-x','Paste'],capture_output=True).stdout.split()
        if pid:names['Paste live']=int(pid[0])
        rows={name:[] for name in names}
        start=time.monotonic()
        for second in range(3,64):
            time.sleep(max(0,start+second-time.monotonic()))
            for name,pid in names.items():
                try:rows[name].append(snapshot(pid))
                except RuntimeError:pass
        for name,data in rows.items():
            if len(data)>1:report(name,data)
        if proc.wait()!=0:raise RuntimeError("isolated app failed")
