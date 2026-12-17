// Service worker for the https page. It keeps a copy of the page shell so the
// installed app opens at once (even before the computer answers) and never
// touches API calls: only the few GET paths below are handled at all.
const CACHE='vb-shell-__PAGE_TAG__';
const SHELL=['/','/manifest.webmanifest','/icon-192.png','/icon-512.png'];
self.addEventListener('install',e=>{
 self.skipWaiting();
 e.waitUntil(caches.open(CACHE).then(c=>c.addAll(SHELL)).catch(()=>{}));
});
self.addEventListener('activate',e=>{
 e.waitUntil(caches.keys().then(keys=>Promise.all(keys.filter(k=>k!==CACHE).map(k=>caches.delete(k)))).then(()=>self.clients.claim()));
});
self.addEventListener('fetch',e=>{
 const r=e.request;
 if(r.method!=='GET')return;
 const u=new URL(r.url);
 if(u.origin!==location.origin||!SHELL.includes(u.pathname))return;
 // Network first, so an updated app is picked up; the cached copy is only a fallback.
 e.respondWith(fetch(r).then(res=>{
  if(res.ok){const copy=res.clone();caches.open(CACHE).then(c=>c.put(u.pathname,copy))}
  return res;
 }).catch(()=>caches.match(u.pathname)));
});
