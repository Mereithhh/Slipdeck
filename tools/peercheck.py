"""Synthetic two-Mac checks. One ssh host alias and an explicit reachable listener address."""
import sys,subprocess as sp,os,base64,selectors,statistics,contextlib,pathlib,tempfile,secrets,re,time,shlex
if len(sys.argv)!=3:sys.exit("usage: python3 tools/peercheck.py <ssh-alias> <peer-host> | local 127.0.0.1")
alias,address=sys.argv[1:]
if not re.fullmatch(r'[a-zA-Z0-9][a-zA-Z0-9_.-]*',alias) or not re.fullmatch(r'[a-zA-Z0-9.:-]+',address):sys.exit("check host")
here=pathlib.Path(__file__).resolve().parent.parent
os.chdir(here)
ssh=[] if alias=='local' else ['ssh','-T','-oBatchMode=yes','-oStrictHostKeyChecking=yes','-oConnectTimeout=6',alias]
files=['Sources/'+i+'.swift' for i in ('Model','Database','Store','Sync','Transfer')]+['tools/Peer.swift']
flags=['xcrun','swiftc','-swift-version','5','-O','-parse-as-library']
root=pathlib.Path(tempfile.gettempdir())
root.mkdir(parents=True,exist_ok=True)
key=base64.b64encode(secrets.token_bytes(32)).decode()
port=str(52000+secrets.randbelow(10000))
def send(process,s):
    process.stdin.write((s+'\n').encode())
    process.stdin.flush()
def receive(process):
    with selectors.DefaultSelector() as sel:
        sel.register(process.stdout,selectors.EVENT_READ)
        if not sel.select(45) or process.stdout.readline().strip()!=b'OK':raise RuntimeError("peer check failed")
def command(process,s):
    send(process,s)
    receive(process)
with contextlib.ExitStack() as stack:
    def temp():
        return stack.enter_context(tempfile.TemporaryDirectory(dir=root,prefix='peer-'))
    main=temp()
    sp.run(flags+files+['-o',main+'/peer'],check=True)
    if ssh:
        office=sp.check_output(ssh+['umask 077; mktemp -d /tmp/peer-XXXXXXXX'],text=True).strip()
        if not re.fullmatch('/tmp/peer-[a-zA-Z0-9]{8}',office):raise ValueError("unexpected temporary path")
        stack.callback(sp.run,ssh+['rm -rf '+shlex.quote(office)])
        bundle=sp.check_output(['tar','-cf','-']+files,env={**os.environ,'COPYFILE_DISABLE':'1'})
        sp.run(ssh+['cd '+office+' && tar -xf - && '+shlex.join(flags+files+['-o','peer'])],input=bundle,check=True)
    else:office=temp()
    def endpoint(cmd):
        p=sp.Popen(cmd,stdin=sp.PIPE,stdout=sp.PIPE)
        def finish():
            if p.poll() is None:
                p.stdin.close()
                try:p.wait(timeout=3)
                except sp.TimeoutExpired:p.terminate();p.wait()
        stack.callback(finish)
        command(p,key)
        return p
    server=ssh+[(office if ssh else main)+'/peer',office,'listen',port]
    client=[main+'/peer',main,address,port]
    a=endpoint(server)
    b=endpoint(client)
    command(a,'write initial')
    command(a,'connect');command(b,'connect');command(b,'read initial')
    values=[]
    for i in range(30):
        x,y=(a,b) if i%2==0 else (b,a)
        t=time.monotonic()
        command(x,'write sample'+str(i));command(y,'read sample'+str(i))
        values.append((time.monotonic()-t)*1000)
    command(a,'sendCard initial');command(b,'receiveCard initial')
    command(b,'sendCard sample29');command(a,'receiveCard sample29')
    print('card handoff both ways, synthetic IDs only, no system clipboard access')
    command(b,'board');command(a,'verify')
    command(a,'reorder');command(b,'ordered')
    for p in (b,a):command(p,'disconnect')
    command(a,'delete initial');command(b,'edit initial');command(b,'write offline')
    for p in (a,b):
        p.stdin.close()
        if p.wait(timeout=15)!=0:raise RuntimeError("test process did not close cleanly")
    a=endpoint(server)
    b=endpoint(client)
    for p in (a,b):command(p,'connect')
    command(a,'read offline')
    for p in (a,b):command(p,'removed initial');command(p,'verify')
    command(b,'interrupt');command(a,'large');command(b,'interrupted')
    command(a,'write afterLarge')
    for p in (a,b):
        p.stdin.close()
        if p.wait(timeout=15)!=0:raise RuntimeError("interrupted transfer did not close")
    a=endpoint(server)
    b=endpoint(client)
    command(a,'connect');command(b,'connect')
    command(b,'resumed');command(b,'read afterLarge')
    print('8 MiB transfer resumed after both processes restarted at 2 MiB, trailing text intact')
    # Cold bootstrap from a third, empty library after the configured peer disconnects.
    for p in (b,a):command(p,'disconnect')
    c=endpoint([main+'/peer',temp(),address,port])
    command(a,'connect');command(c,'connect')
    command(c,'read offline');command(c,'removed initial');command(c,'verify');command(c,'ordered')
    print('loopback' if not ssh else 'two Macs' ,'bootstrap, bidirectional, board rename and order, PNG decode, link interruption, process restart, delete conflict, new-device restore passed')
    print('30 transfers incl. control overhead p50/p95 ms',round(statistics.median(values),3),round(sorted(values)[28],3))
