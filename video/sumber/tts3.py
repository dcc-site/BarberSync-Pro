import json,subprocess,base64
V="nPczCjzI2devNBz1zQrb"
out={}
for l in json.load(open('narasi2.json')):
    body=json.dumps({"text":l["text"],"model_id":"eleven_multilingual_v2","language_code":"id",
      "voice_settings":{"stability":0.45,"similarity_boost":0.8,"style":0.3,"use_speaker_boost":True,"speed":1.04}})
    r=subprocess.run(["curl","-s","-X","POST",f"https://api.elevenlabs.io/v1/text-to-speech/{V}/with-timestamps?output_format=mp3_44100_128",
      "-H","Content-Type: application/json","-d",body],capture_output=True,text=True)
    d=json.loads(r.stdout)
    if "audio_base64" not in d: print(l["id"],r.stdout[:300]); continue
    open(f"audio2/{l['id']}.mp3","wb").write(base64.b64decode(d["audio_base64"]))
    a=d["alignment"]
    out[l["id"]]={"text":l["text"],"chars":a["characters"],"t0":a["character_start_times_seconds"],"t1":a["character_end_times_seconds"]}
    print(l["id"],"ok",a["character_end_times_seconds"][-1])
json.dump(out,open("align2.json","w"))
