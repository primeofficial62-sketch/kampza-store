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
