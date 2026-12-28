// Zooming and moving the map with two fingers. Mind Elixir's own pinch doesn't move the map, measures from where the first
// finger came down instead of where it is by the time the second one joins, so the zoom jumps, and takes no notice of the
// finger that stays down afterwards. So it only gets to see one finger: from the second one until the last one is gone,
// the map follows the fingers here. What counts as a tap is decided here as well.
(function () {
    const attached = new WeakSet();

    window.installMindMapPinchPan = function (mind) {
        const container = mind && mind.container;
        if (!container || attached.has(container)) return;
        attached.add(container);

        const fingers = new Map();
        let isFollowing = false;
        // Where the fingers were, and since one of them came or went: the zoom then, and the one they ask for now.
        let last = null, scaleBefore = 1, wanted = 1;
        // Whether the pointer that came down last has only tapped so far, and when it was gone.
        let start = null, isTap = true, endedAt = 0;

        function begin() {
            last = measure();
            scaleBefore = wanted = mind.scaleVal;
        }

        /// The middle of the first two fingers and how far apart they are. One finger is its own middle.
        function measure() {
            const places = Array.from(fingers.values());
            const a = places[0], b = places[1] || a;
            return { x: (a.x + b.x) / 2, y: (a.y + b.y) / 2, spread: Math.hypot(a.x - b.x, a.y - b.y) };
        }

        /// What was under the fingers stays under them, up to the smallest and the largest zoom. What they ask for beyond
        /// those still counts: the fingers are heard one after the other, so two that move side by side seem to part and
        /// come together all the time, and with only one of the two refused the map would shrink.
        function follow() {
            const now = measure();
            if (now.spread && last.spread) {
                wanted *= now.spread / last.spread;
                const scale = Math.min(Math.max(mind.scaleMax, scaleBefore), Math.max(Math.min(mind.scaleMin, scaleBefore), wanted));
                if (scale !== mind.scaleVal) mind.scale(scale, { x: last.x, y: last.y });
            }
            mind.move(now.x - last.x, now.y - last.y);
            last = now;
        }

        /// Mind Elixir gives up whatever a finger has begun: moving the map, dragging a node, half of a double tap.
        function calmLibrary() { container.dispatchEvent(new Event('blur')); }

        function down(e) {
            if (e.isPrimary) { start = { id: e.pointerId, x: e.clientX, y: e.clientY }; isTap = true; }
            if (e.pointerType !== 'touch') return;
            // The first finger on the screen: one whose end never got here is gone.
            if (e.isPrimary) { fingers.clear(); isFollowing = false; }
            fingers.set(e.pointerId, { x: e.clientX, y: e.clientY });
            if (fingers.size > 1 && !isFollowing) {
                isFollowing = true;
                isTap = false;
                calmLibrary();
            }
            if (!isFollowing) return;
            e.stopPropagation();
            begin();
        }

        function move(e) {
            if (start && start.id === e.pointerId && Math.hypot(e.clientX - start.x, e.clientY - start.y) > 10) isTap = false;
            if (!fingers.has(e.pointerId)) return;
            fingers.set(e.pointerId, { x: e.clientX, y: e.clientY });
            if (!isFollowing) return;
            e.stopPropagation();
            follow();
        }

        // The end of a finger goes on to the library, as the handles of an arrow wait for it.
        function up(e) {
            if (start && start.id === e.pointerId) start = null;
            endedAt = e.timeStamp;
            if (fingers.delete(e.pointerId) && isFollowing && fingers.size) begin();
        }
        function afterUp() {
            if (!isFollowing) return;
            calmLibrary();
            isFollowing = fingers.size > 0;
        }

        // Before the library's listeners, which are on the same element, and after them.
        container.addEventListener('pointerdown', down, true);
        container.addEventListener('pointermove', move, true);
        ['pointerup', 'pointercancel'].forEach(function (type) {
            container.addEventListener(type, up, true);
            container.addEventListener(type, afterUp);
        });
        // iOS makes a tap of a finger that moved, too, at the place where it came down. That one isn't meant for the node or
        // the link there. Mind Elixir ignores a tap whose finger moved at all, which every finger does a little.
        container.parentElement.addEventListener('click', function (e) {
            mind.panHelper.clear();
            if (isTap || e.timeStamp - endedAt > 500) return;
            [mind.helper1, mind.helper2].forEach(function (handle) { if (handle) handle.clear(); });
            e.preventDefault();
            e.stopPropagation();
        }, true);
    };
})();

// Trilium desktop stores node photos as relative API URLs
// (`api/attachments/{id}/image/…` or `api/images/{noteId}/…`). Mind maps load
// from file://, so those never hit the server. Rewrite to trinote-img:// for
// WKWebView; data:/blob: (Trinote uploads) and existing trinote-img:// stay.
// MindElixir's imageProxy only changes <img src>, not node JSON, so save still
// writes the canonical Trilium URL.
window.trinoteMindMapImageProxy = function (url) {
    if (!url || typeof url !== 'string') return url;
    var trimmed = url.trim();
    if (!trimmed) return url;
    var head = trimmed.slice(0, 12).toLowerCase();
    if (head.indexOf('data:') === 0 || head.indexOf('blob:') === 0) return url;
    if (trimmed.toLowerCase().indexOf('trinote-img:') === 0) return url;
    var match = trimmed.match(/api\/(attachments|images)\/([A-Za-z0-9_-]+)\//i);
    if (!match) return url;
    return 'trinote-img://' + match[1].toLowerCase() + '/' + match[2];
};
