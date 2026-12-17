const {chromium}=require('playwright');const fs=require('fs');
const [w,cnt]=process.argv.slice(2).map(Number);
(async()=>{
 const b=await chromium.launch();const p=await b.newPage({viewport:{width:1080,height:1920}});
 p.on('pageerror',e=>console.log('ERR',e.message));
 await p.goto('file:///tmp/claude-0/s/100854666087/scratchpad/ad/index.html');await p.waitForFunction('window.READY');
 const total=await p.evaluate(()=>TL.total);const N=Math.ceil(total*30);
 for(let i=w;i<N;i+=cnt){await p.evaluate(t=>seek(t),i/30);
  await p.screenshot({path:`frames/${String(i).padStart(5,'0')}.jpg`,type:'jpeg',quality:94});}
 await b.close();console.log('worker',w,'done');
})();
