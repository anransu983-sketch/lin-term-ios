/* 下雨和烟花：画面实时生成；声音用真实录音随机拼接，加近处雨点的合成声 */
const FX=(()=>{
const R=Math.random,TAU=Math.PI*2,rnd=(a,b)=>a+(b-a)*R(),pick=a=>a[Math.floor(R()*a.length)],clamp=(v,a,b)=>Math.max(a,Math.min(b,v));
/* ================= 目录 ================= */
// n 雨丝数 v 速度 len 长 w 粗 rate 每秒近处雨点 g 雨点音量 bed 录音音量 hv 大雨层 lp/hp 录音滤波
const FORCE=[
 {n:'毛毛雨',c:46,v:210,len:5,w:.9,rate:2.4,g:1.9,bed:.42,hv:0,lp:2600},
 {n:'小雨',c:110,v:470,len:16,w:1.1,rate:6,g:.8,bed:.55,hv:0,lp:9000},
 {n:'大雨',c:240,v:780,len:30,w:1.4,rate:18,g:1,bed:1.05,hv:.3,lp:14000},
 {n:'暴雨',c:360,v:980,len:42,w:1.6,rate:30,g:1.25,bed:1.5,hv:.62,lp:16000,mist:1,storm:1},
 {n:'太阳雨',c:70,v:430,len:14,w:1.3,rate:4.5,g:1.1,bed:.5,hv:0,lp:16000,hp:1500,sun:1},
 {n:'雨夹雪',c:80,v:360,len:9,w:1.1,rate:3,g:.7,bed:.6,hv:0,lp:1500,snow:46}];
// eq 大雨层套上落点的音色：[低通, 提升频率, 提升 dB]
const PLACE=[{n:'空地',k:'ground',eq:[16000,5000,6]},{n:'玻璃窗',k:'glass',eq:[3400,1700,9]},{n:'雨伞',k:'umbrella',eq:[2600,420,12]},{n:'芭蕉叶',k:'leaf',eq:[5200,800,11]},{n:'屋檐',k:'eave',eq:[12000,2600,9]},{n:'湖面',k:'lake',eq:[8000,1250,10]},{n:'帐篷',k:'tent',eq:[1300,250,13]},{n:'车顶',k:'car',eq:[750,160,15]}];
const AIR=[{n:'只有雨',k:''},{n:'远雷',k:'far'},{n:'炸雷',k:'near'},{n:'狂风',k:'wind'},{n:'蟋蟀',k:'bug'},{n:'青蛙',k:'frog'},{n:'风铃',k:'chime'},{n:'鸟鸣',k:'bird'},{n:'篝火',k:'fire'},{n:'海浪',k:'sea'},{n:'猫头鹰',k:'owl'},{n:'狼嚎',k:'wolf'},{n:'海鸥',k:'gull'},{n:'啄木鸟',k:'pecker'},{n:'猫咪呼噜',k:'cat'},{n:'火车',k:'train'},{n:'颂钵',k:'bowl'},{n:'挂钟',k:'clock'}];
// t 能用的尾迹：0 干净 1 拖尾 2 金粉 3 闪烁。看不出区别的不列；s 默认爆炸声
const SHAPE=[
 {n:'牡丹',k:'peony',t:[0,1,2,3],s:0},{n:'菊花',k:'mum',t:[1,2,3],s:5},{n:'大丽花',k:'dahlia',t:[0,1,2],s:4},{n:'垂柳',k:'willow',t:[1,2,3],s:5},{n:'椰树',k:'palm',t:[1,2],s:0},{n:'锦冠',k:'crown',t:[1,2,3],s:2},
 {n:'圆环',k:'ring',t:[0,1,2,3],s:1},{n:'双环',k:'ring2',t:[0,1,2,3],s:4},{n:'土星',k:'saturn',t:[0,1,3],s:9},{n:'星星',k:'star',t:[0,2,3],s:7},{n:'爱心',k:'heart',t:[0,1,2,3],s:7},{n:'蝴蝶',k:'fly',t:[0,2,3],s:8},
 {n:'笑脸',k:'smile',t:[0,3],s:1},{n:'雪花',k:'flake',t:[0,2,3],s:7},{n:'五瓣花',k:'petal',t:[0,1,2,3],s:0},{n:'螺旋',k:'spiral',t:[0,1,2,3],s:8},{n:'风车',k:'wheel',t:[1,2],s:8},{n:'十字裂',k:'cross',t:[1,2],s:4},
 {n:'千轮',k:'thousand',t:[0,1,3],s:6},{n:'蜂群',k:'bees',t:[0,1,2],s:3},{n:'瀑布',k:'fall',t:[1,2,3],s:5},{n:'彗星',k:'comet',t:[1,2],s:3},{n:'扇面',k:'fan',t:[1,2,3],s:6},{n:'满天星',k:'dust',t:[2,3],s:2},
 {n:'仓鼠',k:'ham',t:[0,3],s:10},{n:'胡萝卜',k:'carrot',t:[0,2,3],s:1},{n:'爪印',k:'paw',t:[0,2,3],s:10},{n:'月亮',k:'moon',t:[0,2,3],s:9},{n:'“琳”字',k:'lin',t:[0,3],s:7},{n:'“福”字',k:'fu',t:[0,3],s:6}];
const INK=[{n:'金',h:[[44,95],[36,95]]},{n:'银',h:[[210,12],[220,20]]},{n:'红',h:[[356,90],[8,92]]},{n:'粉',h:[[330,85],[342,90]]},{n:'橙',h:[[24,95],[16,95]]},{n:'绿',h:[[135,70],[110,70]]},{n:'青',h:[[180,80],[190,85]]},{n:'蓝',h:[[215,92],[228,90]]},{n:'紫',h:[[272,80],[288,75]]},{n:'红配金',h:[[356,90],[44,95]]},{n:'蓝配粉',h:[[212,92],[330,88]]},{n:'彩虹',h:[0,40,65,130,190,225,280,325].map(h=>[h,90])}];
const TAIL=['干净','拖尾','金粉','闪烁'],SIZE=[{n:'小',r:62,c:.7},{n:'中',r:96,c:1},{n:'大',r:138,c:1.35}],BANG=['闷响','清脆','噼啪','哨音','双响','沙沙','连珠','叮铃','咻咻','远响','吱吱'];
const fires=[];SHAPE.forEach((s,a)=>s.t.forEach(t=>INK.forEach((_,c)=>fires.push([a,c,t]))));
const rains=FORCE.length*PLACE.length*AIR.length;
const rainNo=c=>c.f*PLACE.length*AIR.length+c.p*AIR.length+c.a+1,fireNo=c=>fires.findIndex(f=>f[0]===c.s&&f[1]===c.c&&f[2]===c.t)+1;
const rainName=c=>`${FORCE[c.f].n} · ${PLACE[c.p].n}${c.a?' · '+AIR[c.a].n:''}`,fireName=c=>`${INK[c.c].n} · ${SHAPE[c.s].n} · ${TAIL[c.t]}`;
const randRain=()=>({f:Math.floor(R()*FORCE.length),p:Math.floor(R()*PLACE.length),a:Math.floor(R()*AIR.length)}),randFire=()=>{const f=pick(fires);return{s:f[0],c:f[1],t:f[2]}};

/* ================= 声音 ================= */
let ac=null,out=null,wet=null,bed=null,on=true,vol=1,noise={},grains={},grainT=0,airT=0;
const buf=(sec,f,ch=1)=>{const n=Math.floor(sec*ac.sampleRate),b=ac.createBuffer(ch,n,ac.sampleRate);for(let c=0;c<ch;c++){const d=b.getChannelData(c);f(d,n,ac.sampleRate,c)}return b};
function mkNoise(){noise.white=buf(3.1,(d,n)=>{for(let i=0;i<n;i++)d[i]=R()*2-1},2);noise.pink=buf(5.3,(d,n)=>{let a=0,b=0,c=0;for(let i=0;i<n;i++){const w=R()*2-1;a=.997*a+w*.0555;b=.96*b+w*.2965;c=.57*c+w*1.05;d[i]=(a+b+c+w*.18)*.22}},2);noise.brown=buf(7.7,(d,n)=>{let l=0;for(let i=0;i<n;i++){l=(l+.02*(R()*2-1))/1.02;d[i]=l*3.4}},2);
 for(const k in noise){const b=noise[k];for(let c=0;c<2;c++){const d=b.getChannelData(c),m=2000,n=d.length;for(let i=0;i<m;i++){const u=i/m;d[i]=d[i]*u+d[n-m+i]*(1-u)}}}}
// 近处一颗雨点：阻尼共振 + 一点噪声；up 为音高上扬（水泡）
const drop=(f,dec,nz,up=0,parts=[1])=>buf(Math.min(.6,dec*7+.02),(d,n,sr)=>{let ph=parts.map(()=>R()*TAU),lp=0;for(let i=0;i<n;i++){const t=i/sr,e=Math.exp(-t/dec)*Math.min(1,t*1800);let v=0;parts.forEach((p,k)=>{ph[k]+=TAU*f*p*(1+up*t/dec)/sr;v+=Math.sin(ph[k])/(k+1)});lp+=.5*((R()*2-1)-lp);d[i]=(v*(1-nz)+lp*nz*2.2*Math.exp(-t/(dec*.45)))*e*.5}});
const GR={ground:()=>drop(rnd(900,1900),.006,.85),glass:()=>drop(rnd(2300,4600),rnd(.006,.014),.3),umbrella:()=>drop(rnd(230,420),rnd(.014,.024),.45),leaf:()=>drop(rnd(420,820),rnd(.018,.034),.55),eave:()=>drop(rnd(760,1500),rnd(.03,.05),.05,.35),lake:()=>drop(rnd(480,1250),rnd(.02,.045),.06,.6),tent:()=>drop(rnd(140,290),rnd(.018,.03),.6),car:()=>drop(rnd(120,230),rnd(.03,.05),.3,0,[1,2.3,4.1]),
 sun:()=>drop(pick([1047,1175,1319,1568,1760,2093]),rnd(.05,.09),.02,.12),ice:()=>drop(rnd(5200,8800),rnd(.003,.007),.45,0,[1,1.47])};
const LEVEL={ground:.5,glass:.55,umbrella:1.1,leaf:1.1,eave:.6,lake:.6,tent:1.3,car:1.1,sun:.32,ice:.5};
/* 录音：用到才下载，同时最多留 7 段解码后的 */
const MAN={"ground":30.0,"glass":32.0,"umbrella":26.0,"leaf":34.0,"tent":34.0,"car":10.0,"eave":36.0,"lake":28.0,"heavy":21.0,"wind":52.0,"bug":28.0,"fire":50.0,"sea":50.0,"chime":45.0,"train":28.0,"cat":38.0,"bird":50.0,"gull":42.0,"thunder":[[0.1,8.64],[8.89,11.0],[20.04,13.03],[33.22,3.813],[37.183,4.939],[42.2715,4.075]],"frog":[[0.1,1.27],[1.52,1.08],[2.75,0.82],[3.72,0.59],[4.46,0.87],[5.48,0.71],[6.34,0.6],[7.09,0.7],[7.94,0.91],[9.0,0.77],[9.92,0.63],[10.7,0.92],[11.77,0.93],[12.85,0.79],[13.79,0.74],[14.68,0.8],[15.63,0.822],[16.602,1.119],[17.8708,0.428],[18.4492,0.189]],"owl":[[0.1,1.58],[1.83,1.92]],"wolf":[[0.1,9.02],[9.27,8.8],[18.22,8.75],[27.12,8.32]],"pecker":[[0.1,0.8],[1.05,0.96],[2.16,0.8],[3.11,0.87]],"bowl":[[0.1,14.0]],"clock":[[0.1,0.22],[0.47,0.26],[0.88,0.22],[1.25,0.21],[1.61,0.25],[2.01,0.23],[2.39,0.22],[2.76,0.23],[3.14,0.22],[3.51,0.22],[3.88,0.24],[4.27,0.24],[4.66,0.24],[5.05,0.22]],"boom":[[0.1,1.265],[1.515,1.265],[2.93,1.265],[4.345,1.265],[5.76,1.265],[7.1751,1.265],[8.5901,1.265],[10.0051,1.265],[11.4201,1.265],[12.8351,1.265],[14.2501,1.265],[15.6651,1.265],[17.0801,1.265],[18.4951,1.265],[19.9101,1.265],[21.3251,1.265]],"shot":[[0.1,0.75],[1.0,0.484],[1.634,0.524],[2.308,0.184],[2.642,0.34],[3.132,0.344],[3.6261,0.294],[4.0701,0.324],[4.5441,0.344],[5.0381,0.174],[5.3621,0.34],[5.8521,0.314],[6.3161,0.184],[6.6501,0.34],[7.1401,0.314],[7.6041,0.244],[7.9982,0.274],[8.4222,0.284]],"crack":[[0.1,2.334],[2.584,0.953]],"whistle":[[0.1,0.98]],"whoosh":[[0.1,0.5],[0.75,0.5],[1.4,0.47],[2.02,0.46],[2.63,0.46],[3.24,2.583]],"sizzle":14.0};
const bufs={},busy={};let failed=false;
function need(n){const B=bufs[n];if(B){B.t=Date.now();return B.b}if(busy[n]||!ac)return null;busy[n]=1;const c=ac;
 fetch('snd/'+n+'.mp3').then(r=>{if(!r.ok)throw 0;return r.arrayBuffer()}).then(a=>new Promise((y,q)=>{const p=c.decodeAudioData(a,y,q);p&&p.catch&&p.catch(q)})).then(b=>{failed=false;delete busy[n];bufs[n]={b,t:Date.now()};
  const old=Object.keys(bufs).filter(k=>typeof MAN[k]==='number').sort((p,q)=>bufs[p].t-bufs[q].t);while(old.length>7)delete bufs[old.shift()]},()=>{failed=true;setTimeout(()=>{delete busy[n]},4000)});return null}
// 从排好的一组录音里抽一段，不连着抽同一段
const lastCut={};
function cut(n,to,t,rate=1,off=0,len){const b=need(n);if(!b)return 0;const C=MAN[n];let i;do i=Math.floor(R()*C.length);while(C.length>1&&i===lastCut[n]);lastCut[n]=i;const d=Math.min(len||99,C[i][1]-off);if(d<=0)return 0;play(b,to,t,rate,false,C[i][0]+off,d);return d/rate}
function audio(){if(ac)return ac;const A=window.AudioContext||window.webkitAudioContext;if(!A)return null;ac=new A();out=ac.createDynamicsCompressor();out.threshold.value=-26;out.ratio.value=4;out.attack.value=.004;out.release.value=.18;
 // 手机喇叭放不出低频：先提中频，再软限幅，顺便给低沉的爆炸声加谐波
 const eq=ac.createBiquadFilter();eq.type='peaking';eq.frequency.value=900;eq.Q.value=.5;eq.gain.value=5;const bo=ac.createGain();bo.gain.value=2.6;const sh=ac.createWaveShaper(),cu=new Float32Array(2049);for(let i=0;i<2049;i++)cu[i]=Math.tanh((i/1024-1)*3)/Math.tanh(3);sh.curve=cu;const pre=ac.createGain();pre.gain.value=1/3;
 const m=ac.createGain();m.gain.value=0;out.connect(eq).connect(bo).connect(pre).connect(sh).connect(m).connect(ac.destination);out.m=m;out.f=sh;const an=ac.createAnalyser();an.fftSize=1024;m.connect(an);out.an=an;wet=ac.createConvolver();wet.buffer=buf(2.6,(d,n)=>{let l=0;for(let i=0;i<n;i++){l+=.35*((R()*2-1)-l);d[i]=l*Math.pow(1-i/n,3.2)*1.2}},2);const wg=ac.createGain();wg.gain.value=.5;wet.connect(wg).connect(out);mkNoise();return ac}
const g=(v,to=out)=>{const n=ac.createGain();n.gain.value=v;n.connect(to);return n},flt=(type,f,q,to)=>{const n=ac.createBiquadFilter();n.type=type;n.frequency.value=f;n.Q.value=q;n.connect(to);return n};
const pan=(p,to)=>{if(!ac.createStereoPanner)return to;const n=ac.createStereoPanner();n.pan.value=clamp(p,-1,1);n.connect(to);return n};
const play=(b,to,t=0,rate=1,loop=false,off=0,dur)=>{const s=ac.createBufferSource();s.buffer=b;s.loop=loop;s.playbackRate.value=rate;s.connect(to);s.start(t||ac.currentTime,off,dur);return s};
const env=(to,t,pk,a,d)=>{const n=g(0,to);n.gain.setValueAtTime(0.0001,t);n.gain.linearRampToValueAtTime(pk,t+a);n.gain.exponentialRampToValueAtTime(.0001,t+a+d);return n};
function stopBed(){if(!bed)return;const b=bed;bed=null;b.g.gain.setTargetAtTime(0,ac.currentTime,.25);setTimeout(()=>{b.L.forEach(l=>(l.src||[]).forEach(s=>{try{s.stop()}catch{}}));b.src.forEach(s=>{try{s.stop()}catch{}});b.g.disconnect()},1500)}
// 一层录音：每次从随机位置取一段，首尾等响度交叉淡化，速度略有不同，所以不会循环
const UP=new Float32Array(32),DN=new Float32Array(32);for(let i=0;i<32;i++){UP[i]=Math.sin(i/31*Math.PI/2);DN[i]=Math.cos(i/31*Math.PI/2)}
const layer=(b,n,to,o={})=>b.L.push({n,to,a:7,b:14,v:.04,next:0,last:-99,...o});
function feed(L){const B=need(L.n);if(!B)return;const now=ac.currentTime;while(L.next<now+.7){const t=Math.max(now+.03,L.next),D=B.duration-.05,rate=rnd(1-L.v,1+L.v),len=Math.min(D*.7,rnd(L.a,L.b)),f=Math.min(L.f||1.6,len/3);let o=0;for(let k=0;k<6;k++){o=R()*(D-len);if(Math.abs(o-L.last)>D*.2)break}L.last=o;
  const s=ac.createBufferSource(),e=ac.createGain(),T=len/rate;s.buffer=B;s.playbackRate.value=rate;s.connect(e).connect(L.gap?pan(rnd(-.6,.6),L.to):L.to);e.gain.setValueAtTime(0,t);e.gain.setValueCurveAtTime(UP,t,f);e.gain.setValueCurveAtTime(DN,t+T-f-.01,f);s.start(t,o,len);L.src=(L.src||[]).slice(-3);L.src.push(s);L.next=t+T-(L.gap?-rnd(L.gap[0],L.gap[1]):f+.01)}}
function startBed(c){stopBed();const F=FORCE[c.f],Q=PLACE[c.p],P=Q.k,A=AIR[c.a].k,b={g:g(0),src:[],L:[],c};bed=b;b.g.gain.setTargetAtTime(1,ac.currentTime,.3);
 // 有别的声音时雨声让一点
 const rn=g(A?.72:1,b.g);
 const peak=(db,to)=>{const e=ac.createBiquadFilter();e.type='peaking';e.frequency.value=Q.eq[1];e.Q.value=.8;e.gain.value=db;e.connect(to);return e};
 const pl=flt('lowpass',Math.min(F.lp,Q.eq[0]*2.2),.4,flt('highpass',F.hp||30,.4,peak(Q.eq[2]*.5,g(F.bed*(P==='car'?.36:.42),rn))));
 // 车顶那段录音只有 10 秒，用两层不同速度叠起来
 if(P==='car'){layer(b,P,pl,{a:4,b:7,v:.1});layer(b,P,pl,{a:3,b:6,v:.16})}else layer(b,P,pl);
 if(F.hv){const v=g(F.hv*.5,rn),e=peak(Q.eq[2],v);layer(b,'heavy',flt('lowpass',Q.eq[0],.4,e),{v:.08});if(F.storm)lfo(v.gain,.08,.12,b)}
 if(F.storm)b.src.push(play(noise.brown,flt('lowpass',200,.4,g(.16,rn)),0,1,true,R()*3));
 if(F.snow)layer(b,'wind',flt('lowpass',900,.4,g(.16,rn)));
 const one=(n,v,o)=>layer(b,n,g(v,b.g),o);
 if(A==='wind')one('wind',.6);if(A==='bug')one('bug',.6);if(A==='fire')one('fire',1);if(A==='sea')one('sea',.8,{a:12,b:22,f:3});if(A==='cat')one('cat',.8,{v:.02});if(A==='train')one('train',.6);
 if(A==='chime')one('chime',.75,{a:3,b:8,f:.7,gap:[.2,3.5]});if(A==='bird')one('bird',.8,{a:3,b:7,f:.5,v:.06,gap:[.3,3]});if(A==='gull')one('gull',.85,{a:2.5,b:6,f:.5,v:.07,gap:[.5,4]});
 const N={far:'thunder',near:'thunder',frog:'frog',owl:'owl',wolf:'wolf',pecker:'pecker',bowl:'bowl',clock:'clock'}[A];if(N)need(N);b.N=N;
 for(const k of[P,'ground',F.sun?'sun':'',F.snow?'ice':''])if(k&&!grains[k])grains[k]=Array.from({length:14},GR[k]);
 grainT=ac.currentTime+.05;airT=0;b.tick=0}
function lfo(param,f,depth,b){const o=ac.createOscillator(),a=ac.createGain();o.frequency.value=f*rnd(.85,1.15);a.gain.value=depth;o.connect(a).connect(param);o.start();b.src.push(o)}
function pumpRain(){const b=bed,now=ac.currentTime,F=FORCE[b.c.f],P=PLACE[b.c.p].k,A=AIR[b.c.a].k;b.L.forEach(feed);if(grainT<now)grainT=now;
 while(grainT<now+.3){const u=R(),k=F.sun&&u<.5?'sun':F.snow&&u<.8?'ice':u<.93?P:'ground',near=R()**1.8;play(pick(grains[k]),g(LEVEL[k]*F.g*(.1+near*.5),pan(rnd(-.95,.95),near<.25?wet2():b.g)),grainT,rnd(.8,1.25));
  grainT+=-Math.log(1-R()+1e-9)/(F.snow?14:F.rate)}
 if(b.N&&bufs[b.N]){bufs[b.N].t=Date.now();if(!airT)airT=now+rnd(.4,1.2);if(now>airT-.3)airT=now+air(A,b,Math.max(now+.03,airT))}}
// 远一点的雨点带一点混响
const wet2=()=>{const b=bed;if(!b.w){b.w=g(.5,b.g);b.w.connect(g(.35,wet))}return b.w};
const tone=(to,t,f0,f1,pk,a,d,type='sine')=>{const o=ac.createOscillator();o.type=type;o.frequency.setValueAtTime(f0,t);o.frequency.exponentialRampToValueAtTime(f1,t+a+d);o.connect(env(to,t,pk,a,d));o.start(t);o.stop(t+a+d+.05)};
// 返回隔多久再来一次
function air(A,b,t){const far=R(),p=pan(rnd(-.8,.8),b.g),v=x=>g(x,p),rv=(x,w)=>{const q=v(x);q.connect(g(w,wet));return q};
 if(A==='far'){flash(.1,t);cut('thunder',flt('lowpass',rnd(260,520),.4,rv(rnd(1,1.7),.5)),t+rnd(.4,1.5),rnd(.6,.85));return rnd(6,14)}
 if(A==='near'){flash(.34,t);const s=t+rnd(.05,.35);if(R()<.7)cut('shot',flt('highpass',700,.4,v(.7)),s,rnd(.55,.8));cut('thunder',v(rnd(1.2,1.6)),s,rnd(.88,1.2));return rnd(6,13)}
 if(A==='frog'){const n=1+Math.floor(R()*4),ra=rnd(.72,1.35),q=rv(.25+.6*far,.25);let s=t;for(let i=0;i<n;i++)s+=cut('frog',q,s,ra*rnd(.96,1.04))+rnd(.08,.5);return s-t+rnd(.2,2.2)}
 if(A==='owl')return cut('owl',rv(.18+.3*far,.7),t,rnd(.86,1.14))+rnd(1.8,6);
 if(A==='wolf')return cut('wolf',flt('lowpass',1200+far*4000,.4,rv(.16+.28*far,.8)),t,rnd(.86,1.16))+rnd(1,6);
 if(A==='pecker')return cut('pecker',rv(.35+.6*far,.5),t,rnd(.82,1.25))+rnd(.5,3.6);
 if(A==='bowl'){cut('bowl',rv(rnd(.16,.3),.3),t,pick([.75,.841,1,1.122,1.335,1.5]));return rnd(5,10)}
 if(A==='clock'){cut('clock',g(rnd(.8,1),b.g),t,(b.tick^=1)?1.06:.92);return 1}
 return 5}
/* 烟花声，每一发都随机抽录音、变调、变远近 */
const slot=(z,x,wv=.3)=>{const p=pan(x*1.5-.75,out),q=g(z,p);q.connect(g(wv,wet));return q};
function lift(k,z,x,dur){if(!ready())return;const t=ac.currentTime,q=slot(z*rnd(.7,1.1),x,.2);
 if(k===3){cut('whistle',flt('highpass',500,.4,g(.75,q)),t+.02,rnd(.92,1.25));return}
 if(k===8){cut('whoosh',g(.45,q),t,rnd(.8,1.3));return}
 if(k===10){for(let i=0;i<3;i++)squeak(g(.22,q),t+i*rnd(.17,.24));return}
 cut('boom',flt('lowpass',rnd(300,700),.5,g(.4,q)),t,rnd(.9,1.5),0,.3);if(R()<.55)play(noise.white,flt('bandpass',rnd(1500,3200),1.4,env(q,t+.05,.035,.25,dur*.7)),t+.05,.8,false,R(),dur)}
function squeak(to,t){const f=rnd(1700,2700);tone(to,t,f,f*rnd(1.25,1.7),.5,.012,rnd(.05,.1),'triangle')}
function bang(k,z,x,tail=0){if(!ready())return;const t=ac.currentTime+rnd(.05,.16),q=slot(z*rnd(.75,1.1),x),
 boom=(v,s,r0,r1,lp)=>cut('boom',flt('lowpass',lp,.5,g(v,q)),s,rnd(r0,r1)),low=(v,s=t)=>tone(q,s,rnd(95,125),36,v,.004,rnd(.35,.6)),crk=(v,s,r)=>cut('crack',flt('highpass',900,.4,g(v,q)),s,r||rnd(.8,1.3),R()*.3),
 siz=(v,s,d)=>{const b=need('sizzle');if(!b)return;const e=g(0,q);e.gain.setValueAtTime(.0001,s);e.gain.linearRampToValueAtTime(v,s+.3);e.gain.exponentialRampToValueAtTime(.0001,s+d);play(b,flt('highpass',1800,.4,e),s,rnd(.8,1.25),false,R()*8,d+.1)};
 if(k===0){boom(1.1,t,.62,.95,3200);low(.6)}
 else if(k===1){cut('shot',g(.95,q),t,rnd(.75,1.25));boom(.35,t,1.1,1.6,9000)}
 else if(k===2){boom(.6,t,.9,1.2,6000);crk(.9,t+rnd(.12,.3))}
 else if(k===3){boom(.8,t,.95,1.4,7000);if(R()<.5)crk(.3,t+.2)}
 else if(k===4){boom(.9,t,.9,1.2,6000);const s=t+rnd(.2,.42);boom(1,s,.7,.95,4500);low(.5,s)}
 else if(k===5){boom(.6,t,.65,.9,1500);siz(1.1,t+.15,rnd(2,3.2))}
 else if(k===6){const n=Math.floor(rnd(8,17));let s=t+.05;boom(.4,t,.9,1.2,3000);for(let i=0;i<n;i++){cut('shot',g(rnd(.25,.7),pan(rnd(-.8,.8),q)),s,rnd(.9,1.7),0,.22);s+=rnd(.035,.17)}}
 else if(k===7){boom(.4,t,1,1.3,2500);const S=[1047,1175,1319,1568,1760,2093,2349,2637],up=R()<.5,n=Math.floor(rnd(5,10));let s=t+.12,i=Math.floor(R()*3);for(let j=0;j<n;j++){const f=S[up?(i+j)%8:7-(i+j)%8];[[1,.09,1.3],[2.76,.03,.5],[5.4,.012,.2]].forEach(m=>tone(q,s,f*m[0],f*m[0]*.999,m[1],.003,m[2]));s+=rnd(.06,.15)}}
 else if(k===8){boom(.45,t,1,1.3,4000);let s=t+.08;for(let i=0,n=Math.floor(rnd(3,7));i<n;i++){cut('whoosh',g(.75*(1-i/9),pan(i%2?.75:-.75,q)),s,rnd(1,1.7),0,.5);s+=rnd(.16,.27)}}
 else if(k===9){const e=g(z*.6,wet);const lp=flt('lowpass',420,.5,e);lp.connect(g(.7,q));cut('boom',lp,t+.1,rnd(.45,.65));cut('boom',flt('lowpass',260,.5,g(.5,q)),t+rnd(.6,1),rnd(.4,.6))}
 else{cut('shot',g(.35,q),t,rnd(1.3,1.8));for(let i=0,n=Math.floor(rnd(4,9)),s=t+.12;i<n;i++){squeak(g(rnd(.5,1.1),pan(rnd(-.7,.7),q)),s);s+=rnd(.07,.24)}}
 // 尾迹也听得到：闪烁带噼啪，金粉带沙沙
 if(tail===3&&k!==2)crk(.42,t+rnd(.35,.6));if(tail===2&&k!==5)siz(.4,t+.2,1.6)}
const ready=()=>ac&&on&&ac.state==='running'&&!asleep;

/* ================= 画面 ================= */
let cv,x,W=0,H=0,dpr=1,opt={},cfg={mode:'none',rain:{f:2,p:3,a:5},fire:{s:0,c:0,t:0},size:1,bang:-1,mix:true,auto:false},asleep=false,veil=false,last=0,acc=0;
let ps=[],shells=[],emit=[],drops=[],splash=[],beads=[],flakes=[],extra=[],flashA=0,nextShot=0,scene=null,tops=[],topT=0,sprites={},maskPts={},still=false;
const dark=()=>opt.dark();
const colr=(h,s,l,a=1)=>`hsla(${h},${s}%,${l}%,${a})`;
function sprite(h,s){const k=h+'/'+s+dark();if(sprites[k])return sprites[k];const c=document.createElement('canvas');c.width=c.height=32;const q=c.getContext('2d'),r=q.createRadialGradient(16,16,0,16,16,16);
 if(dark()){r.addColorStop(0,'#fff');r.addColorStop(.16,colr(h,s,82));r.addColorStop(.34,colr(h,s,60,.75));r.addColorStop(1,colr(h,s,50,0))}else{const l=s<30?46:h>35&&h<75?42:47;r.addColorStop(0,colr(h,s,l+14));r.addColorStop(.3,colr(h,s,l));r.addColorStop(.42,colr(h,s,l,.45));r.addColorStop(1,colr(h,s,l,0))}
 q.fillStyle=r;q.fillRect(0,0,32,32);return sprites[k]=c}
/* ---- 图案取点：返回单位圆内的点 [x,y,配色序号] ---- */
function mask(key,draw,step=3){if(maskPts[key])return maskPts[key];const c=document.createElement('canvas');c.width=c.height=96;const q=c.getContext('2d',{willReadFrequently:true});draw(q);const d=q.getImageData(0,0,96,96).data,o=[];for(let j=0;j<96;j+=step)for(let i=0;i<96;i+=step){const k=(j*96+i)*4;if(d[k+3]>110)o.push([(i-48)/46,(j-48)/46,d[k]+d[k+1]+d[k+2]<330?1:0])}return maskPts[key]=o}
const text=t=>mask('t'+t,q=>{q.font='900 88px "PingFang SC","Noto Sans SC","WenQuanYi Zen Hei",sans-serif';q.textAlign='center';q.textBaseline='middle';q.fillStyle='#fff';q.fillText(t,48,51)},3);
const poly=(P,n)=>{const o=[];let L=0;const seg=P.map((p,i)=>{const r=P[(i+1)%P.length],l=Math.hypot(r[0]-p[0],r[1]-p[1]);L+=l;return[p,r,l]});seg.forEach(([p,r,l])=>{const m=Math.max(1,Math.round(n*l/L));for(let i=0;i<m;i++)o.push([p[0]+(r[0]-p[0])*i/m,p[1]+(r[1]-p[1])*i/m,0])});return o};
const ball=n=>Array.from({length:n},()=>{const u=R()*2-1,a=R()*TAU,r=Math.sqrt(1-u*u);return[r*Math.cos(a),r*Math.sin(a),0]});
const circ=(n,rx=1,ry=1,rot=0,c=0)=>Array.from({length:n},(_,i)=>{const a=i/n*TAU,X=rx*Math.cos(a),Y=ry*Math.sin(a);return[X*Math.cos(rot)-Y*Math.sin(rot),X*Math.sin(rot)+Y*Math.cos(rot),c]});
const curve=(n,f)=>Array.from({length:n},(_,i)=>f(i/n));
const PTS={
 peony:q=>[...ball(90*q),...ball(34*q).map(p=>[p[0]*.5,p[1]*.5,1])],mum:q=>curve(Math.round(46*q),u=>[Math.cos(u*TAU),Math.sin(u*TAU),0]).concat(curve(Math.round(28*q),u=>[Math.cos(u*TAU+.07)*.62,Math.sin(u*TAU+.07)*.62,1])),
 dahlia:q=>circ(Math.round(12*q),1,1,rnd(0,1)).concat(circ(7,.5,.5,0,1)),willow:q=>ball(58*q).map(p=>[p[0]*.8,p[1]*.6-.25,0]),palm:q=>circ(8,.95,.8,rnd(0,.7)).map(p=>[p[0],p[1]-.22,0]),crown:q=>ball(105*q).map(p=>[p[0],p[1]*.85-.15,R()<.3?1:0]),
 ring:q=>circ(Math.round(46*q),1,rnd(.45,1),rnd(-.6,.6)),ring2:q=>circ(Math.round(38*q),1,.34,.6).concat(circ(Math.round(38*q),1,.34,-.6,1)),saturn:q=>ball(60*q).map(p=>[p[0]*.52,p[1]*.52,0]).concat(circ(Math.round(46*q),1.12,.26,-.35,1)),
 star:q=>poly(Array.from({length:10},(_,i)=>{const a=-Math.PI/2+i*Math.PI/5,r=i%2?.42:1;return[r*Math.cos(a),r*Math.sin(a)]}),66*q),
 heart:q=>curve(Math.round(60*q),u=>{const t=u*TAU;return[16*Math.sin(t)**3/17,-(13*Math.cos(t)-5*Math.cos(2*t)-2*Math.cos(3*t)-Math.cos(4*t))/17,0]}).concat(curve(Math.round(22*q),u=>{const t=u*TAU;return[8*Math.sin(t)**3/17,-(6.5*Math.cos(t)-2.5*Math.cos(2*t)-Math.cos(3*t))/17,1]})),
 fly:q=>curve(Math.round(96*q),u=>{const t=u*TAU*2,r=(Math.exp(Math.sin(t))-2*Math.cos(4*t)+Math.sin((2*t-Math.PI)/24)**5)/4;return[r*Math.cos(t),-r*Math.sin(t),Math.abs(r)<.45?1:0]}),
 smile:q=>circ(Math.round(44*q)).concat(circ(6,.09,.14).map(p=>[p[0]-.36,p[1]-.28,1]),circ(6,.09,.14).map(p=>[p[0]+.36,p[1]-.28,1]),curve(17,u=>{const a=.35+u*(Math.PI-.7);return[.6*Math.cos(a),.6*Math.sin(a),1]})),
 flake:q=>[0,1,2,3,4,5].flatMap(i=>{const a=i*Math.PI/3-Math.PI/2,o=[];for(let r=.12;r<=1;r+=.11)o.push([r*Math.cos(a),r*Math.sin(a),0]);for(const b of[-.6,.6])for(let r=.1;r<=.34;r+=.12)o.push([.56*Math.cos(a)+r*Math.cos(a+b),.56*Math.sin(a)+r*Math.sin(a+b),1]);return o}),
 petal:q=>curve(Math.round(84*q),u=>{const t=u*TAU,r=.35+.65*Math.abs(Math.cos(2.5*t));return[r*Math.cos(t-Math.PI/2),r*Math.sin(t-Math.PI/2),0]}).concat(circ(12,.2,.2,0,1)),
 spiral:q=>[0,1,2].flatMap(k=>curve(Math.round(27*q),u=>{const a=u*4.6+k*TAU/3,r=.1+u*.9;return[r*Math.cos(a),r*Math.sin(a),k%2]})),
 cross:q=>circ(Math.round(9*q),.72,.72,rnd(0,.6)),bees:q=>ball(44*q).map(p=>[p[0]*.6,p[1]*.6,R()<.4?1:0]),dust:q=>ball(170*q).map(p=>{const s=Math.sqrt(R());return[p[0]*s*1.1,p[1]*s*1.1,R()<.4?1:0]}),
 thousand:()=>[],wheel:()=>[],fall:()=>[],comet:()=>[],fan:()=>[],
 ham:()=>mask('ham',q=>{const el=(X,Y,a,b,c)=>{q.fillStyle=c;q.beginPath();q.ellipse(X,Y,a,b,0,0,TAU);q.fill()},cut=(X,Y,a,b)=>{q.globalCompositeOperation='destination-out';el(X,Y,a,b,'#fff');q.globalCompositeOperation='source-over'};el(24,17,12,13,'#fff');el(72,17,12,13,'#fff');el(48,38,40,29,'#fff');el(48,70,35,25,'#fff');cut(24,17,4.5,5);cut(72,17,4.5,5);cut(32,33,5.5,7);cut(64,33,5.5,7);cut(48,46,7.5,6);el(48,45,4.5,3,'#000');el(20,46,7,5,'#000');el(76,46,7,5,'#000');q.globalCompositeOperation='destination-out';q.lineWidth=4;q.lineCap='round';for(const X of[36,60]){q.beginPath();q.arc(X,67,9,.1,Math.PI-.1);q.stroke()}q.globalCompositeOperation='source-over'},3.5|0),
 carrot:()=>mask('carrot',q=>{q.rotate(.5);q.translate(18,-20);q.fillStyle='#fff';q.beginPath();q.moveTo(32,34);q.quadraticCurveTo(48,24,64,34);q.quadraticCurveTo(62,68,48,94);q.quadraticCurveTo(34,68,32,34);q.fill();q.fillStyle='#000';for(const a of[-.45,0,.45]){q.save();q.translate(48,32);q.rotate(a);q.beginPath();q.ellipse(0,-14,4.5,15,0,0,TAU);q.fill();q.restore()}}),
 paw:()=>mask('paw',q=>{q.fillStyle='#fff';q.beginPath();q.ellipse(48,64,23,19,0,0,TAU);q.fill();q.fillStyle='#000';[[18,42],[37,24],[59,24],[78,42]].forEach(p=>{q.beginPath();q.ellipse(p[0],p[1],8.5,11.5,(p[0]-48)*.012,0,TAU);q.fill()})}),
 moon:()=>mask('moon',q=>{q.fillStyle='#fff';q.beginPath();q.arc(46,48,42,0,TAU);q.fill();q.globalCompositeOperation='destination-out';q.beginPath();q.arc(66,38,37,0,TAU);q.fill();q.globalCompositeOperation='source-over';q.fillStyle='#000';q.beginPath();q.arc(72,30,6,0,TAU);q.fill()}),
 lin:()=>text('琳'),fu:()=>text('福')};
const DR=2.5; // 阻力，速度 = 半径×DR 时正好停在半径处
function star(X,Y,vx,vy,ink,ci,t,o={}){if(ps.length>1500)return;const h=ink.h[ci%ink.h.length];ps.push({x:X,y:Y,vx,vy,h:h[0],s:h[1],t,a:0,life:o.life||rnd(1.2,1.7),gr:o.gr??26,dr:o.dr??DR,z:o.z||1.5,tw:o.tw||0,sw:o.sw||0,cb:o.cb,wait:o.wait||0})}
function burst(c,X,Y,size,k){const S=SHAPE[c.s],ink=INK[c.c],Z=SIZE[size],r=Z.r*clamp(W/390,.85,1.35),q=Z.c,key=S.k,many=ink.h.length>2,t=c.t;
 const col=(p,i,n)=>many?Math.floor((Math.atan2(p[1],p[0])/TAU+.5)*7.99):p[2];
 bang(k,.5+size*.25,X/W,c.t);
 if(key==='thousand'){for(let i=0;i<13+size*3;i++){const a=R()*TAU,d=Math.sqrt(R())*r*1.05,o={life:rnd(.35,.8),z:.9,gr:10};star(X,Y,Math.cos(a)*d*DR,Math.sin(a)*d*DR,ink,i,0,{...o,cb:p=>{for(let j=0;j<11;j++){const b=j/11*TAU,w=r*.23;star(p.x,p.y,Math.cos(b)*w*3.4,Math.sin(b)*w*3.4,ink,many?i:1,t,{life:rnd(.5,.8),dr:3.4,z:1.1})}}})}return}
 if(key==='wheel'){emit.push({x:X,y:Y,t:0,d:1.7,r:0,f(e,dt){e.r+=dt*8.5;for(let j=0;j<4;j++){const a=e.r+j*TAU/4,v=r*2.5;star(e.x+Math.cos(a)*9,e.y+Math.sin(a)*9,Math.cos(a)*v,Math.sin(a)*v,ink,many?Math.floor(e.t*5)+j:j%2,t,{life:.62,z:1.25,gr:14})}}});return}
 if(key==='fall'){const w=r*1.35;emit.push({t:0,d:2.1,f(e){for(let j=0;j<4;j++){const u=R();star(X-w+u*2*w,Y+Math.sin(u*Math.PI)*-14,rnd(-6,6),rnd(10,40),ink,many?Math.floor(u*7.9):+(R()<.35),t,{life:rnd(1,1.7),gr:95,dr:.9,z:1.15})}}});return}
 if(key==='comet'){for(let i=0;i<4+size;i++){const a=-Math.PI/2+rnd(-.75,.75);star(X,Y,Math.cos(a)*r*2.9,Math.sin(a)*r*2.9,ink,i,t,{life:rnd(1.3,1.8),gr:120,dr:1.15,z:3,wait:i*.13})}return}
 if(key==='fan'){const n=Math.round(15*q);for(let l=0;l<3;l++)for(let i=0;i<n;i++){const a=-Math.PI*(.12+.76*i/(n-1)),v=r*(1.2+l*.75);star(X,Y+r*.45,Math.cos(a)*v*1.6,Math.sin(a)*v*1.6,ink,many?Math.floor(i/n*7.9):l%2,t,{life:1.15+l*.2,gr:62,dr:1.9,z:1.35,wait:l*.16})}return}
 const P=PTS[key](q),icon=['ham','carrot','paw','moon','lin','fu','smile','flake','heart','star','fly','petal'].includes(key),j=icon?0:.07;
 P.forEach((p,i)=>{const m=r*DR*(key==='ham'?1.05:1)*(1+rnd(-j,j)),o={life:icon?rnd(1.55,1.85):rnd(1.2,1.7),z:icon?1.25:1.5,gr:icon?9:26};
  if(key==='dahlia')Object.assign(o,{z:3.5,life:1.5});if(key==='willow')Object.assign(o,{life:rnd(2.1,2.9),gr:46,z:1.1});if(key==='palm')Object.assign(o,{life:1.8,gr:52,z:2.8});if(key==='crown')Object.assign(o,{life:rnd(2,2.6),gr:34,z:1.2});if(key==='mum')o.z=1.3;if(key==='dust')Object.assign(o,{z:1,life:rnd(1,2.2),tw:1});if(key==='bees')Object.assign(o,{sw:1,life:rnd(1.3,2),gr:0});
  if(key==='cross')o.life=.62,o.z=2.3,o.cb=s=>{for(let b=0;b<4;b++){const a=b*TAU/4+Math.PI/4;star(s.x,s.y,Math.cos(a)*r*1.25,Math.sin(a)*r*1.25,ink,many?i:1,t,{life:.75,z:1.5,dr:2.9})}};
  star(X,Y,p[0]*m,p[1]*m,ink,col(p,i),t,o)})}
const shotNow=()=>cfg.mix?randFire():cfg.fire;
function launch(c,X){const k=cfg.bang<0?SHAPE[c.s].s:cfg.bang,size=cfg.mix?Math.floor(R()*3):cfg.size,Y=rnd(.17,.46)*H*(opt.top&&opt.top()?.72:1),dur=.85;X=X??rnd(.2,.8)*W;shells.push({x:X+rnd(-26,26),x1:X,y0:H*.93,y:H*.93,y1:Y,t:0,d:dur,c,k,size});lift(k,.5+size*.25,X/W,dur)}
function stepFire(dt){
 const lt=!dark();x.globalCompositeOperation='destination-out';x.fillStyle=`rgba(0,0,0,${1-Math.exp(-dt*(lt?11:8.5))})`;x.fillRect(0,0,W,H);x.globalCompositeOperation=lt?'source-over':'lighter';
 nextShot-=dt;if(nextShot<=0){launch(shotNow());if(R()<.22&&cfg.mix)launch(shotNow());nextShot=rnd(1.15,2.3)}
 shells=shells.filter(s=>{s.t+=dt;const u=Math.min(1,s.t/s.d),e=1-(1-u)**2,X=s.x+(s.x1-s.x)*e;s.y=s.y0+(s.y1-s.y0)*e;const h=INK[s.c.c].h[0],im=sprite(h[0],h[1]);x.globalAlpha=.9*(1-u*.5);x.drawImage(im,X-5,s.y-5,10,10);if(u>=1){burst(s.c,s.x1,s.y1,s.size,s.k);return false}return true});
 emit=emit.filter(e=>{e.t+=dt;e.f(e,dt);return e.t<e.d});
 const born=[];ps=ps.filter(p=>{if(p.wait>0){p.wait-=dt;return true}p.a+=dt;if(p.a>=p.life){if(p.cb)born.push(p);return false}const k=Math.exp(-p.dr*dt);p.vx*=k;p.vy=p.vy*k+p.gr*dt*(1+p.dr*.35);if(p.sw){p.vx+=Math.cos(p.a*13+p.h+p.x*.1)*640*dt;p.vy+=Math.sin(p.a*11+p.y*.1)*640*dt}const ox=p.x,oy=p.y;p.x+=p.vx*dt;p.y+=p.vy*dt;
  const u=p.a/p.life;let a=u<.55?1:1-(u-.55)/.45;if(p.tw||(p.t===3&&u>.3))a*=R()<.42?1:.12;const z=p.z*(1-u*.35)*(lt?4.4:5.4),im=sprite(p.h,p.s);x.globalAlpha=a*(lt?.92:1);x.drawImage(im,p.x-z/2,p.y-z/2,z,z);
  const sp=Math.hypot(p.x-ox,p.y-oy);if(p.t===1&&sp>1.2){x.globalAlpha=a*.55;const n=Math.min(4,Math.ceil(sp/2.4));for(let i=1;i<n;i++)x.drawImage(im,ox+(p.x-ox)*i/n-z*.36,oy+(p.y-oy)*i/n-z*.36,z*.72,z*.72)}
  if(p.t===2&&u<.85&&R()<dt*17)born.push({dust:1,x:p.x,y:p.y});return true});
 born.forEach(p=>p.dust?ps.length<1500&&ps.push({x:p.x+rnd(-2,2),y:p.y+rnd(-2,2),vx:rnd(-9,9),vy:rnd(0,16),h:44,s:95,t:0,a:0,life:rnd(.35,.85),gr:34,dr:1.6,z:.72,tw:1}):p.cb(p));
 x.globalAlpha=1;x.globalCompositeOperation='source-over'}

/* ---- 雨 ---- */
const G=()=>H-(opt.foot?opt.foot():90);
const ink=a=>dark()?`rgba(190,214,245,${a})`:`rgba(52,86,128,${a})`;
// 落点的景：画在底部，低透明度线条；y(X) 给出雨点碰到的高度
const SC={
 ground:{y:()=>G()},glass:{y:()=>H+20},
 umbrella:{y:X=>{const c=W*.5,r=W*.34,d=(X-c)/r;return Math.abs(d)<1?G()-118+(1-Math.sqrt(1-d*d))*78:G()},d(q){const c=W*.5,r=W*.34,t=G()-118;q.beginPath();q.ellipse(c,t+78,r,78,0,Math.PI,TAU);for(let i=0;i<5;i++)q.arc(c+r-(i+.5)*r*.4,t+78,r*.2,0,Math.PI,true);q.fill();q.stroke();for(const k of[-.55,0,.55]){q.beginPath();q.ellipse(c,t+78,Math.abs(k)*r||.1,78,0,k<0?Math.PI:-Math.PI/2,k<0?Math.PI*1.5:0);q.stroke()}q.beginPath();q.moveTo(c,t+76);q.lineTo(c,G()-4);q.arc(c-8,G()-4,8,0,Math.PI);q.stroke()}},
 leaf:{y:X=>X<W*.62?G()-92+Math.abs(X-W*.27)*.34:G()-56+Math.abs(X-W*.85)*.42,d(q){for(const[a,b,l,r]of[[W*.0,G()-6,W*.62,-.42],[W,G()-2,W*.46,Math.PI+.32]]){q.save();q.translate(a,b);q.rotate(r);q.beginPath();q.moveTo(0,0);q.quadraticCurveTo(l*.45,-54,l,0);q.quadraticCurveTo(l*.45,54,0,0);q.fill();q.stroke();q.beginPath();q.moveTo(0,0);q.lineTo(l,0);for(let i=1;i<11;i++){const u=i/11*l,h=30*Math.sin(i/11*Math.PI);q.moveTo(u,0);q.lineTo(u+16,-h);q.moveTo(u,0);q.lineTo(u+16,h)}q.stroke();q.restore()}}},
 eave:{y:()=>G(),d(q){for(let X=0;X<W+30;X+=30){q.beginPath();q.arc(X,4,15,0,Math.PI);q.fill();q.stroke()}q.beginPath();q.moveTo(0,4);q.lineTo(W,4);q.stroke()}},
 lake:{y:X=>G()-rnd(0,96)},
 bamboo:{y:()=>G(),d(q){for(const[X,w,l]of[[10,9,.05],[34,6,-.03],[W-14,10,-.05],[W-42,6,.02],[W-60,4,-.02]]){q.save();q.translate(X,H);q.rotate(l);q.fillRect(-w/2,-H,w,H);for(let y=60;y<H;y+=74){q.beginPath();q.moveTo(-w/2-2,-y);q.lineTo(w/2+2,-y);q.stroke();if((y/74|0)%2){for(const s of[-1,1]){q.beginPath();q.moveTo(0,-y);q.quadraticCurveTo(s*16,-y-14,s*40,-y+8);q.quadraticCurveTo(s*17,-y-2,0,-y);q.fill()}}}q.restore()}}},
 tent:{y:X=>{const d=Math.abs(X-W*.5)/(W*.4);return d<1?G()-118+d*112:G()},d(q){const c=W*.5,w=W*.4,t=G()-118;q.beginPath();q.moveTo(c,t);q.lineTo(c+w,G()-6);q.lineTo(c-w,G()-6);q.closePath();q.fill();q.stroke();q.beginPath();q.moveTo(c,t);q.lineTo(c-26,G()-6);q.moveTo(c,t);q.lineTo(c+26,G()-6);q.moveTo(c+w,G()-6);q.lineTo(c+w+18,G()+4);q.moveTo(c-w,G()-6);q.lineTo(c-w-18,G()+4);q.stroke()}},
 tin:{y:X=>G()-62+(X/W)*30+Math.sin(X*.42)*3,d(q){q.beginPath();q.moveTo(0,G()-62);for(let X=0;X<=W;X+=3)q.lineTo(X,G()-62+(X/W)*30+Math.sin(X*.42)*3);q.lineTo(W,G()-4);q.lineTo(0,G()-30);q.closePath();q.fill();q.stroke();for(let X=7;X<W;X+=15){q.beginPath();q.moveTo(X,G()-59+(X/W)*30);q.lineTo(X,G()-31+(X/W)*26);q.stroke()}}},
 stone:{y:()=>G()-rnd(0,48),d(q){for(let r=0;r<3;r++){const y0=G()-52+r*18,o=r%2*34;for(let X=-34+o;X<W;X+=72){q.beginPath();q.roundRect(X,y0,67,15,5);q.fill();q.stroke()}}}},
 grass:{y:()=>G()-rnd(4,24),d(q){for(let X=-2;X<W;X+=4.6){const h=14+((X*37)%23+23)%23,b=((X*13)%11)-5;q.beginPath();q.moveTo(X,G()+3);q.quadraticCurveTo(X+b*.3,G()-h*.6,X+b,G()-h);q.stroke()}}},
 car:{y:X=>{const u=(X-W*.16)/(W*.68);return u>0&&u<1?G()-44-Math.sin(clamp((u-.12)/.72,0,1)*Math.PI)**.45*44:G()},d(q){const a=W*.16,w=W*.68,b=G()-10;q.beginPath();q.moveTo(a,b);q.lineTo(a,b-30);q.quadraticCurveTo(a+w*.1,b-38,a+w*.2,b-38);q.quadraticCurveTo(a+w*.28,b-80,a+w*.44,b-80);q.lineTo(a+w*.6,b-80);q.quadraticCurveTo(a+w*.74,b-76,a+w*.82,b-38);q.quadraticCurveTo(a+w,b-36,a+w,b-24);q.lineTo(a+w,b);q.closePath();q.fill();q.stroke();for(const k of[.22,.78]){q.beginPath();q.arc(a+w*k,b,14,0,TAU);q.fill();q.stroke()}q.beginPath();q.moveTo(a+w*.52,b-76);q.lineTo(a+w*.52,b-38);q.moveTo(a+w*.24,b-39);q.lineTo(a+w*.8,b-39);q.stroke()}}};
function mkScene(){scene=null;const s=SC[PLACE[cfg.rain.p].k];if(!s.d)return;const c=document.createElement('canvas');c.width=W*dpr;c.height=H*dpr;const q=c.getContext('2d');q.scale(dpr,dpr);q.lineWidth=1.4;q.strokeStyle=ink(.5);q.fillStyle=ink(.13);s.d(q);scene=c}
const mkDrop=(F,any)=>({x:rnd(-60,W+60),y:any?rnd(-H,H):rnd(-140,-10),v:F.v*rnd(.8,1.2),z:rnd(.55,1.15),f:null});
function resetRain(){const F=FORCE[cfg.rain.f];drops=Array.from({length:Math.round(F.c*clamp(W*H/330000,.8,1.8))},()=>mkDrop(F,1));splash=[];beads=[];extra=[];flakes=F.snow?Array.from({length:F.snow},()=>({x:R()*W,y:R()*H,r:rnd(1.2,3),p:R()*9,v:rnd(38,80)})):[];
 if(PLACE[cfg.rain.p].k==='glass')for(let i=0;i<64;i++)beads.push({x:R()*W,y:R()*H,r:rnd(1.2,4.6),v:0});
 const A=AIR[cfg.rain.a].k;if(A==='bug')for(let i=0;i<13;i++)extra.push({k:'ff',x:R()*W,y:rnd(.3,.88)*H,p:R()*9});if(A==='wind')for(let i=0;i<9;i++)extra.push({k:'lf',x:R()*W,y:R()*H,p:R()*9,v:rnd(150,270)});mkScene()}
function flash(a,at){const d=Math.max(0,(at-(ac?ac.currentTime:0))*1000);if(!still)setTimeout(()=>{if(cfg.mode==='rain')flashA=a},d)}
function bird(){if(extra.length<4)extra.push({k:'bd',x:-20,y:rnd(.08,.3)*H,v:rnd(70,120),p:0})}
let quiet=0;
function stepRain(dt,now){const F=FORCE[cfg.rain.f],pk=PLACE[cfg.rain.p].k,A=AIR[cfg.rain.a].k,S=SC[pk],lt=!dark(),wind=A==='wind'?.34+.12*Math.sin(now*.7):A==='near'?.13:.05;x.clearRect(0,0,W,H);
 if(F.sun){const q=x.createRadialGradient(W*.92,-20,0,W*.92,-20,W*1.2);q.addColorStop(0,'rgba(255,205,96,.42)');q.addColorStop(1,'rgba(255,205,96,0)');x.fillStyle=q;x.fillRect(0,0,W,H);x.fillStyle='rgba(255,214,120,.09)';for(let i=0;i<4;i++){const a=.35+i*.3+Math.sin(now*.2+i)*.04;x.beginPath();x.moveTo(W*.92,-20);x.lineTo(W*.92-Math.cos(a)*1400,Math.sin(a)*1400-20);x.lineTo(W*.92-Math.cos(a+.1)*1400,Math.sin(a+.1)*1400-20);x.fill()}
  x.lineWidth=5;['255,99,99','255,190,80','120,205,120','100,160,255','180,120,240'].forEach((c,i)=>{x.strokeStyle=`rgba(${c},.13)`;x.beginPath();x.arc(W*.2,H*.62,W*.78-i*5,Math.PI,TAU);x.stroke()})}
 if(F.mist){x.fillStyle=ink(.05+.02*Math.sin(now*2));x.fillRect(0,0,W,H)}
 if(A==='fire'){const f=.2+.05*Math.sin(now*9)+.04*Math.sin(now*23),q=x.createRadialGradient(W*.5,H,0,W*.5,H,W*.95);q.addColorStop(0,`rgba(255,130,40,${f})`);q.addColorStop(1,'rgba(255,130,40,0)');x.fillStyle=q;x.fillRect(0,0,W,H);if(R()<dt*7)extra.push({k:'em',x:W*rnd(.3,.7),y:G(),p:R()*9,a:0,v:rnd(40,90)})}
 if(A==='sea'){for(let i=0;i<3;i++){x.fillStyle=ink(.07+i*.03);x.beginPath();x.moveTo(0,H);const b=G()-34+i*17-10*Math.sin(now*.7);for(let X=0;X<=W;X+=8)x.lineTo(X,b+Math.sin(X*.022+now*(1+i*.35)+i*2)*7);x.lineTo(W,H);x.fill()}}
 if(scene)x.drawImage(scene,0,0,W,H);
 if(pk==='lake'){x.fillStyle=ink(.07);x.fillRect(0,G()-100,W,H)}
 x.lineCap='round';const wet=pk==='glass'?.5:1,base=F.sun?(lt?'rgba(176,122,20,':'rgba(255,226,160,'):null;
 for(const layer of[0,1]){x.strokeStyle=base?base+(layer?.62:.35)+')':ink((layer?.5:.26)*wet);x.lineWidth=F.w*(layer?1:.65);x.beginPath();
  drops.forEach((d,i)=>{if((i%3===0)!==!!layer)return;d.y+=d.v*dt*(layer?1:.78);d.x-=d.v*dt*wind;if(d.f===null){d.f=S.y(clamp(d.x-(H*.8-d.y)*wind,0,W));if(tops.length&&R()<.4){const t=pick(tops);if(t.y>40&&t.y<G())d.card=t}}
   const L=F.len*d.z*(layer?1:.7);x.moveTo(d.x,d.y);x.lineTo(d.x+L*wind,d.y-L);
   let hit=d.f;if(d.card&&d.x>d.card.l&&d.x<d.card.r&&d.y>=d.card.y&&d.y-d.v*dt*1.3<=d.card.y)hit=d.card.y;
   if(d.y>=hit||d.y>H+30){if(layer||R()<.35)if(splash.length<150&&d.y<H+20&&pk!=='glass')splash.push({x:d.x,y:hit,a:0,k:hit===d.f?pk:'ground',z:d.z*(F.len/26+.5)});Object.assign(d,mkDrop(F))}});x.stroke()}
 // 溅起来的样子随落点不同
 splash=splash.filter(s=>{s.a+=dt;const life=s.k==='lake'?1:.32,u=s.a/life;if(u>=1)return false;if(s.k==='lake'){x.strokeStyle=ink(.5*(1-u));x.lineWidth=1.1;for(const m of[1,.55]){x.beginPath();x.ellipse(s.x,s.y,(4+24*u)*m,(1.4+7*u)*m,0,0,TAU);x.stroke()}return true}
  x.fillStyle=F.sun?'rgba(220,160,50,'+.6*(1-u)+')':ink(.6*(1-u));const n=s.k==='tin'||s.k==='car'||s.k==='stone'?5:s.k==='grass'||s.k==='leaf'?2:3,h=(s.k==='tin'||s.k==='car'?17:s.k==='grass'?5:10)*s.z;for(let i=0;i<n;i++){const d=(i-(n-1)/2)*7*s.z;x.beginPath();x.arc(s.x+d*u*1.6,s.y-Math.sin(u*Math.PI)*h*(1-Math.abs(d)*.03),1.15,0,TAU);x.fill()}return true});
 if(pk==='eave'){if(R()<dt*(3+F.rate*.35))extra.push({k:'dr',x:Math.round(R()*W/30)*30,y:19,v:0});}
 if(pk==='glass'){if(beads.length<150&&R()<dt*(8+F.rate))beads.push({x:R()*W,y:R()*H*.95,r:rnd(1,4),v:0});beads=beads.filter(b=>{b.r+=dt*rnd(0,.25);if(b.r>4.8&&!b.v)b.v=rnd(30,90);if(b.v){b.y+=b.v*dt;b.x+=Math.sin(b.y*.09)*14*dt;b.r-=dt*.7;x.strokeStyle=ink(.16);x.lineWidth=b.r*1.1;x.beginPath();x.moveTo(b.x,b.y);x.lineTo(b.x,b.y-26);x.stroke();if(b.r<2)return false}x.fillStyle=ink(.2);x.beginPath();x.ellipse(b.x,b.y,b.r,b.r*1.15,0,0,TAU);x.fill();x.strokeStyle=ink(.42);x.lineWidth=.8;x.stroke();x.fillStyle='rgba(255,255,255,.85)';x.beginPath();x.arc(b.x-b.r*.32,b.y-b.r*.38,Math.max(.5,b.r*.24),0,TAU);x.fill();return b.y<H+20})}
 flakes.forEach(f=>{f.y+=f.v*dt;f.x+=(Math.sin(now*1.2+f.p)*16-wind*70)*dt;if(f.y>G()){f.y=-6;f.x=R()*(W+40)}x.fillStyle=lt?'rgba(255,255,255,.98)':'rgba(245,250,255,.9)';x.beginPath();x.arc(f.x,f.y,f.r,0,TAU);x.fill();if(lt){x.strokeStyle=ink(.42);x.lineWidth=.8;x.stroke()}});
 extra=extra.filter(e=>{if(e.k==='ff'){e.x+=Math.sin(now*.6+e.p)*13*dt;e.y+=Math.cos(now*.5+e.p*2)*10*dt;x.globalAlpha=.25+.75*Math.max(0,Math.sin(now*1.7+e.p));const s=sprite(72,95);x.drawImage(s,e.x-9,e.y-9,18,18);x.globalAlpha=1;return true}
  if(e.k==='lf'){e.x-=e.v*dt;e.y+=Math.sin(now*2+e.p)*46*dt+22*dt;if(e.x<-12||e.y>H){e.x=W+12;e.y=R()*H*.8}x.save();x.translate(e.x,e.y);x.rotate(now*3+e.p);x.fillStyle=lt?'rgba(96,136,60,.72)':'rgba(160,205,120,.75)';x.beginPath();x.ellipse(0,0,6.4,2.6,0,0,TAU);x.fill();x.restore();return true}
  if(e.k==='dr'){e.v+=900*dt;e.y+=e.v*dt;x.fillStyle=ink(.72);x.beginPath();x.ellipse(e.x,e.y,1.9,3.5,0,0,TAU);x.fill();if(e.y>G()){splash.push({x:e.x,y:G(),a:0,k:'stone',z:1.3});return false}return true}
  if(e.k==='em'){e.a+=dt;e.y-=e.v*dt;e.x+=Math.sin(now*4+e.p)*14*dt;x.globalAlpha=Math.max(0,1-e.a/1.8);x.drawImage(sprite(24,95),e.x-4,e.y-4,8,8);x.globalAlpha=1;return e.a<1.8}
  if(e.k==='bd'){e.x+=e.v*dt;const w=Math.sin(now*11+e.y)*5;x.strokeStyle=ink(.62);x.lineWidth=1.8;x.beginPath();x.moveTo(e.x-9,e.y-w);x.quadraticCurveTo(e.x-3,e.y-3,e.x,e.y);x.quadraticCurveTo(e.x+3,e.y-3,e.x+9,e.y-w);x.stroke();return e.x<W+20}
  return false});
 // 没声音时也要有闪电和飞鸟
 if(!ready()){quiet-=dt;if(quiet<=0){quiet=rnd(5,11);if(A==='far')flashA=.1;if(A==='near')flashA=.34;if(A==='bird')bird()}}
 if(flashA>.004){x.fillStyle=dark()?`rgba(205,220,255,${flashA})`:`rgba(255,255,255,${flashA*1.7})`;x.fillRect(0,0,W,H);if(A==='near'&&flashA>.2&&!lt){x.strokeStyle=`rgba(255,255,255,${flashA*2})`;x.lineWidth=2;x.beginPath();let X=W*.72,Y=0;x.moveTo(X,Y);while(Y<H*.4){X+=Math.sin(Y*7.3+last)*17;Y+=26;x.lineTo(X,Y)}x.stroke()}flashA*=Math.exp(-dt*5)}}

/* ================= 主循环 ================= */
let autoT=0,onauto=null;
function size(){const w=cv.clientWidth,h=cv.clientHeight;if(!w)return false;const r=Math.min(2,devicePixelRatio||1);if(w!==W||h!==H||r!==dpr||cv.width!==Math.round(w*r)){W=w;H=h;dpr=r;cv.width=Math.round(w*r);cv.height=Math.round(h*r);if(cfg.mode==='rain')resetRain()}x.setTransform(dpr,0,0,dpr,0,0);return true}
const active=()=>cfg.mode!=='none'&&!asleep;
let raf=0;
function frame(ms){raf=0;if(!active())return;raf=requestAnimationFrame(frame);const now=ms/1000;let dt=now-last;if(dt<1/50)return;last=now;dt=Math.min(dt,.05);if(veil||still||!size())return;
 if(ms>topT){topT=ms+400;tops=opt.tops?opt.tops():[]}
 cfg.mode==='rain'?stepRain(dt,now):stepFire(dt)}
function wake(){if(active()&&!raf&&!veil&&!still){last=performance.now()/1000;raf=requestAnimationFrame(frame)}}
setInterval(()=>{if(cfg.auto&&cfg.mode==='rain'&&!asleep&&Date.now()>autoT){autoT=Date.now()+25000;cfg.rain=randRain();apply();onauto&&onauto()}if(!ac)return;if(cfg.mode==='rain'&&ready()&&bed)pumpRain()},110);
// iPhone 静音模式会关掉网页合成的声音；放一段循环的无声音频，系统就把整页当成媒体播放
let force=true,tag=null,tagErr='',tries=0;
function wav(){const n=8000,b=new Uint8Array(44+n*2),d=new DataView(b.buffer),w=(o,t)=>[...t].forEach((c,i)=>b[o+i]=c.charCodeAt(0));w(0,'RIFF');d.setUint32(4,36+n*2,true);w(8,'WAVEfmt ');d.setUint32(16,16,true);d.setUint16(20,1,true);d.setUint16(22,1,true);d.setUint32(24,8000,true);d.setUint32(28,16000,true);d.setUint16(32,2,true);d.setUint16(34,16,true);w(36,'data');d.setUint32(40,n*2,true);let t='';for(const c of b)t+=String.fromCharCode(c);return'data:audio/wav;base64,'+btoa(t)}
function media(){const go=force&&on&&!asleep&&cfg.mode!=='none';try{if(navigator.audioSession)navigator.audioSession.type=go?'playback':'ambient'}catch{}
 if(!go){tag&&tag.pause();return}
 if(!tag){tag=document.createElement('audio');tag.loop=true;tag.preload='auto';tag.setAttribute('playsinline','');tag.setAttribute('x-webkit-airplay','deny');tag.src=wav()}
 if(tag.paused){const p=tag.play();p&&p.then(()=>{tagErr=''},e=>{if(e.name!=='AbortError')tagErr=e.name})}}
function status(){if(!on)return'off';if(!ac)return'tap';if(ac.state!=='running')return'wait';if(failed)return'fail';if(Object.keys(busy).length)return'load';const a=new Float32Array(1024);out.an.getFloatTimeDomainData(a);let p=0;for(const v of a)p=Math.max(p,Math.abs(v));return p>.002?'play':'idle'}
function beep(){if(!audio())return;const t=ac.currentTime+.05;[660,880,1100].forEach((f,i)=>{const o=ac.createOscillator();o.type='triangle';o.frequency.value=f;o.connect(env(out,t+i*.22,.5,.01,.3));o.start(t+i*.22);o.stop(t+i*.22+.4)})}
function level(){if(ac)out.m.gain.setTargetAtTime(on&&!asleep?vol:0,ac.currentTime,.12)}
function sound(){media();if(!on||cfg.mode==='none'){if(ac){stopBed();level()}return}if(!audio())return;if(cfg.mode==='fire')for(const n of['boom','shot','crack','whistle','whoosh','sizzle'])need(n);if(ac.state!=='running')ac.resume&&ac.resume().catch(()=>{});level();if(cfg.mode==='rain'){const c=cfg.rain;if(!bed||bed.c.f!==c.f||bed.c.p!==c.p||bed.c.a!==c.a)startBed({...c})}else stopBed()}
function apply(){if(cv){x&&x.clearRect(0,0,W,H);ps=[];shells=[];emit=[];sprites={};flashA=0;if(cfg.mode==='rain'&&W)resetRain();if(cfg.mode==='fire')nextShot=.15}if(ac||audioOK)sound();wake()}
let audioOK=false;
return{FORCE,PLACE,AIR,SHAPE,INK,TAIL,SIZE,BANG,rains,fires:fires.length,rainNo,fireNo,rainName,fireName,randRain,randFire,cfg,
 init(c,o){cv=c;x=c.getContext('2d');opt=o;still=o.still;onauto=o.onauto;addEventListener('resize',()=>{W=0});document.addEventListener('visibilitychange',()=>{asleep=document.hidden;level();media();if(ac)asleep?ac.suspend():ac.resume();wake()});
  const un=()=>{audioOK=true;if(ac&&ac.state!=='running'&&++tries>2){try{ac.close()}catch{}ac=null;bed=null;for(const k in grains)delete grains[k];tries=0}else if(ac&&ac.state==='running')tries=0;if(on&&cfg.mode!=='none')sound()};for(const e of['touchend','click','keydown'])addEventListener(e,un,{passive:true})},
 set(p){Object.assign(cfg,p);if(cfg.auto)autoT=Date.now()+25000;apply()},sound(v,l){on=v;if(l!=null)vol=l;if(ac||audioOK)sound();else level()},theme(){sprites={};if(cfg.mode==='rain'&&W)mkScene()},
 status,beep,start(){audioOK=true;sound()},poke(){if(ac&&on&&!asleep&&cfg.mode!=='none'&&ac.state!=='running')ac.resume().catch(()=>{});media()},redraw(){W=0},force(v){force=v;media()},get err(){return tagErr},
 hide(v){veil=v;if(v){x.clearRect(0,0,W,H);ps=[];shells=[];emit=[]}else wake()},
 // 检查用
 _:{get bufs(){return Object.keys(bufs)},get busy(){return Object.keys(busy)},bang,get ps(){return ps},get n(){return drops.length},burst:(c,s=1)=>{size();burst(c,W/2,H*.35,s,0)},step(m,dt){size();m==='rain'?stepRain(dt,performance.now()/1000):stepFire(dt)},get out(){return out&&out.f},get tag(){return tag},get ac(){return ac},get state(){return ac?ac.state:'none'}}}
})();
