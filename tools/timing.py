import tempfile,pathlib,subprocess,time,statistics
root=pathlib.Path(tempfile.gettempdir())
root.mkdir(exist_ok=True,parents=True)
exe='build/Slipdeck.app/Contents/MacOS/Slipdeck'
with tempfile.TemporaryDirectory(dir=root) as parent:
    results=[]
    for n in range(21):
        start=time.monotonic()
        out=subprocess.check_output([exe,'--startup-lab',parent+'/launch'+str(n)],timeout=20)
        assert out.strip()==b'ready'
        results.append((time.monotonic()-start)*1000)
    print('process launch, fresh library, first (cache uncontrolled), repeat median, p95 ms',
        round(results[0],2),round(statistics.median(results[1:]),2),round(sorted(results[1:])[18],2),flush=True)
    for mode in ('timing','fast'):
        subprocess.run([exe,'--'+mode+'-lab',parent+'/'+mode],check=True,timeout=60)
