import json,re
st=json.load(open('stt.json'))
W=[w for w in st['words'] if w.get('type')=='word']
norm=lambda s:re.sub(r'[^a-z0-9]','',s.lower())
lines=json.load(open('narasi.json'))
toks=[]  # (line idx, word, charstart, charend)
for li,l in enumerate(lines):
    for m in re.finditer(r'\S+',l['text']):
        if norm(m.group()): toks.append((li,m.group(),m.start(),m.end()))
print(len(toks),len(W))
assert len(toks)==len(W),[w['text'] for w in W]
for t,w in zip(toks,W):
    if norm(t[1])!=norm(w['text']): print('mismatch',t[1],w['text'])
TL={}
for li,l in enumerate(lines):
    ws=[(t,w) for t,w in zip(toks,W) if t[0]==li]
    s=ws[0][1]['start']; e=ws[-1][1]['end']; n=len(l['text'])
    t0=[None]*n;t1=[None]*n
    for t,w in ws:
        a,b=t[2],t[3]; L=max(1,b-a)
        for i in range(a,b):
            t0[i]=w['start']-s+(w['end']-w['start'])*(i-a)/L
            t1[i]=w['start']-s+(w['end']-w['start'])*(i-a+1)/L
    last=0.0
    for i in range(n):  # fill spaces/punct
        if t0[i] is None: t0[i]=last; t1[i]=last
        last=t1[i]
    TL[l['id']]={'s':round(s,3),'d':round(e-s,3),'text':l['text'],'chars':list(l['text']),'t0':t0,'t1':t1}
TL['total']=round(TL['n8']['s']+TL['n8']['d']+2.6,2)
json.dump(TL,open('timeline.json','w'));open('timeline.js','w').write('window.TL='+json.dumps(TL)+';')
print({k:(v['s'],round(v['s']+v['d'],2)) for k,v in TL.items() if k!='total'},TL['total'])
