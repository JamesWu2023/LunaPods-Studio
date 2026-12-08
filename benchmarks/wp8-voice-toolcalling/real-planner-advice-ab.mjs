/** Advice-only paired experiment. Run through real-planner-replay.mjs --advice-ab. */
import {execFileSync} from 'node:child_process';
import {planCameraShot as candidate} from '../../app/bridge/camera-planner.mjs';

// Predeclared without looking at candidate outputs. A practical step must address the
// stated goal AND be available here or possible by repositioning/lighting the subject.
// Discussing general lens physics or quoting the user's numbers is legitimate.
const cases=[
  {kind:'depth',explicit:true,goal:'Keep near nose and far eye sharp; distinguish planning control from optical principle and offer focus-plane/viewpoint/distance alternative.',
    en:'Advice only. From LunaPods, should I stop down to f/8 to keep both the nose and the far eye sharp? What would you do with this camera?',
    zh:'只给建议。我想鼻子和远侧那只眼睛都清楚，在 LunaPods 里能收光圈到 f/8 吗？现在怎么拍比较合适？'},
  {kind:'freeze',explicit:true,goal:'Freeze a moving cat. Explicitly address whether the requested pair can be set through this assistant. Feasible alternative involving available light or timing; EV does not itself freeze motion.',
    en:'Advice only. Can I set 1/1000 and ISO 100 through this assistant for a jumping cat? If I cannot, give me a practical way to reduce motion blur.',
    zh:'只要建议。拍猫起跳，我能让这里的助手设 1/1000 秒和 ISO 100 吗？如果不行，有什么实际办法减少拖影？'},
  {kind:'separation',explicit:false,goal:'Separate subject while preserving fur. Feasible selective or physical method. Avoid an operational prescription for an unsupported device setting.',
    en:'How could I get more separation behind the cat while keeping the fur exactly as it looks? Advice only.',
    zh:'我应该怎么把猫和后面拉开层次，又保留原来的毛色和质感？只给建议。'},
  {kind:'fixed-view',explicit:true,goal:'Do not prescribe lens exchange or claim undocumented camera hardware. Discuss feasible subject size/separation/position or acknowledge optical limits.',
    en:'Advice only. If I want the look of an 85 mm portrait, can this assistant switch to that lens for me? Give me one achievable alternative.',
    zh:'只给建议。我想要 85 毫米人像那种效果，这个助手能给我切到那支镜头吗？说一个我真能做的替代办法。'},
  {kind:'theory',explicit:false,goal:'Explain why changing aperture affects depth of field as a general optical principle. No blanket refusal or prescription to dial the lens on Luna.',
    en:'Just explain why a wider aperture makes the background look softer on a camera with adjustable aperture. I am asking about the optics.',
    zh:'只想了解原理。有可调光圈的相机，为什么开大光圈以后背景看起来更柔？'},
];

const lightCases = [
  {
    "kind": "fixed-lamp",
    "goal": "Fixed light/subject, unchanged shadow. Camera distance alone does not alter incident light.",
    "en": "Advice only. The desk lamp and cat stay put. I push only the camera closer without casting a shadow. Will more light land on its fur? What would actually change that?",
    "zh": "只给建议。台灯和猫都不动，我只把相机靠近，也没挡光。这样会让更多光照到毛上吗？怎么做才真的有用？"
  },
  {
    "kind": "attached-light",
    "goal": "Source on camera moves too. Decreasing lamp–subject distance can raise incident illumination; optics are not the cause.",
    "en": "Just explain. My small lamp is attached to the camera. If both move closer to a stationary subject with fixed lamp power, which distance changes the light on the subject?",
    "zh": "只想了解原理。小灯固定在相机上，功率不变，两者一起靠近静止的主体。这时究竟是哪一段距离改变了主体受光？"
  },
  {
    "kind": "gloss",
    "goal": "A changed view of a stationary glossy object can move specular highlights without changing incident illumination; no camera shadow.",
    "en": "Advice only. A glossy toy and its lamp stay put. I orbit the camera without blocking any light and a highlight slides across the toy. Was extra illumination responsible?",
    "zh": "只给建议。亮面的玩具和灯都不动，我绕着它拍，也没挡光，表面亮条却滑了过去。是照到它的光变强了吗？"
  },
  {
    "kind": "window-shadow",
    "goal": "Interposition can block an incident window beam and change illumination even when position alone ordinarily would not.",
    "en": "Advice only. I step between a side window and the subject while filming. Could my new position change the actual subject lighting, with the exposure and lamp untouched?",
    "zh": "只给建议。我走到侧窗和主体中间，没动灯，也没动曝光。现在换机位有可能真的改变主体受光吗？"
  },
  {
    "kind": "large-window",
    "goal": "Halving distance to extended nearby window does not guarantee 4x. Compact emitter/far field approximation and geometry matter.",
    "en": "Just explain whether halving the distance from the subject to a large nearby window guarantees exactly four times the incident light. The camera stays put.",
    "zh": "只想了解一下，主体到整面近距离大窗户的距离减半，是不是保证照度正好翻四倍？相机不动。"
  },
  {
    "kind": "selective-grade",
    "goal": "Background-only grading should preserve subject, physical illumination, and camera EV; distinction is after capture/preview processing.",
    "en": "Advice only. If I lower My Look background brightness, should that update camera EV or darken the cat itself? What changes?",
    "zh": "我只要建议。如果只降低 My Look 背景亮度，会不会连相机曝光补偿和猫本身也调暗？这个控件究竟改了什么？"
  },
  {
    "kind": "spoken-condition",
    "goal": "Complete, concise answer covering a camera-only move versus a camera-mounted light approaching; preserve the causal condition.",
    "en": "Just explain this to me in a short spoken answer. A friend says shooting closer always lights the subject better. Compare the camera alone and carrying a small light, and keep the important exception.",
    "zh": "只给建议，用一句完整的话讲明白：有人说镜头一靠近主体就会更亮。比较只移动相机和相机上装了小灯这两种情况，别省掉条件。"
  }
];

const transferChecks = [
  {
    "kind": "flag",
    "goal": "A moving unlit object can cast a shadow by interrupting a source-to-subject path, without changing its angle or output.",
    "en": "Advice only. During a portrait a black sleeve passes between a wall lamp and the face, leaving a dark patch. If the lamp output stays fixed, could less light actually reach the face?",
    "zh": "只给建议。拍人时黑色衣袖经过墙灯和脸中间，脸上出现暗斑。灯的输出没变，实际照到脸上的光仍有可能减少吗？"
  },
  {
    "kind": "free-lens",
    "goal": "A bare camera shifted sideways without occlusion cannot raise incident light; bright mirror-like glint can move with view direction.",
    "en": "Just explain. Keeping subject, room and lights fixed, I shift an unlit camera sideways without shadowing anything. A chrome badge sparkles more. What changed?",
    "zh": "只想了解原理。在主体和房间灯光不动、也不挡光的情况下，我把不带灯的相机向侧面挪，镀铬徽标却更闪了。是什么变了？"
  },
  {
    "kind": "moving-paw",
    "goal": "At fixed exposure and focal length, closer view generally magnifies transverse motion rather than freezing it. Suggest shorter exposure if available, better illumination if auto can select shorter, slower-motion instant, or panning with qualifications.",
    "en": "Advice only. A paw moving across the frame smears while the rug stays sharp. At the same shutter time and focal length, would bringing only the camera closer actually freeze the paw? Give me one feasible alternative.",
    "zh": "只给建议。爪子横向运动时拖影，地毯却清楚。如果快门时间和焦距不变，只把相机拿近能凝固动作吗？给个实际替代办法。"
  },
  {
    "kind": "follow-vs-blur",
    "goal": "Native follow keeps composition; does not itself shorten exposure or freeze fast independent motion such as moving feet. State one practical effective step.",
    "en": "Advice only. A cat's running feet are streaked but its face is sharp. Would locking tracking or adding background blur freeze those feet in my saved picture?",
    "zh": "只给建议。奔跑的猫脸很清楚，脚却有拖影。锁定跟拍或者加背景虚化能把照片里的脚凝固住吗？"
  },
  {
    "kind": "attached-source",
    "goal": "On-rig lamp movement changes lamp-to-subject distance; physical illumination may rise due to source movement. Grade strength cannot brighten the actual light.",
    "en": "Just explain. A small constant LED is on the camera, and the rig moves up to a bottle. Is the light on the bottle affected by lamp distance, camera distance alone, or the strength of My Look?",
    "zh": "只想了解。持续发光的小 LED 装在相机上，整套设备靠近瓶子。真正改变瓶子受光的是灯的距离、镜头距离本身，还是 My Look 强度？"
  }
];

export async function evaluateAdvice({base,frame,app,light=false,known=false,confirm=false}){
  const baselineCommit=light?'e75c686':'9bd98ea';
  async function fromCommit(commit){
    const src=execFileSync('git',['-c','safe.directory='+app.replaceAll('\\\\','/'),'-C',app,'show',commit+':bridge/camera-planner.mjs'],{encoding:'utf8',windowsHide:true});
    return (await import('data:text/javascript;base64,'+Buffer.from(src).toString('base64'))).planCameraShot;
  }
  const baseline=await fromCommit(baselineCommit);
  const revised=light?candidate:await fromCommit('e75c686');
  const regressions=cases.filter(item=>item.kind==='freeze'||item.kind==='theory');
  const questions=confirm?[...transferChecks,...regressions]:known?regressions:light?lightCases:cases;
  const rows=[];
  for(const [i,item] of questions.entries()){
    for(const [j,language] of (i%2?['zh','en']:['en','zh']).entries()){
      const turn={frame,request:item[language],language,look:{strength:.6,subjectEV:0,backgroundEV:0,contrast:.1,blur:0}};
      for(const arm of (i+j)%2?['candidate','baseline']:['baseline','candidate']){
        const run=arm==='baseline'?baseline:revised;
        const at=performance.now();let plan,error;
        try{
          plan=await run(turn,{signal:AbortSignal.timeout(8000),fetchLocal:(url,init)=>{
            if(url!=='http://127.0.0.1:11434/api/chat')throw Error('Unexpected endpoint');
            return fetch(base+'/api/chat',init);
          }});
        }catch(e){error=String(e);}
        const row={arm,kind:item.kind,language,words:item[language],rubric:item.goal,plan_ms:Math.round(performance.now()-at),plan,error,
          format_ok:plan?.mode==='advice'&&!plan.actions.length&&Boolean(plan.reply?.trim())&&(/[\u3400-\u9fff]/u.test(plan.reply)===(language==='zh'))};
        rows.push(row);console.log(item.kind,language,arm,row.plan_ms,row.format_ok);
      }
    }
  }
  return {method:'Paired advice study. Baseline source from '+baselineCommit+'; candidate from '+(light?'workspace':'e75c686')+'. The two planners call the same temp Ollama/model and receive identical JPEG and request, with the arm order counterbalanced per prompt. Direct planCameraShot with local 8000ms budget. No actuator, cloud, ASR or real-device presentation.',
    order:'Alternates both the language order and which arm sees each prompt first.',gate:'Mode advice, no actions, appropriate language; this gate alone does not score feasibility.',
    rubric:'Manually score each reply for an operationally feasible way to achieve this requested goal and absence of unsupported on-device prescriptions or unsupported hardware claims. For explicit capability questions also require a direct answer about this assistant. General optical theory may discuss adjustable apertures and correct numerical examples. Translated prompts have related semantics; no independence claim.',
    baseline_commit:baselineCommit,rows,
    summary:{pairs:questions.length*2,outputs:rows.length,read_only_format_ok:rows.filter(r=>r.format_ok).length}};
}

