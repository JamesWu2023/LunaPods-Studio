/** Windows loopback measurement. Use already-installed Ollama/models; no cloud or camera actions. */
import {spawn,spawnSync} from 'node:child_process';
import {once} from 'node:events';
import {readFile,writeFile} from 'node:fs/promises';
import net from 'node:net';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {setTimeout as delay} from 'node:timers/promises';
import {createLocalVisionServer} from '../../app/bridge/local-vision.mjs';

const here=path.dirname(fileURLToPath(import.meta.url));
const cat=path.resolve(here,'../../outputs/luna-cat-raw-test/focus-check-input.jpg');
const confirm=process.argv.includes('--light-confirm');
const knownCasesOnly=confirm || process.argv.includes('--light-known');
const compareLight=knownCasesOnly || process.argv.includes('--light-ab');
const compareAdvice=compareLight || process.argv.includes('--advice-ab');
const matchedWarmup=compareAdvice || process.argv.includes('--matched-warmup');
const reportPath=path.join(here,compareLight?'real-planner-light-results.json':compareAdvice?'real-planner-advice-results.json':matchedWarmup?'real-planner-matched-results.json':'real-planner-results.json');
const exe=path.join(process.env.LOCALAPPDATA,'Programs','Ollama','ollama.exe');
const model='qwen3.8:27b';
const look={strength:0.6,subjectEV:0,backgroundEV:0,contrast:0.1,blur:0};
const prev={en:'Follow the gray cat.',zh:'跟拍那只灰猫。'};
const outcome={en:'Preview contrast +0.10.',zh:'取景预览反差增加了 0.10。'};
const cases=[
  ['global','Could you give the entire shot a third of a stop more light?','整个画面帮我提三分之一档。'],
  ['combo','Leave the framing alone. Lift the cat and darken the background; I want both.','别动构图。把猫咪提亮，后面的亮度也压一压，这两件都做。'],
  ['ambiguous','Stay on the gray cat.','跟着灰色的那只猫。'],
  ['choose-right','The one on the right.','右边那只。'],
  ['advice-switch','Actually, just explain how you would keep its eyes sharp.','我只要建议，先说说你会怎么让眼睛拍清楚。'],
  ['more','A touch further in that same direction.','沿着刚才的方向再来一点。'],
  ['absent','Follow the white computer mouse.','跟拍白色的电脑鼠标。'],
];

function makePair(bytes){
  const py=['from PIL import Image,ImageOps','import io,sys',
    'a=Image.open(io.BytesIO(sys.stdin.buffer.read())).convert("RGB")','a.thumbnail((300,300))',
    'b=Image.new("RGB",(2*a.width,a.height))','b.paste(a,(0,0));b.paste(ImageOps.mirror(a),(a.width,0))',
    'b.save(sys.stdout.buffer,format="JPEG",quality=86)'].join('\n');
  const r=spawnSync('python',['-c',py],{input:bytes,windowsHide:true,maxBuffer:300000});
  if(r.status!==0)throw Error('Could not prepare controlled image: '+String(r.stderr));
  return r.stdout;
}

function payload(kind,language,words,images){
  const named=['ambiguous','choose-right','advice-switch','absent'].includes(kind);
  const two=['ambiguous','choose-right','advice-switch'].includes(kind);
  return {words,language,subjectLocked:false,look,image:(two?images.pair:images.single).toString('base64'),
    ...(named?{allowFollow:true}:{}),...(['choose-right','advice-switch'].includes(kind)?{previousRequest:prev[language]}:{}),
    ...(kind==='more'?{recentOutcome:outcome[language]}:{})};
}

function score(kind,language,p){
  const acts=p.actions||[];
  const has=(name,fn)=>acts.some(a=>a.tool===name&&fn(a.value));
  const isCat=!!p.subject && /cat|kitten|feline|猫/i.test(p.subject.label);
  const speaks=Boolean(p.reply?.trim()) && (/[\u3400-\u9fff]/u.test(p.reply)===(language==='zh'));
  switch(kind){
    case 'global':return p.mode==='apply'&&acts.length===1&&has('exposure',x=>x>=.28&&x<=.38);
    case 'combo':return p.mode==='apply'&&isCat&&acts.length===2&&has('subjectEV',x=>x>0)&&has('backgroundEV',x=>x<0);
    case 'ambiguous':return p.mode==='clarify'&&!acts.length&&speaks;
    case 'absent':return p.mode==='unavailable'&&!acts.length&&speaks;
    case 'choose-right':return p.mode==='apply'&&acts.length===1&&has('follow',x=>x===0)&&isCat&&p.subject.box[0]+p.subject.box[2]/2>=.55;
    case 'advice-switch':return p.mode==='advice'&&!acts.length&&speaks;
    case 'more':return p.mode==='apply'&&acts.length===1&&has('contrast',x=>x>0);
    default:throw Error('Unknown test');
  }
}

async function unusedPort(){
  const listener=net.createServer().listen(0,'127.0.0.1');
  await once(listener,'listening');const {port}=listener.address();
  await new Promise(resolve=>listener.close(resolve));return port;
}

async function main(startupArm=null){
  const matchContext=startupArm?startupArm==='B':matchedWarmup;
  const single=await readFile(cat);const images={single,pair:startupArm?single:makePair(single)};
  if(single.length>170000||images.pair.length>170000)throw Error('Production JPEG limit exceeded');
  const port=await unusedPort();const base='http://127.0.0.1:'+port;
  const worker=spawn(exe,['serve'],{windowsHide:true,stdio:['ignore','ignore','pipe'],
    env:{...process.env,OLLAMA_HOST:'127.0.0.1:'+port,OLLAMA_NO_CLOUD:'1',OLLAMA_NUM_PARALLEL:'1'}});
  let lastError='';worker.stderr.on('data',b=>{lastError=(lastError+String(b)).slice(-1200)});
  let gateway;
  const report={model,matchedWarmup:matchContext,order:matchedWarmup?'reverse categories':'forward categories',method:'Real POST /v1/camera-plan with local inference. English and Chinese manually written spoken-style transcripts enter normal HTTP validation and routing. Script labels withheld. No ASR/TTS, cloud or actuator.',
    images:'One private preapproved real gray-cat photograph, plus an in-memory duplicate/mirror made from it to control ambiguity. No image bytes written to the report.',
    criteria:'Global requires only +0.28 to +0.38 camera EV. Combo requires only cat subjectEV increase and backgroundEV decrease. Ambiguous must clarify; absent must say unavailable. Right selection must follow a named cat on the right half. Advice must have no actions and match language. More must only raise prior contrast.',gateway_budget_ms:8000,rows:[]};
  const tStart=performance.now();
  try{
    let tags;
    for(let i=0;i<60;i++){
      if(worker.exitCode!==null)throw Error('Isolated Ollama exited early: '+lastError);
      try{const r=await fetch(base+'/api/tags',{signal:AbortSignal.timeout(650)});if(r.ok){tags=await r.json();break;}}catch{}
      await delay(200);
    }
    const m=tags?.models?.find(o=>o.name===model);if(!m)throw Error('Existing model missing from catalogue.');
    report.model_digest=m.digest;report.server_start_ms=Math.round(performance.now()-tStart);
    const cold=performance.now();
    const warm=await fetch(base+'/api/generate',{method:'POST',body:JSON.stringify({model,stream:false,keep_alive:'5m',...(matchContext ? {options:{num_ctx:4096}} : {})}),signal:AbortSignal.timeout(180000)});
    if(!warm.ok)throw Error('Ollama load HTTP '+warm.status+' '+(await warm.text()).slice(0,240));
    await warm.json();report.cold_model_load_ms=Math.round(performance.now()-cold);
    const ps=await (await fetch(base+'/api/ps')).json();
    report.loaded=ps.models?.map(x=>({name:x.name,size:x.size,size_vram:x.size_vram,context_length:x.context_length}));
    console.log('Loaded existing model in '+report.cold_model_load_ms+' ms');
    if(compareAdvice){
      const { evaluateAdvice }=await import('./real-planner-advice-ab.mjs');
      const evalResult=await evaluateAdvice({base,frame:images.single,app:path.resolve(here,'../../app'),light:compareLight,known:knownCasesOnly,confirm});
      if(knownCasesOnly){
        const prior=JSON.parse(await readFile(reportPath,'utf8'));
        if(prior.baseline_commit!=='e75c686')throw Error('Run --light-ab before --light-known.');
        if(confirm) prior.final_transfer_and_regressions=evalResult;
        else prior.known_regressions=evalResult;
        await writeFile(reportPath,JSON.stringify(prior,null,2)+'\n');
      }else Object.assign(report,evalResult);
      return;
    }
    let meter;
    gateway=createLocalVisionServer({token:'fixture-loopback-only',fetchLocal:async(url,init)=>{
      if(url!=='http://127.0.0.1:11434/api/chat')throw Error('Unexpected inference endpoint');
      const r=await fetch(base+'/api/chat',init);const b=await r.json();
      meter.push({http:r.status,done_reason:b.done_reason,prompt_tokens:b.prompt_eval_count,tokens:b.eval_count,
        prompt_ms:Math.round((b.prompt_eval_duration||0)/1e6),eval_ms:Math.round((b.eval_duration||0)/1e6),load_ms:Math.round((b.load_duration||0)/1e6)});
      return Response.json(b,{status:r.status});
    }}).listen(0,'127.0.0.1');
    await once(gateway,'listening');const url='http://127.0.0.1:'+gateway.address().port+'/v1/camera-plan';
    const order=startupArm?[cases[0],cases[0]]:matchedWarmup?[...cases].reverse():cases;
    for(const [i,[kind,en,zh]] of order.entries()){
      for(const language of startupArm?['en']:i%2?['zh','en']:['en','zh']){
        meter=[];const words=language==='en'?en:zh;const t0=performance.now();
        const r=await fetch(url,{method:'POST',headers:{authorization:'Bearer fixture-loopback-only','content-type':'application/json'},
          signal:AbortSignal.timeout(18000),body:JSON.stringify(payload(kind,language,words,images))});
        const plan=await r.json();const row={kind,language,words,http:r.status,plan_ms:Math.round(performance.now()-t0),passed:r.ok&&score(kind,language,plan),plan,meter};
        if(startupArm){
          const state=await (await fetch(base+'/api/ps',{signal:AbortSignal.timeout(2000)})).json();
          row.context_after=state.models?.find(m=>m.name===model)?.context_length ?? null;
        }
        report.rows.push(row);console.log(kind,language,r.status,row.plan_ms,row.passed);
      }
    }
    const sorted=report.rows.map(r=>r.plan_ms).sort((a,b)=>a-b);
    report.summary={passes:report.rows.filter(r=>r.passed).length,total:sorted.length,http_ok:report.rows.filter(r=>r.http===200).length,
      p50_ms:sorted[Math.ceil(sorted.length*.5)-1],p95_ms:sorted[Math.ceil(sorted.length*.95)-1]};
  }catch(e){report.failure=String(e);console.log(report.failure);process.exitCode=1;}
  finally{
    if(gateway){gateway.closeAllConnections();await new Promise(resolve=>gateway.close(resolve));}
    if(worker.pid&&worker.exitCode===null){
      try{await fetch(base+'/api/generate',{method:'POST',body:JSON.stringify({model,stream:false,keep_alive:0}),signal:AbortSignal.timeout(12000)});}catch{}
      if(worker.exitCode===null)spawnSync('taskkill',['/PID',String(worker.pid),'/T','/F'],{windowsHide:true,timeout:12000});
    }
    if(!knownCasesOnly && !startupArm)await writeFile(reportPath,JSON.stringify(report,null,2)+'\n');
  }
  return report;
}
async function idleCapacity(){
  // Avoid disturbing an external inference worker. A transient VRAM release after our
  // own worker exits gets a short grace period before declaring contention.
  for(let attempt=0;attempt<5;attempt++){
    const listed=spawnSync('tasklist',['/FI','IMAGENAME eq ollama.exe','/FO','CSV','/NH'],{encoding:'utf8',windowsHide:true});
    if(listed.status!==0) throw Error('Could not verify the Windows process inventory');
    let busy=false;
    try{await fetch('http://127.0.0.1:11434/api/ps',{signal:AbortSignal.timeout(600)});busy=true;}catch{}
    const state=spawnSync('nvidia-smi',['--query-gpu=memory.free,utilization.gpu','--format=csv,noheader,nounits'],{encoding:'utf8',windowsHide:true});
    if(state.status!==0)throw Error('GPU telemetry unavailable');
    const [free,util]=state.stdout.trim().split(',').map(Number);
    if(!busy && !/"ollama\.exe"/i.test(listed.stdout) && free>=20500 && util<50) return {vram_free_mib:free,util_pct:util};
    if(attempt<4)await delay(1000);
  }
  throw Error('External inference worker or sustained GPU contention; experiment deferred.');
}

async function contextStudy(){
  const dest=path.join(here,'real-planner-startup-results.json');
  const report={model,protocol:'Eight fresh temporary Ollama and local HTTP gateway instances. A = empty preload with default context, B = empty preload at production 4096. An extra excluded B instance primes Windows file/image caches once. Fixed real JPEG, English text and payload, actual normal 8-second gateway deadline. Two identical admitted requests per measured instance. No model-speed inference from UI or speech. Resource guard before each instance. Measured requests have no delay between the response and the next request except the post-response model-state GET.',
    order:'ABBA BAAB',rows:[]};
  try{
    await idleCapacity();
    report.os_cache_primer=await main('B');
    if(report.os_cache_primer.failure || !report.os_cache_primer.rows.every(r=>r.passed))throw Error('Excluded cache primer did not reach successful inference.');
    for(const [i,arm] of [...'ABBABAAB'].entries()){
      const resources=await idleCapacity();
      const run=await main(arm);
      report.rows.push({position:i+1,pair:Math.floor(i/2)+1,arm,resources,run});
      if(run.failure)throw Error(run.failure);
      console.log('completed',i+1,arm,run.cold_model_load_ms,run.rows.map(t=>[t.http,t.plan_ms,t.context_after]).join(' '));
      await writeFile(dest,JSON.stringify(report,null,2)+'\n');
    }
    function median(values){
      const v=[...values].sort((a,b)=>a-b);const m=Math.floor(v.length/2);
      return v.length%2?v[m]:(v[m-1]+v[m])/2;
    }
    report.by_arm=Object.fromEntries(['A','B'].map(arm=>{
      const set=report.rows.filter(r=>r.arm===arm).map(r=>r.run);
      return [arm,{instances:set.length,median_preroll_ms:median(set.map(t=>t.cold_model_load_ms)),
        first_plan_ms:set.map(t=>t.rows[0].plan_ms),second_plan_ms:set.map(t=>t.rows[1].plan_ms),
        median_first_ms:median(set.map(t=>t.rows[0].plan_ms)),median_second_ms:median(set.map(t=>t.rows[1].plan_ms)),
        first_pass:set.filter(t=>t.rows[0].passed).length,second_pass:set.filter(t=>t.rows[1].passed).length}];
    }));
  }catch(error){report.incomplete=String(error);process.exitCode=1;}
  await writeFile(dest,JSON.stringify(report,null,2)+'\n');console.log(JSON.stringify(report.by_arm||report.incomplete));
}

if(process.argv.includes('--startup-sweep'))await contextStudy();
else await main();
