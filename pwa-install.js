/* KAMPZA install experience — native one-tap prompt where supported, browser-specific fallback elsewhere. */
(function(){
 'use strict';
 var deferred=null, dismissed=false, installed=false;
 function standalone(){
  return (window.matchMedia&&window.matchMedia('(display-mode: standalone)').matches) ||
    window.navigator.standalone===true || document.referrer.indexOf('android-app://')===0;
 }
 function addStyles(){
  if(document.getElementById('kz-pwa-style'))return;
  var s=document.createElement('style');s.id='kz-pwa-style';
  s.textContent='#kz-pwa-banner{position:fixed;z-index:99999;top:calc(env(safe-area-inset-top,0px) + 10px);left:50%;transform:translateX(-50%);width:calc(100% - 24px);max-width:520px;display:flex;align-items:center;gap:11px;padding:11px 12px;background:#fff;color:#171719;border:1px solid #17171918;border-radius:17px;box-shadow:0 12px 36px #0002;font:500 13px/1.35 Inter,system-ui,sans-serif}#kz-pwa-banner[hidden]{display:none}#kz-pwa-banner img{width:46px;height:46px;object-fit:contain;border-radius:11px;background:#fff;flex:none}#kz-pwa-banner .kz-pwa-copy{flex:1;min-width:0}#kz-pwa-banner b{display:block;font-size:14px;margin-bottom:3px}#kz-pwa-banner small{display:block;color:#65656b;font-size:11px;line-height:1.4}#kz-pwa-install{border:0;border-radius:10px;background:#ff7628;color:#fff;font-weight:800;padding:10px 12px;white-space:nowrap;font-size:12px}#kz-pwa-close{border:0;background:transparent;color:#777;font-size:23px;line-height:1;padding:2px 4px}';
  document.head.appendChild(s);
 }
 function render(){
  if(standalone()||installed||dismissed||document.getElementById('kz-pwa-banner'))return;
  addStyles();
  var b=document.createElement('aside');b.id='kz-pwa-banner';b.setAttribute('role','region');b.setAttribute('aria-label','Install KAMPZA app');
  b.innerHTML='<img src="/icon-192-1.png" alt="KAMPZA app icon"><div class="kz-pwa-copy"><b>Get the KAMPZA app</b><small id="kz-pwa-help">Install KAMPZA for a faster, app-like experience.</small></div><button id="kz-pwa-install" type="button">Install</button><button id="kz-pwa-close" type="button" aria-label="Close install prompt">×</button>';
  document.body.appendChild(b);
  document.getElementById('kz-pwa-close').addEventListener('click',function(){dismissed=true;b.remove()});
  document.getElementById('kz-pwa-install').addEventListener('click',install);
 }
 function help(t){
  var e=document.getElementById('kz-pwa-help');
  if(e)e.textContent=t;
  var button=document.getElementById('kz-pwa-install');
  if(button)button.textContent='Got it';
 }
 async function install(){
  if(deferred){
   var p=deferred;deferred=null;
   try{
    await p.prompt();
    var choice=await p.userChoice;
    if(choice&&choice.outcome==='accepted'){
     installed=true;
     help('KAMPZA is being installed. You can open it from your home screen.');
    }else{
     help('Installation was cancelled. Tap Install again when you are ready.');
     buttonReset();
    }
   }catch(e){
    help('Your browser could not open its install prompt. Use its browser menu and choose Install app or Add to Home screen.');
   }
   return;
  }
  var ua=navigator.userAgent||'';
  var ios=/iphone|ipad|ipod/i.test(ua);
  var samsung=/samsungbrowser/i.test(ua);
  var firefox=/firefox|fxios/i.test(ua);
  var edge=/edg\//i.test(ua);
  if(ios){
   help('On iPhone or iPad, open this page in Safari, tap Share, then choose “Add to Home Screen”.');
  }else if(samsung){
   help('In Samsung Internet, open the browser menu and choose “Add page to” or “Install app”, then select Home screen.');
  }else if(firefox){
   help('In Firefox, open the browser menu and choose “Install” or “Add to Home screen” if shown.');
  }else if(edge){
   help('If the install prompt did not appear, open Edge’s menu and choose “Apps” then “Install this site as an app”.');
  }else{
   help('This browser has not offered one-tap installation. Open its menu and look for “Install app” or “Add to Home screen”.');
  }
 }
 function buttonReset(){
  var b=document.getElementById('kz-pwa-install');
  if(b)b.textContent='Install';
 }
 window.addEventListener('beforeinstallprompt',function(e){
  e.preventDefault();deferred=e;
  if(!standalone()&&!dismissed){
   var old=document.getElementById('kz-pwa-banner');if(old)old.remove();
   render();
  }
 });
 window.addEventListener('appinstalled',function(){
  installed=true;var b=document.getElementById('kz-pwa-banner');if(b)b.remove();
 });
 if('serviceWorker' in navigator && location.protocol!=='file:'){
  window.addEventListener('load',function(){
   navigator.serviceWorker.register('/sw.js',{scope:'/'}).catch(function(err){console.warn('KAMPZA offline support unavailable',err)});
  });
 }
 function boot(){if(!standalone())window.setTimeout(render,1600)}
 if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',boot);else boot();
})();