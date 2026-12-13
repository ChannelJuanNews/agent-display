"""Build a self-contained, offline review from the six acknowledged LCD frames."""
from base64 import b64encode
from html import escape
from pathlib import Path
import json
ROOT=Path(__file__).resolve().parent
rounds=json.loads((ROOT/'rounds.json').read_text())
assert len(rounds)==5 and all(len(d['items'])==5 for d in rounds)
def embed(filename,mime):
    return 'data:'+mime+';base64,'+b64encode((ROOT/filename).read_bytes()).decode()
pictures=[embed(f'frames/{i:02d}.png','image/png') for i in range(6)]
movie=embed('Agent-Display.mp4','video/mp4')
file=ROOT/'Agent-Display-Review.html'
changes=''
for d in rounds:
    n=d['id']
    changes+=f'''<article id="review-{n}"><div class="copy">
      <div class="kicker">Round 0{n} <span>/</span> 05</div><h2>{escape(d["title"])}</h2>
      <p>{escape(d["problem"])}</p><div class="result">{escape(d["result"])}</div>
      <button class="see" data-pick="{n}">Compare round {n} <span>↑</span></button></div>
      <ol start="{(n-1)*5+1}">'''
    for i,change in enumerate(d['items']):
        changes+=f'<li><b>{(n-1)*5+1:02d}</b><span>{escape(change)}</span></li>'
    changes+='</ol></article>'
template=r'''<!doctype html>
<html lang="en"><head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Agent Display · Five design rounds</title>
<style>
:root{color-scheme:dark;--ink:#f0f5fc;--muted:#adbed0;--line:#2b3b4e;--bg:#0a1019;--a:#6eeec7;--b:#69dafa;--c:#ffa27b;--mono:ui-monospace,Menlo,monospace}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--ink);font-family:-apple-system,BlinkMacSystemFont,"Helvetica Neue",sans-serif;line-height:1.55;text-wrap:pretty}
main,footer{width:min(1360px,92vw);margin:0 auto}header{padding:36px 0 25px;display:flex;align-items:flex-end;gap:24px;justify-content:space-between}
h1,h2,p{margin:0}h1{font-size:clamp(36px,5.2vw,66px);line-height:1.05;letter-spacing:-.052em;font-weight:710;margin-top:14px}
.kicker,.index,.numbers,figcaption,.footcode{font:600 13px/1.45 var(--mono);letter-spacing:.04em}
.kicker{color:var(--a);text-transform:uppercase}.kicker span{color:#6c7f96;margin:0 4px}
.numbers{color:var(--muted);font-size:14px;text-align:right;line-height:1.95}
.numbers strong{color:var(--ink)}.blue{color:var(--b)}.orange{color:var(--c)}
#stage{scroll-margin-top:18px}button,a{color:inherit;font:inherit}button{cursor:pointer;background:none;border:0;border-radius:7px}
button:focus-visible,a:focus-visible,input:focus-visible{outline:3px solid var(--c);outline-offset:3px}
.flex{display:flex;justify-content:space-between;align-items:center;gap:10px;flex-wrap:wrap}
nav,.actions{display:flex;gap:5px;flex-wrap:wrap}
nav button,.actions button{color:var(--muted);padding:9px 14px;font-size:15px;font-weight:600}
button:hover{color:white;background:#1c2b3c}
nav button[aria-pressed=true]{background:var(--a);color:#09221d}
.actions button[aria-pressed=true]{background:#25374b;color:#f2f7ff}
figure{margin:16px 0 0}.screen{position:relative;aspect-ratio:4/1;width:100%;background:#091321;overflow:hidden;border-radius:9px;box-shadow:0 0 0 1px #34455c}
.screen img,.screen video{position:absolute;left:0;top:0;width:100%;height:100%;display:block;margin:0;object-fit:contain}
[hidden],.screen [hidden]{display:none!important}
.split{position:absolute;top:0;bottom:0;left:50%;width:2px;background:white;transform:translateX(-1px);box-shadow:0 0 9px #000}
.split:after{position:absolute;content:"↔";left:50%;top:50%;transform:translate(-50%,-50%);font-size:20px;font-weight:bold;color:#102339;background:#fff;border-radius:50%;height:38px;width:38px;line-height:36px;text-align:center;box-shadow:0 1px 10px #0007}
input[type=range]{appearance:none;position:absolute;inset:0;width:100%;height:100%;margin:0;background:none;cursor:ew-resize;opacity:0;touch-action:pan-y}
.screen:has(input:focus-visible){outline:3px solid var(--c)}
figcaption{margin:15px 0 0;display:flex;justify-content:space-between;gap:16px;color:var(--muted);letter-spacing:0;font-weight:500}
figcaption a{white-space:nowrap;color:var(--a);text-decoration:none}figcaption a:hover{text-decoration:underline}
.details{margin:27px 0 0;display:grid;grid-template-columns:auto 1fr;gap:24px;align-items:center;padding:18px 0;border-top:1px solid var(--line)}
.details h2{font-size:22px;letter-spacing:-.03em}
.details p{color:var(--muted);font-size:16px}
.details .intro{display:flex;align-items:center;gap:8px;white-space:nowrap}
.details i{width:9px;height:9px;display:inline-block;background:var(--a);border-radius:50%}
.review{display:flex;justify-content:space-between;gap:16px;margin-top:38px;align-items:baseline;padding-bottom:18px}
.review h2{font-size:36px;letter-spacing:-.045em}.review a{color:var(--muted);text-decoration:underline;text-underline-offset:4px;font-size:15px}
article{border-top:1px solid var(--line);display:grid;grid-template-columns:40% 1fr;gap:7%;padding:36px 0 42px;scroll-margin-top:18px;break-inside:avoid}
article h2{font-size:clamp(24px,3vw,32px);line-height:1.12;letter-spacing:-.03em;margin:11px 0 12px}
article p, .result{font-size:17px;color:var(--muted)}.result{margin-top:13px;color:#dce8f4}
ol{padding:0;margin:-1px 0 0;list-style:none}
li{border-top:1px solid #203043;display:grid;grid-template-columns:42px 1fr;align-items:baseline;padding:11px 0;font-size:17px}
li:first-child{padding-top:0;border:0}li b{font:500 15px var(--mono);color:var(--b)}
article:nth-of-type(even) li b{color:var(--c)}
.see{margin-top:20px;color:var(--a);background:#112b29;font-weight:600;padding:8px 14px;font-size:15px}
.see span{margin-inline-start:7px}.see:hover{background:#1b413e}
footer{border-top:1px solid var(--line);padding:24px 0 50px;color:var(--muted);display:grid;grid-template-columns:1fr 1fr;gap:40px;font-size:15px}
footer .footcode{display:block;color:var(--ink);margin-bottom:8px}
@media(max-width:860px){.numbers{text-align:left}.numbers br{display:none}header{flex-direction:column;align-items:flex-start;gap:12px;padding:25px 0 16px}
.details,article,footer{grid-template-columns:1fr;gap:16px}.details{margin-top:18px}.review{margin-top:18px}
nav button,.actions button{padding:7px 10px;font-size:14px}article{padding:26px 0}li,article p,.result{font-size:16px}figcaption{font-size:12px}.review h2{font-size:28px}}
@media print{body{color:#111;background:white}.numbers,.kicker,.result,article p,li b,footer,.footcode,.details p,.details i,footer .footcode,.numbers strong{color:#243549!important}
button,.actions,nav,.review a,figcaption a{display:none}article{padding:18px 0}li{font-size:12px;padding:7px 0}article p,.result{font-size:13px}article h2{font-size:20px}}
</style></head>
<body>
<main><header>
<div><div class="kicker"><span class="blue">Codex</span> <span>+</span> <span class="orange">Claude</span> <span>/</span> LIAN LI 8.8″</div><h1>Agent Display</h1></div>
<div class="numbers"><strong>5 design rounds</strong> &nbsp;·&nbsp; 25 changes<br> 1920 × 480 &nbsp;·&nbsp; 15 fps</div>
</header>
<section id="stage" aria-label="Compare screenshots">
<div class="flex">
<nav id="round" aria-label="Choose a design round">
<button data-round="0">Overview</button><button data-round="1">01 Layout</button><button data-round="2">02 Labels</button>
<button data-round="3">03 Motion</button><button data-round="4">04 Alerts</button><button data-round="5">05 History</button>
</nav>
<div class="actions" id="views" aria-label="Choose a comparison view">
<button data-view="before">Before</button><button data-view="split">Compare</button>
<button data-view="after" aria-pressed="true">After</button><button data-view="motion">▶ Play final</button></div></div>
<figure>
<div class="screen">
<img id="old" alt="" hidden>
<img id="new" alt="Final agent dashboard with two Codex and three Claude sessions">
<div id="divider" class="split" hidden></div>
<input id="slider" type="range" aria-label="Slide between the earlier and later designs" min="0" max="100" value="50" hidden>
<video id="movie" src="__MOVIE__" controls loop muted playsinline preload="none" hidden aria-label="Eight seconds of the final dashboard animation"></video>
</div>
<figcaption><span id="cap" aria-live="polite">Final design</span><a id="save" download="agent-display.png">Save frame ↓</a></figcaption></figure>
<div class="details"><div class="intro"><i></i><h2 id="topic">Five open sessions</h2></div>
<p id="note">The one-minute strips run from left to right. Green marks work, purple marks a shell, and gray marks idle time.</p></div></section>
<div class="review"><h2>What changed</h2><a href="#method">Capture notes ↓</a></div>
__CHANGES__
</main>
<footer id="method">
<div><span class="footcode">HOW THESE VIEWS WERE CAPTURED</span>Each screenshot comes from an image acknowledged by the USB panel. The app saved the JPEG, then rotated it to match the mounted display. The clip uses 120 consecutive acknowledged images. These captures show the pixels sent to the screen. Brightness and glare depend on the physical panel.</div>
<div><span class="footcode">HOW TO READ THE DISPLAY</span>Each column shows a local session and time spent in its current state. Session data refreshes about once a second. The command icon in the Mac menu bar opens controls for the list, history, motion and pause. During the third reload the USB connection retried once and recovered. The final recording completed with no transfer errors.</div>
</footer>
<script>
const frames=__PICTURES__,items=__ITEMS__;
const byID=id=>document.getElementById(id);
let pick=0,mode='after';
const older=byID('old'),newer=byID('new'),movie=byID('movie'),slider=byID('slider'),divider=byID('divider');
function wipe(){
 const v=slider.value;newer.style.clipPath=mode==='split'?'inset(0 0 0 '+v+'%)':'none';divider.style.left=v+'%';
}
function show(){
 const a=pick===0?0:pick-1,b=pick||5;
 older.src=frames[a];newer.src=frames[b];
 older.alt=a===0?'Initial layout':'Dashboard after round '+a;
 newer.alt='Dashboard after round '+b+', '+items[b-1].title;
 const motion=mode==='motion';
 older.hidden=!(mode==='before'||mode==='split');newer.hidden=motion||mode==='before';
 divider.hidden=slider.hidden=mode!=='split';movie.hidden=!motion;
 if(motion){movie.play().catch(()=>{});}else{movie.pause();}
 document.querySelectorAll('[data-round]').forEach(btn=>btn.setAttribute('aria-pressed',Number(btn.dataset.round)===pick));
 document.querySelectorAll('[data-view]').forEach(btn=>btn.setAttribute('aria-pressed',btn.dataset.view===mode));
 byID('cap').textContent=motion?'Recorded from the final USB stream · 8 seconds':
 mode==='split'?'Drag the divider. Left shows the earlier screen. Right shows the revision.':
 mode==='before'?older.alt:newer.alt;
 const index=mode==='before'?a:b;
 byID('save').textContent=motion?'Save clip ↓':'Save frame ↓';
 byID('save').hidden=mode==='split';
 byID('save').href=motion?movie.src:frames[index];
 byID('save').download=motion?'Agent-Display.mp4':'Agent-Display-0'+index+'.png';
 byID('topic').textContent=pick?items[pick-1].title:'Five open sessions';
 byID('note').textContent=pick?items[pick-1].result:'The one-minute strips run from left to right. Green marks work, purple marks a shell, and gray marks idle time.';
 wipe();
}
document.querySelectorAll('[data-round]').forEach(btn=>btn.onclick=()=>{pick=Number(btn.dataset.round);mode='after';show()});
document.querySelectorAll('[data-view]').forEach(btn=>btn.onclick=()=>{mode=btn.dataset.view;if(mode==='motion')pick=0;show()});
document.querySelectorAll('[data-pick]').forEach(btn=>btn.onclick=()=>{pick=Number(btn.dataset.pick);mode='split';slider.value=50;show();byID('stage').scrollIntoView();slider.focus({preventScroll:true})});
slider.oninput=wipe;show();
</script></body></html>'''
file.write_text(template.replace('__CHANGES__',changes).replace('__ITEMS__',json.dumps(rounds)).replace('__PICTURES__',json.dumps(pictures)).replace('__MOVIE__',movie))
print(file.name,file.stat().st_size,'bytes')
