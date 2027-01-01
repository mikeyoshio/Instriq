// Permet obrir la web sense connexió després d'haver-la obert un cop.
// Mai toca Supabase: les dades del centre les desa l'app, i s'esborren en
// tancar la sessió.
//
// - L'app (mateix domini): sempre la versió de la xarxa; si no respon en 4 s o
//   no n'hi ha, l'última desada. Així mai es queda enganxada en una de vella.
// - Motor i lletres de Google i fotos de Wikimedia (no canvien mai d'adreça):
//   la còpia desada, i si no n'hi ha, la xarxa.
// ponytail: les còpies de motors antics no s'esborren (uns 7 MB per
// actualització de Flutter); pujar el número de CACHE les neteja totes.
const CACHE = 'instriq-v1';
const FIXED = ['www.gstatic.com', 'fonts.gstatic.com', 'upload.wikimedia.org'];

const match = (key) => caches.match(key, { ignoreVary: true });

function keyOf(url) {
  if (FIXED.includes(url.hostname)) return url.href;
  if (url.origin !== self.location.origin) return null;
  return url.pathname === '/' || url.pathname === '/index.html' ? '/' : url.pathname;
}

async function fetchAndSave(request, key) {
  const response = await fetch(request);
  if (response.ok && response.status !== 206) {
    const copy = response.clone();
    // Sense espai al navegador no es desa, però la resposta arriba igual.
    caches.open(CACHE).then((c) => c.put(key, copy)).catch(() => {});
  }
  return response;
}

async function networkFirst(request, key) {
  const saved = await match(key);
  const network = fetchAndSave(request, key);
  if (!saved) return network;
  const late = new Promise((resolve) => setTimeout(resolve, 4000, saved));
  return Promise.race([network.then((r) => (r.status >= 500 ? saved : r)).catch(() => saved), late]);
}

self.addEventListener('install', () => self.skipWaiting());

self.addEventListener('activate', (event) => event.waitUntil((async () => {
  for (const name of await caches.keys()) if (name.startsWith('instriq-') && name !== CACHE) await caches.delete(name);
  await self.clients.claim();
})()));

self.addEventListener('fetch', (event) => {
  const { request } = event;
  if (request.method !== 'GET' || request.headers.has('range')) return;
  const url = new URL(request.url);
  const key = keyOf(url);
  if (!key) return;
  event.respondWith(FIXED.includes(url.hostname)
    ? match(key).then((saved) => saved || fetchAndSave(request, key))
    : networkFirst(request, key));
});

// La primera visita carrega l'app abans que això s'activi: la pàgina diu què
// ha baixat i es desa ara.
self.addEventListener('message', (event) => {
  if (!Array.isArray(event.data?.save)) return;
  event.waitUntil(Promise.allSettled(['/', ...event.data.save].map(async (href) => {
    const url = new URL(href, self.location.origin);
    const key = keyOf(url);
    if (key && !(await match(key))) await fetchAndSave(url.href, key);
  })));
});
