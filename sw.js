// منصة المحاضر الذكية — Service Worker
// الواجهة: تُعرض فوراً من الذاكرة ثم تُحدَّث في الخلفية. المكتبات والخطوط الخارجية: تُحفظ بعد أول تحميل.
// ملفات الوسائط العامة في تخزين Supabase بأسماء فريدة (مقاطع، أصوات، صور): تُحفظ في الجهاز عند أول تحميل ولا تُنزَّل مرة ثانية،
// لتقليل استهلاك نقل البيانات من Supabase. لا يخزّن أي طلب آخر لـ Supabase (البيانات والدخول) ولا طلبات الذكاء الاصطناعي.
const CACHE = "smart-trainer-v213";
const LIBS = "smart-trainer-libs-v1";
const MEDIA = "smart-trainer-media-v1";
// اسم الملف فيه رقم وقت (10 أرقام فأكثر) = لا يتغير محتواه؛ الملفات بأسماء ثابتة تُطلب من الشبكة كالمعتاد
const MEDIA_RX = /^https:\/\/(?:[a-z0-9]+\.supabase\.co\/storage\/v1\/object\/public|pub-[a-f0-9]+\.r2\.dev)\/[^?#]*\d{10,}[^/?#]*\.(mp4|webm|mov|mp3|wav|m4a|ogg|png|jpe?g|webp|gif|svg|glb|pdf)$/i;
const MEDIA_MAX = 150e6;
async function media(req) {
  const url = req.url, c = await caches.open(MEDIA), hit = await c.match(url), range = req.headers.get("range");
  if (hit) {
    if (!range) return hit;
    const blob = await hit.blob(), n = blob.size, m = /bytes=(\d*)-(\d*)/.exec(range) || [];
    let a = m[1] === "" || m[1] == null ? null : +m[1], b = m[2] === "" || m[2] == null ? null : +m[2];
    if (a == null) { a = Math.max(0, n - (b || 0)); b = n - 1; } else if (b == null || b >= n) b = n - 1;
    if (a >= n) return new Response(null, { status: 416, headers: { "Content-Range": `bytes */${n}` } });
    return new Response(blob.slice(a, b + 1), { status: 206, headers: { "Content-Type": hit.headers.get("content-type") || blob.type || "application/octet-stream", "Content-Range": `bytes ${a}-${b}/${n}`, "Content-Length": String(b - a + 1), "Accept-Ranges": "bytes" } });
  }
  // أول تحميل: الطلب الكامل (أو من بدايته) يُنزَّل مرة واحدة ويُحفظ نسخة منه أثناء عرضه؛ أي جزء آخر يُطلب من الشبكة كالمعتاد
  if (range && !/^bytes=0-$/.test(range)) return fetch(req);
  let r; try { r = await fetch(url, { mode: "cors", credentials: "omit" }); } catch (_) { return fetch(req); }
  const len = +(r.headers.get("content-length") || 0);
  if (r.status === 200 && len > 0 && len <= MEDIA_MAX) c.put(url, r.clone()).catch(() => {});
  return r;
}
const SHELL = ["./", "./index.html", "./manifest.json", "./logo.jpg", "./icon-192.png", "./icon-512.png", "./icon-192-maskable.png", "./icon-512-maskable.png"];
const CDN = /^https:\/\/(cdn\.jsdelivr\.net|storage\.googleapis\.com\/mediapipe-models|cdnjs\.cloudflare\.com|fonts\.googleapis\.com|fonts\.gstatic\.com)\//;
self.addEventListener("install", e => { e.waitUntil(caches.open(CACHE).then(c => c.addAll(SHELL)).then(() => self.skipWaiting())); });
// المواقع على النطاق نفسه تتشارك الذاكرة: يحذف كل موقع نسخه القديمة هو فقط، حتى لا تُنزَّل وسائط الموقع الآخر من جديد
self.addEventListener("activate", e => { e.waitUntil(caches.keys().then(ks => Promise.all(ks.filter(k => k.startsWith("smart-trainer-") && k !== CACHE && k !== LIBS && k !== MEDIA).map(k => caches.delete(k)))).then(() => self.clients.claim())); });
self.addEventListener("fetch", e => {
  const req = e.request; if (req.method !== "GET") return;
  const url = new URL(req.url);
  if (MEDIA_RX.test(req.url)) { e.respondWith(media(req).catch(() => fetch(req))); return; }
  if (CDN.test(req.url)) {
    e.respondWith(caches.open(LIBS).then(c => c.match(req).then(hit => hit || fetch(req).then(r => { if (r.ok || r.type === "opaque") c.put(req, r.clone()); return r; }))));
    return;
  }
  if (url.origin !== location.origin) return;
  e.respondWith(caches.open(CACHE).then(c => c.match(req, { ignoreSearch: req.mode === "navigate" }).then(hit => {
    const net = fetch(req).then(r => { if (r.ok) c.put(req, r.clone()); return r; }).catch(() => hit || caches.match("./index.html"));
    return hit || net;
  })));
});

// تنبيهات الجوال: تذكير القاعات الذكية قبل الجلسة بساعة
self.addEventListener("push", e => {
  let d = {}; try { d = e.data ? e.data.json() : {}; } catch (_) { d = { body: e.data ? e.data.text() : "" }; }
  e.waitUntil(self.registration.showNotification(d.title || "منصة المحاضر الذكية", {
    body: d.body || "", icon: "./icon-192.png", badge: "./icon-192.png", dir: "rtl", lang: "ar",
    tag: d.tag || undefined, renotify: !!d.tag, requireInteraction: !!d.sticky, vibrate: [200, 100, 200],
    data: { url: d.url || "./" }
  }));
});
self.addEventListener("notificationclick", e => {
  e.notification.close();
  const url = new URL(e.notification.data?.url || "./", self.registration.scope).href;
  e.waitUntil(clients.matchAll({ type: "window", includeUncontrolled: true }).then(ws => {
    for (const w of ws) if (w.url.startsWith(self.registration.scope)) { return w.focus().then(c => c.navigate ? c.navigate(url) : c).catch(() => clients.openWindow(url)); }
    return clients.openWindow(url);
  }));
});
