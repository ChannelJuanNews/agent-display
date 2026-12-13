const fs = require('fs');
const vm = require('vm');
const check = require('node:assert/strict');
const html = fs.readFileSync('review/Agent-Display-Review.html','utf8');
const video=html.match(/<video id="movie" src="data:video\/mp4;base64,([^"]+)"/)[1];
check.deepEqual(Buffer.from(video,'base64'),fs.readFileSync('review/Agent-Display.mp4'));
check.equal((html.match(/<li>/g)||[]).length,25);
check.equal((html.match(/<article id=/g)||[]).length,5);
const elem=()=>({style:{},dataset:{},setAttribute(k,v){this[k]=String(v)},focus(){},scrollIntoView(){},play(){this.playing=true;return Promise.resolve()},pause(){this.playing=false;}});
const byID={};
for(const id of html.matchAll(/ id="([^"]+)"/g))byID[id[1]]=elem();
byID.movie.src='data:video/mp4;base64,'+video;
const groups={};
for(const [k] of Object.entries({round:6,view:4,pick:5})){
  groups['[data-'+k+']']=[...html.matchAll(new RegExp('data-'+k+'="([^"]+)"','g'))].map(m=>Object.assign(elem(),{dataset:{[k]:m[1]}}));
}
const document={getElementById(id){return byID[id]},querySelectorAll(key){return groups[key]}};
const script=html.match(/<script>([\s\S]+?)<\/script>/)[1];
const context=vm.createContext({document});
vm.runInContext(script,context);
const [before,split,after,movie]=groups['[data-view]'];
for(let i=0;i<=5;i++) {
 const round=groups['[data-round]'][i];
 round.onclick();
 check.equal(round['aria-pressed'],'true');
 for(const view of [before,after]) {
    view.onclick();
    const index=i===0?(view===before?0:5):i-(view===before?1:0);
    check.deepEqual(Buffer.from(byID.save.href.split(',')[1],'base64'),fs.readFileSync('review/frames/0'+index+'.png'));
 }
 split.onclick();
 check(!byID.slider.hidden && !byID.old.hidden && !byID.new.hidden);
 byID.slider.value=25;
 byID.slider.oninput();
 check.equal(byID.new.style.clipPath,'inset(0 0 0 25%)');
 if(i>0) {groups['[data-pick]'][i-1].onclick();check.equal(byID.slider.value,50);}
}
movie.onclick();check(byID.movie.playing);check(!byID.movie.hidden);
before.onclick();check(!byID.movie.playing);check(byID.movie.hidden);
console.log('PASS • 5 lists, 25 changes, 6 exact images, 12 before/after selections, 5 comparison links, slider, clip and downloads');
