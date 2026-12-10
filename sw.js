/* KAMPZA static asset cache: instant repeat visits, background refresh. */
const CACHE='kampza-static-v5';
const STATIC_ASSET=/\.(?:css|js|png|jpe?g|webp|svg|woff2?|webmanifest|json)$/i;

self.addEventListener('install',event=>{
  self.skipWaiting();
});
self.addEventListener('activate',event=>{
  event.waitUntil(
    caches.keys()
      .then(keys=>Promise.all(keys.filter(key=>key.startsWith('kampza-')&&key!==CACHE).map(key=>caches.delete(key))))
      .then(()=>self.clients.claim())
  );
});
self.addEventListener('push',event=>{let data={title:'KAMPZA',body:'You have a new update.',url:'/store.html'};try{data={...data,...(event.data?event.data.json():{})}}catch{}event.waitUntil(self.registration.showNotification(data.title,{body:data.body,icon:'/icon-192-1.png',badge:'/icon-192-1.png',data:{url:data.url||'/store.html'},tag:data.tag||'kampza-update'}))});
self.addEventListener('notificationclick',event=>{event.notification.close();const target=new URL(event.notification.data?.url||'/store.html',self.location.origin).href;event.waitUntil(self.clients.matchAll({type:'window',includeUncontrolled:true}).then(list=>{for(const c of list){if(c.url.startsWith(self.location.origin)){c.navigate(target);return c.focus()}}return self.clients.openWindow(target)}))});
self.addEventListener('fetch',event=>{
  const request=event.request;
  if(request.method!=='GET')return;
  const url=new URL(request.url);
  if(url.origin!==self.location.origin||!STATIC_ASSET.test(url.pathname))return;
  event.respondWith((async()=>{
    const cache=await caches.open(CACHE);
    const cached=await cache.match(request);
    const refresh=fetch(request).then(response=>{
      if(response.ok)cache.put(request,response.clone());
      return response;
    }).catch(()=>null);
    if(cached){
      event.waitUntil(refresh);
      return cached;
    }
    const fresh=await refresh;
    return fresh||Response.error();
  })());
});
