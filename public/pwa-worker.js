const cachePrefix = "p621-offline-";
const cacheName = cachePrefix + "v1";
const offlinePage = "/pwa-offline.html";

self.addEventListener("install", event => {
  event.waitUntil((async () => {
    const cache = await caches.open(cacheName);
    await cache.add(new Request(offlinePage, { cache: "reload", credentials: "omit" }));
    await self.skipWaiting();
  })());
});

self.addEventListener("activate", event => {
  event.waitUntil((async () => {
    const names = await caches.keys();
    await Promise.all(names.filter(name => name.startsWith(cachePrefix) && name !== cacheName)
      .map(name => caches.delete(name)));
    await self.clients.claim();
  })());
});

self.addEventListener("fetch", event => {
  const request = event.request;
  if (request.method !== "GET" || request.mode !== "navigate" ||
      new URL(request.url).origin !== self.location.origin) return;

  // Account pages, media, and APIs keep their regular network and authorization behavior.
  event.respondWith(fetch(request).catch(async () => {
    const cache = await caches.open(cacheName);
    const page = await cache.match(offlinePage);
    if (!page) return Response.error();

    return new Response(page.body, { status: 503, headers: page.headers });
  }));
});
