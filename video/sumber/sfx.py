import json,subprocess
S={
 "whoosh":("fast smooth whoosh transition swipe, clean, short",1.0),
 "scribble":("pencil scribbling and crossing out on paper, quick",1.2),
 "paper":("notebook page flip and crumple, short",1.0),
 "cardswish":("sleek plastic card sliding in with soft shimmer swoosh",1.4),
 "pop":("soft bubbly UI pop click, clean app notification",0.5),
 "beep":("barcode scanner beep, single clean successful scan",0.6),
 "ding":("bright coin collect ding, game reward, short sparkle",0.7),
 "kaching":("cash register ka-ching with coins, satisfying",1.4),
 "sparkle":("rising magical sparkle shimmer chime, logo reveal sting",2.0),
 "tick":("tiny mechanical counter tick click, very short",0.3),
}
for k,(t,d) in S.items():
    r=subprocess.run(["curl","-s","-o",f"audio/{k}.mp3","-w","%{http_code}","-X","POST","https://api.elevenlabs.io/v1/sound-generation?output_format=mp3_44100_128",
     "-H","Content-Type: application/json","-d",json.dumps({"text":t,"duration_seconds":d,"prompt_influence":0.5})],capture_output=True,text=True)
    print(k,r.stdout)
r=subprocess.run(["curl","-s","-o","audio/music.mp3","-w","%{http_code}","-X","POST","https://api.elevenlabs.io/v1/music?output_format=mp3_44100_128",
 "-H","Content-Type: application/json","-d",json.dumps({"prompt":"Upbeat modern instrumental advertisement background music, light groovy house beat, warm bass, bright plucks, confident and fresh, no vocals, builds gently","music_length_ms":46000,"force_instrumental":True})],capture_output=True,text=True)
print("music",r.stdout)
