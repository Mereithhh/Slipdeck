"""Metadata only. Does not interact with windows or pasteboards."""
import os,sys,time,subprocess,statistics,sqlite3,pathlib,ctypes
p=pathlib.Path.home()/'Library/Application Support/com.wiheads.paste-setapp'
d=sqlite3.connect((p/'db.sqlite').as_uri()+'?mode=ro',uri=True)
print('30d',d.execute("SELECT count(*) FROM ZITEMENTITY WHERE ZLIST IS NULL AND ZTIMESTAMP>=strftime('%s','now','-30 days')-978307200").fetchone()[0])
print('recent types',d.execute('SELECT ZRAWTYPE,count(*) FROM (SELECT ZRAWTYPE FROM ZITEMENTITY WHERE ZLIST IS NULL ORDER BY ZTIMESTAMP DESC LIMIT 30) GROUP BY 1').fetchall())
print('boards, favorites',d.execute('SELECT count(distinct l.Z_PK),count(i.Z_PK) FROM ZLISTENTITY l LEFT JOIN ZITEMENTITY i ON i.ZLIST=l.Z_PK WHERE l.ZRAWTYPE=2').fetchone())
print('disk KiB',sum(int(subprocess.check_output(['du','-sk',f]).split()[0]) for f in [p/'db.sqlite',p/'db.sqlite-wal',p/'.db_SUPPORT'] if f.exists()))
pid=int(subprocess.check_output(['pgrep','-x','Paste']).split()[0])
def sample():
    r=(ctypes.c_uint64*64)()
    if ctypes.CDLL(None).proc_pid_rusage(pid,2,ctypes.byref(r)): raise RuntimeError('rusage unavailable')
    return time.monotonic(), r[8], r[2]+r[3], r[18],r[19]
a=[sample()]
for i in range(int(sys.argv[1]) if len(sys.argv)>1 else 60):
    time.sleep(1)
    a.append(sample())
print('samples',len(a),'median RSS MiB',statistics.median(x[1] for x in a)/1048576,'cpu ticks,read,write deltas',[a[-1][i]-a[0][i] for i in (2,3,4)])
