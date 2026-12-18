import json,subprocess
al=json.load(open('align3.json'))
order=['n1','n2','n3','n4','n5','n6','n7','n8']
dur={k:float(subprocess.check_output(['ffprobe','-v','error','-show_entries','format=duration','-of','csv=p=0',f'audio3/{k}.mp3']).decode()) for k in order}
gaps={'n1':0.5,'n2':0.3,'n3':0.3,'n4':0.28,'n5':0.28,'n6':0.28,'n7':0.28,'n8':0}
t=0.5; TL={}
for k in order:
    TL[k]={"s":round(t,3),"d":dur[k],**al[k]}
    t+=dur[k]+gaps[k]
TL['total']=round(t+2.6,2)
open('timeline3.js','w').write('window.TL='+json.dumps(TL)+';')
json.dump(TL,open('timeline3.json','w'))
print({k:(v['s'],round(v['s']+v['d'],2)) for k,v in TL.items() if k!='total'},TL['total'])
