import json,sys,glob,os
since=int(sys.argv[1]) if len(sys.argv)>1 else 0
for p in sorted(glob.glob('*-*.json'),key=lambda p:int(p[:-5].split('-')[-1])):
    if int(p[:-5].split('-')[-1])<since: continue
    d=json.load(open(p)); s=d['samples']; print('==',p[:-5],'stab',d.get('stabilizationInUse'),'screen',d['job'].get('screen'),'rot',d['job']['rotation'],d.get('error') or '')
    if not s: continue
    l=s[-1]; t=l['stats']; n=max(1,t['frames'])
    prev=0; out=[]
    for x in s:
        k=x['stats']['lateFrames']
        if k!=prev: out.append((round(x['second'],1),k-prev)); prev=k
    print('  frames',t['frames'],'late',t['lateFrames'],t.get('lateReasons'),'at',out[:8],'| LUT ms',round(1e3*t['renderSeconds']/n,2),'max',round(1e3*t['slowestRender'],1),'| all ms',round(1e3*t.get('frameSeconds',0)/n,2),'max',round(1e3*t.get('slowestFrame',0),1))
    print('  heat',sorted({x['heat'] for x in s}),'batt',s[0]['battery'],l['battery'],'mem',round(max(x['memoryMB'] for x in s)),'iso',l['iso'],'err',t['renderErrors'])
    for f in d['files']: print('  file',round(f['seconds'],2),'s',f['frames'],'fr drop',f['dropped'],round(f['bytes']/1e6),'MB',round(f['bytes']*60/f['seconds']/1e6),'MB/min','V',f['videoRange'],'A',f['audioRange']) if f.get('seconds') else print('  file',f)
