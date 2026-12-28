/* NEW YEAR'S SALE + DECOR. $off off the starlight total and $off off the ambient lighting total (speakers excluded).
   Sale and decor both switch off on their own after `end` (midnight Central).
   To remove: delete this file, newyear.css and the two tags before </head> in index, reviews and gallery. */
window.SALE=(function(){
var off=100,end='2027-01-01',name="New Year's sale",today=new Date().toLocaleDateString('en-CA',{timeZone:'America/Chicago'}),live=today<=end;
if(!live)return{off:0,live:false};
document.documentElement.classList.add('ny');
var still=matchMedia('(prefers-reduced-motion:reduce)').matches,NY=Date.parse('2027-01-01T00:00:00-06:00');

/* string of warm bulbs: one SVG repeated across any width */
function lights(){var c=['#ffd36b','#fff3cf','#c78bff'],n=6,w=88,o='<svg class="nl-s" width="'+w*n+'" height="44" viewBox="0 0 '+w*n+' 44"><path d="M0 6'+Array.from({length:n},function(_,i){return' Q'+(w*i+w/2)+' 26 '+w*(i+1)+' 6'}).join('')+'" fill="none" stroke="#6b5a36" stroke-width="2"/>';
  for(var i=0;i<n;i++){var x=w*i+w/2,k=c[i%3];o+='<g class="nb" style="--c:'+k+';animation-delay:'+(i%3)*.5+'s"><rect x="'+(x-3)+'" y="13" width="6" height="6" rx="1.5" fill="#3a3020"/><circle cx="'+x+'" cy="25" r="6.5" fill="'+k+'"/></g>'}
  o+='</svg>';return'<div class="nl" aria-hidden="true">'+o+o+o+o+o+o+'</div>'}

/* city skyline with lit windows behind the footer; fixed pattern so it never flickers between loads */
function skyline(){var o='',w='',x=0,i=0,H=[58,92,70,118,82,104,54,128,76,98,64,112];
  while(x<1440){var h=H[i%12],b=44+i*7%30;o+='<path d="M'+x+' 140v-'+h+'h'+b+'v'+h+'z"/>';if(i%4===3)o+='<path d="M'+(x+b/2-1.5)+' '+(140-h-16)+'h3v16h-3z"/>';
    for(var r=0;r*14<h-20;r++)for(var k=0;k*12<b-16;k++)if((i*5+r*r*3+k*k*7+r*k)%5<2)w+='<path d="M'+(x+8+k*12)+' '+(150-h+r*14)+'h5v6h-5z"/>';
    x+=b+3;i++}
  return'<div class="nsky" aria-hidden="true"><svg viewBox="0 0 1440 140" preserveAspectRatio="xMidYMax slice"><g fill="#07040f">'+o+'</g><g fill="#ffd36b" opacity=".75">'+w+'</g></svg></div>'}

function ready(){
  var h=document.querySelector('header'),hero=document.querySelector('.hero'),hi=document.querySelector('.hero-in'),f=document.querySelector('footer');
  if(h){var s=document.createElement('a');s.className='nstrip';s.href=hero?'#quote':'index.html#quote';s.innerHTML="<b>New Year's Sale</b><span>$"+off+' off starlights and $'+off+' off ambient lighting</span><em>Ends Jan 1</em>';h.parentNode.insertBefore(s,h);h.insertAdjacentHTML('afterend',lights())}
  if(hi){hi.insertAdjacentHTML('afterbegin','<div class="ncd" role="timer"></div>');count(hi.firstChild)}
  if(f){f.classList.add('nf');f.insertAdjacentHTML('beforebegin',skyline())}
  if(hero&&!still)fireworks(hero);
}
function count(el){(function t(){var s=Math.floor((NY-Date.now())/1000);
  if(s<=0){el.innerHTML='<b>Happy New Year</b> 2027';return}
  var p=function(n){return String(n).padStart(2,'0')},d=Math.floor(s/86400);
  el.innerHTML='<b>2027 in</b> '+(d?d+'d ':'')+p(Math.floor(s/3600)%24)+'h '+p(Math.floor(s/60)%60)+'m '+p(s%60)+'s';setTimeout(t,1000)})()}

/* fireworks: hero only, 30fps, stops when off screen or the tab is hidden */
function fireworks(hero){var c=document.createElement('canvas'),x=c.getContext('2d'),W,H,P=[],next=0,t0=0,on=true,C=['#ffd36b','#fff3cf','#c78bff','#ff8bd0'];
  c.className='nfw';c.setAttribute('aria-hidden','true');hero.appendChild(c);
  function rs(){W=c.width=hero.clientWidth;H=c.height=hero.clientHeight}rs();addEventListener('resize',rs);
  function burst(){var bx=W*(W<700?.15+Math.random()*.7:.45+Math.random()*.5),by=H*(.14+Math.random()*.26),k=C[Math.random()*4|0],n=W<700?34:52,v=W<700?2.6:3.8;
    for(var i=0;i<n;i++){var a=i/n*6.283,s=v*(.55+Math.random()*.45);P.push({x:bx,y:by,u:Math.cos(a)*s,v:Math.sin(a)*s,l:1,c:k})}}
  function f(t){if(!on)return;requestAnimationFrame(f);if(document.hidden||t-t0<32)return;t0=t;
    if(t>next){burst();next=t+1400+Math.random()*1600}
    x.clearRect(0,0,W,H);x.lineWidth=W<700?2.2:3;x.lineCap='round';
    P=P.filter(function(p){p.x+=p.u;p.y+=p.v;p.u*=.965;p.v=p.v*.965+.035;p.l-=.014;if(p.l<=0)return false;
      x.globalAlpha=Math.min(1,p.l*1.6);x.strokeStyle=p.c;x.beginPath();x.moveTo(p.x-p.u*5,p.y-p.v*5);x.lineTo(p.x,p.y);x.stroke();return true})}
  if(window.IntersectionObserver)new IntersectionObserver(function(e){var v=e[e.length-1].isIntersecting;if(v&&!on){on=true;requestAnimationFrame(f)}else on=v}).observe(hero);
  requestAnimationFrame(f)}
if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',ready);else ready();
return{off:off,name:name,end:end,live:true};
})();
