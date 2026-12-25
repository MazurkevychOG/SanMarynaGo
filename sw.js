/* SanMarynaGO — service worker
 *
 *  • index.html (the program) is served from the saved copy and is replaced ONLY when the page asks for it
 *    (the «Update Software» button sends {type:'refresh-app'}). Opening the site never changes the program.
 *  • data (data/…), photos and other files of the site: the network first (fresh), the saved copy when there is no internet.
 *  • map tiles and CDN files (Leaflet…): the saved copy first, refreshed in the background.
 *  • the check «is there a new version?» (index.html?_=…) always goes to the network, it is never cached.
 */
const APP_CACHE = 'smg-app-v4';        // index.html (the program)
const DATA_CACHE = 'smg-data-v2';      // data, photos, other files of the site
const TILE_CACHE = 'smg-tiles-v2';     // map tiles (images of other sites)
const CDN_CACHE = 'smg-cdn-v2';        // scripts / styles of other sites
const AUDIO_SHELL_CACHE = 'smg-audio-shell-v2'; // offline audio-listening page; refreshed shell
const PHOTO_CACHE = 'smg-photos-v1';       // card photos and thumbnails, separate from map tiles
const PHOTO_LIMIT = 3000;
const TILE_LIMIT = 3000;
const INDEX_URL = new URL('index.html', self.registration.scope).href;

async function fetchWithTimeout(request, ms = 2500) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), ms);
    try { return await fetch(request, { signal: controller.signal }); }
    finally { clearTimeout(timer); }
}

self.addEventListener('install', event => {
    event.waitUntil((async () => {
        const c = await caches.open(APP_CACHE);
        // Always seed a new app cache from a uniquely versioned network request.
        // This prevents an older cached index.html from surviving a code update.
        try {
            const fresh = await fetchWithTimeout(new Request(INDEX_URL + '?sw_install=' + Date.now(), { cache: 'no-store' }));
            if (fresh && fresh.ok) await c.put(INDEX_URL, fresh);
        } catch (e) { }
        if (!(await c.match(INDEX_URL))) {
            try {
                const fallback = await fetchWithTimeout(new Request(INDEX_URL, { cache: 'reload' }));
                if (fallback && fallback.ok) await c.put(INDEX_URL, fallback);
            } catch (e) { }
        }
        await self.skipWaiting();
    })());
});

self.addEventListener('activate', event => {
    event.waitUntil((async () => {
        const keep = [APP_CACHE, DATA_CACHE, TILE_CACHE, CDN_CACHE, AUDIO_SHELL_CACHE, PHOTO_CACHE];
        for (const k of await caches.keys()) if (k.startsWith('smg-') && !keep.includes(k)) await caches.delete(k);
        await self.clients.claim();
    })());
});

self.addEventListener('message', event => {
    const d = event.data || {}, port = event.ports && event.ports[0];
    if (d.type === 'cache-images') {
        const urls = [...new Set((Array.isArray(d.urls) ? d.urls : []).filter(u => {
            try {
                const x = new URL(u);
                return (x.protocol === 'https:' || x.protocol === 'http:') && !/\.(mp4|mov|webm)(?:$|\?)/i.test(x.href);
            } catch (e) { return false; }
        }))].slice(0, TILE_LIMIT);
        event.waitUntil((async () => {
            // Card thumbnails have their own cache so they cannot evict map tiles.
            // Keep concurrency low: photo preloading must not compete with images currently on screen.
            const cache = await caches.open(PHOTO_CACHE);
            for (let i = 0; i < urls.length; i += 3) {
                await Promise.all(urls.slice(i, i + 3).map(async url => {
                    try {
                        if (await cache.match(url)) return;
                        const response = await fetch(url, { mode: 'no-cors', cache: 'no-store' });
                        if (response && (response.ok || response.type === 'opaque')) await cache.put(url, response);
                    } catch (e) { console.warn('Photo thumbnail precache failed:', url, e); }
                }));
            }
            await trim(PHOTO_CACHE, PHOTO_LIMIT);
        })());
        return;
    }
    if (d.type === 'ping') { if (port) port.postMessage({ pong: true, version: 1 }); return; }
    if (d.type === 'refresh-app') {                         // «Update Software»: download the new index.html and keep it
        event.waitUntil((async () => {
            let ok = false;
            try {
                const r = await fetch(new Request(INDEX_URL + '?_=' + Date.now(), { cache: 'reload' }));
                if (r.ok) { const c = await caches.open(APP_CACHE); await c.put(INDEX_URL, r); ok = true; }
            } catch (e) { }
            if (port) port.postMessage({ ok });
        })());
    }
});

async function trim(cacheName, limit) {
    const c = await caches.open(cacheName), keys = await c.keys();
    for (let i = 0; i < keys.length - limit; i++) await c.delete(keys[i]);
}

async function audioListenShell(request) {
    const cache = await caches.open(AUDIO_SHELL_CACHE);
    const stableUrl = new URL('audio-listen.html', self.registration.scope).href;
    try {
        const freshUrl = stableUrl + '?_smg_audio=' + Date.now();
        const response = await fetchWithTimeout(new Request(freshUrl, { cache: 'no-store' }), 3000);
        if (response && response.ok) await cache.put(stableUrl, response.clone());
        return response;
    } catch (e) {
        const saved = await cache.match(stableUrl);
        if (saved) return saved;
        return new Response('Audio guide page is not available offline yet. Open it once while online.', { status: 503, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
    }
}

async function appShell(request) {
    const c = await caches.open(APP_CACHE);
    // Online: always ask the server for the newest app version, using a unique URL to bypass browser/CDN cache.
    // Save the fresh response under the stable URL so it is available offline.
    try {
        const freshUrl = INDEX_URL + '?_=' + Date.now();
        const r = await fetchWithTimeout(new Request(freshUrl, { cache: 'no-store' }));
        if (r && r.ok) {
            await c.put(INDEX_URL, r.clone());
            return r;
        }
    } catch (e) { /* offline: use the saved app shell below */ }
    const hit = await c.match(INDEX_URL, { ignoreSearch: true });
    if (hit) return hit;
    return new Response('Offline', { status: 503, headers: { 'Content-Type': 'text/plain' } });
}

async function networkFirst(request) {
    const c = await caches.open(DATA_CACHE);
    try {
        const r = await fetch(request, { cache: 'no-cache' });
        if (r && r.ok && r.status === 200) c.put(request, r.clone());
        return r;
    } catch (e) {
        const hit = await c.match(request, { ignoreSearch: false });
        if (hit) return hit;
        throw e;
    }
}

async function staleWhileRevalidate(request, cacheName, limit) {
    const c = await caches.open(cacheName);
    const hit = await c.match(request);
    const net = fetchWithTimeout(request, request.destination === 'image' ? 20000 : 5000).then(r => {
        // Never replace a usable cached image with an HTTP error page from a weak/unstable connection.
        if (r && (r.ok || r.type === 'opaque')) {
            c.put(request, r.clone());
            if (limit) trim(cacheName, limit);
            return r;
        }
        return null;
    }).catch(() => null);
    return hit || (await net) || new Response('', { status: 504 });
}

self.addEventListener('fetch', event => {
    const req = event.request;
    if (req.method !== 'GET' || req.headers.has('range')) return;
    const url = new URL(req.url);
    // Browser extensions may issue chrome-extension:// requests; Cache API accepts only HTTP(S).
    if (url.protocol !== 'http:' && url.protocol !== 'https:') return;
    if (url.origin === self.location.origin) {
        if (url.pathname.endsWith('/sw.js')) return;
        // The listener page has its own offline shell; admin pages remain network-only.
        if (url.pathname.endsWith('/audio-listen.html')) { event.respondWith(audioListenShell(req)); return; }
        if (url.pathname.endsWith('/admin.html') || url.pathname.endsWith('/audio-guide.html')) return;
        const isIndex = url.pathname.endsWith('/') || url.pathname.endsWith('/index.html');
        if (isIndex) {
            if (url.searchParams.has('_')) return;          // «is there a new version?» → straight to the network
            event.respondWith(appShell(req));
            return;
        }
        // Same-origin catalog photos (data/...) are also pre-cached in TILE_CACHE.
        // Check that cache first so they remain visible without internet.
        if (req.destination === 'image') {
            event.respondWith((async () => {
                const photos = await caches.open(PHOTO_CACHE);
                const savedPhoto = await photos.match(req);
                if (savedPhoto) return savedPhoto;
                return staleWhileRevalidate(req, TILE_CACHE, TILE_LIMIT);
            })());
            return;
        }
        event.respondWith(networkFirst(req));
        return;
    }
    if (req.destination === 'image') {
        event.respondWith((async () => {
            const photos = await caches.open(PHOTO_CACHE);
            const savedPhoto = await photos.match(req);
            if (savedPhoto) return savedPhoto;
            return staleWhileRevalidate(req, TILE_CACHE, TILE_LIMIT);
        })());
        return;
    }
    if (req.destination === 'script' || req.destination === 'style' || req.destination === 'font') { event.respondWith(staleWhileRevalidate(req, CDN_CACHE, 200)); return; }
});
