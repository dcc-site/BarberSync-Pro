import numpy as np, json, subprocess, wave
SR=44100
TL=json.load(open('timeline5.json')); TOTAL=TL['total']; N=int(TOTAL*SR)
def dec(path):
    raw=subprocess.check_output(['ffmpeg','-v','error','-i',path,'-f','f32le','-ac','2','-ar',str(SR),'-'])
    return np.frombuffer(raw,dtype=np.float32).reshape(-1,2).copy()
def place(buf,x,t,g=1.0):
    i=int(t*SR); j=min(len(buf),i+len(x))
    if i<len(buf): buf[i:j]+=x[:j-i]*g
# --- narration
narr=np.zeros((N,2),np.float32)
for k in ['n1','n2','n3','n4','n5','n6','n7','n8']:
    x=dec(f'audio4/{k}.mp3'); x=x/(np.abs(x).max()+1e-9)*.9
    place(narr,x,TL[k]['s'])
# --- sfx
base={'whoosh':.45,'scribble':.55,'paper':.55,'cardswish':.55,'pop':.5,'beep':.5,'ding':.45,'kaching':.55,'sparkle':.55,'tick':.4,'thud':.85}
cache={}
sfx=np.zeros((N,2),np.float32)
for c in json.load(open('cues5.json')):
    s=c['s']
    if s not in cache:
        x=dec(f'audio/{s}.mp3'); x=x/(np.abs(x).max()+1e-9); cache[s]=x
    place(sfx,cache[s],c['t'],base[s]*c['v'])
# --- music (synth)
rng=np.random.default_rng(3)
bpm=110; beat=60/bpm; bar=4*beat
mus=np.zeros((N,2),np.float32)
def midi(n): return 440*2**((n-69)/12)
chords=[([57,60,64],33),([53,57,60],29),([48,52,55],36),([55,59,62],31)]  # Am F C G (triad, bass midi)
def env_exp(n,tau): return np.exp(-np.arange(n)/SR/tau)
def tone(f,dur,tau,harm=(1,.5,.25,.12)):
    n=int(dur*SR); t=np.arange(n)/SR; y=sum(a*np.sin(2*np.pi*f*(i+1)*t) for i,a in enumerate(harm)); return y*env_exp(n,tau)
def add(x,t,g,pan=0.0):
    i=int(t*SR); 
    if i>=N: return
    j=min(N,i+len(x)); seg=x[:j-i]
    mus[i:j,0]+=seg*g*(1-max(0,pan)); mus[i:j,1]+=seg*g*(1+min(0,pan))
bars=int(TOTAL/bar)+2
for b in range(bars):
    ch,bass=chords[b%4]; t0=b*bar; intensity=min(1,b/2.0)
    # pad
    n=int(bar*SR); tt=np.arange(n)/SR
    pad=sum(np.sin(2*np.pi*midi(m)*tt)+.5*np.sin(2*np.pi*midi(m)*1.004*tt) for m in ch)*.03
    fade=np.minimum(1,np.minimum(tt/.25,(bar-tt)/.25)); add(pad*fade,t0,1.0)
    # bass 8ths pattern
    pat=[1,0,1,1,0,1,0,1]
    for i,p in enumerate(pat):
        if p: add(tone(midi(bass),beat/2*.95,.22,(1,.4,.15)),t0+i*beat/2,.34*(1 if b>0 else .0))
    # arp 16ths
    seq=[ch[0],ch[1],ch[2],ch[1]+12,ch[2],ch[1],ch[0]+12,ch[1]]
    for i in range(16):
        if b<1 and i%2: continue
        m=seq[i%8]+12; add(tone(midi(m),.35,.11,(1,.45,.2,.1)),t0+i*beat/4,.07*(0.5+0.5*intensity),pan=(-.4 if i%2 else .4))
    # drums
    for i in range(4):
        if b>=1:
            n=int(.28*SR); tt2=np.arange(n)/SR; f=45+90*np.exp(-tt2*30); ph=2*np.pi*np.cumsum(f)/SR
            add(np.sin(ph)*np.exp(-tt2*14),t0+i*beat,.5)
        if b>=3 and i in (1,3):
            n=int(.14*SR); cl=np.diff(rng.standard_normal(n+1))*np.exp(-np.arange(n)/SR*28); add(cl,t0+i*beat,.2)
    if b>=2:
        for i in range(8):
            if i%2==1:
                n=int(.06*SR); h=np.diff(rng.standard_normal(n+1))*np.exp(-np.arange(n)/SR*70); add(h,t0+i*beat/2,.09)
mus=mus[:N]
# fades
f_in=np.minimum(1,np.arange(N)/(SR*1.0)); f_out=np.minimum(1,(N-np.arange(N))/(SR*3.0)); mus*= (f_in*f_out)[:,None]
mus/= (np.abs(mus).max()+1e-9)
# ducking from narration envelope
env=np.abs(narr).max(axis=1); win=int(SR*.08); env=np.convolve(env,np.ones(win)/win,'same'); env=np.convolve((env>0.03).astype(np.float32),np.ones(int(SR*.4))/int(SR*.4),'same')
duck=1-.58*np.clip(env,0,1)
mix=narr*1.0+sfx*.9+mus*(.42*duck)[:,None]
mix=np.tanh(mix*1.1)/np.tanh(1.1)
mix/= max(1,np.abs(mix).max()/.95)
pcm=(mix*32767).astype(np.int16)
with wave.open('mix5_raw.wav','wb') as w: w.setnchannels(2);w.setsampwidth(2);w.setframerate(SR);w.writeframes(pcm.tobytes())
print('ok',TOTAL)
