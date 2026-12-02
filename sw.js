// Service worker de Vende Fácil: permite instalar la app y abrirla aunque falle la conexión.
// Estrategia "primero la red": siempre intenta traer la versión nueva; si no hay internet, usa la guardada.
const CACHE = 'vende-facil-v72';
const ARCHIVOS = ['./', './index.html', './manifest.json', './iconos/icono-192.png', './iconos/icono-512.png'];

self.addEventListener('install', e => {
  e.waitUntil(caches.open(CACHE).then(c => c.addAll(ARCHIVOS)).then(() => self.skipWaiting()));
});

self.addEventListener('activate', e => {
  e.waitUntil(caches.keys().then(nombres => Promise.all(nombres.filter(n => n !== CACHE).map(n => caches.delete(n))))
    .then(() => self.clients.claim()));
});

self.addEventListener('fetch', e => {
  const url = new URL(e.request.url);
  // Solo guardamos los archivos propios (no el mapa ni los datos de OpenStreetMap)
  if (e.request.method !== 'GET' || url.origin !== location.origin) return;
  e.respondWith(
    fetch(e.request)
      .then(r => { const copia = r.clone(); caches.open(CACHE).then(c => c.put(e.request, copia)); return r; })
      .catch(() => caches.match(e.request).then(r => r || caches.match('./index.html')))
  );
});
