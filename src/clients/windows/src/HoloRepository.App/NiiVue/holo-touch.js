// Touch in the 3D view: one finger turns it, two fingers zoom. Used for touch screens, and for hand tracking (MotionInput)
// that sends Windows touch points. It replaces NiiVue 0.69's own touch handling, which redraws for every movement,
// drops movements under a pixel (a slow turn did nothing) and zooms 10% per movement however far the fingers went.
window.holoTouch = (() => {
  const DEGREES_PER_PIXEL = 0.5;
  const SMOOTHING_MS = 45; // how quickly the view catches up with the fingers; evens out a shaky hand
  const TAP_PIXELS = 10;   // a finger is less steady than a mouse: less than this is a tap, not a turn
  const MIN_ZOOM = 0.5, MAX_ZOOM = 2; // the mouse wheel's limits in NiiVue
  const clamp = (value, min, max) => Math.min(max, Math.max(min, value));

  // view: { active(), get() → { azimuth, elevation, zoom }, set(azimuth, elevation, zoom) }, where set draws once.
  // tapped(x, y): a finger touched and left without moving.
  function attach(canvas, view, tapped) {
    let target = null;   // where the fingers have turned and zoomed the view to; null when it is at rest
    let last = null;     // the fingers as last seen: { ids, x, y, apart }
    let tap = null;      // where a touch that may still be a tap began
    let frame = 0, before = 0;

    // The first two fingers on the canvas. The point followed is the first finger's, or the middle of the two.
    const read = (touches) => {
      const [a, b] = touches;
      if (!b) return { ids: `${a.identifier}`, x: a.clientX, y: a.clientY, apart: 0 };
      return {
        ids: `${a.identifier},${b.identifier}`, x: (a.clientX + b.clientX) / 2, y: (a.clientY + b.clientY) / 2,
        apart: Math.hypot(a.clientX - b.clientX, a.clientY - b.clientY)
      };
    };

    // Moves part of the way to the target on each screen refresh, however many movements came in since the last one.
    const step = (now) => {
      frame = 0;
      if (!target) return;
      const share = 1 - Math.exp(-Math.min(now - before, 100) / SMOOTHING_MS);
      before = now;
      const at = view.get();
      const turn = target.azimuth - at.azimuth, tilt = target.elevation - at.elevation, grow = target.zoom / at.zoom;
      if (Math.abs(turn) < 0.05 && Math.abs(tilt) < 0.05 && Math.abs(grow - 1) < 0.001) {
        view.set(target.azimuth, target.elevation, target.zoom);
        target = null;
        return;
      }
      view.set(at.azimuth + turn * share, at.elevation + tilt * share, at.zoom * grow ** share);
      frame = requestAnimationFrame(step);
    };

    const move = (turn, tilt, grow) => {
      target ??= view.get();
      target.azimuth += turn;
      target.elevation += tilt;
      target.zoom = clamp(target.zoom * grow, MIN_ZOOM, MAX_ZOOM);
      if (frame) return;
      before = performance.now();
      frame = requestAnimationFrame(step);
    };

    const handle = (listener) => (event) => {
      if (!view.active()) return; // NiiVue's own handling
      event.preventDefault();
      event.stopImmediatePropagation();
      listener(event);
    };

    const start = handle((event) => {
      const touches = event.targetTouches;
      tap = touches.length === 1 ? { x: touches[0].clientX, y: touches[0].clientY } : null;
      last = read(touches);
    });

    const moved = handle((event) => {
      const now = read(event.targetTouches);
      if (tap && Math.hypot(now.x - tap.x, now.y - tap.y) <= TAP_PIXELS) return;
      if (tap) last = now; // the turn begins here, without a jump
      tap = null;
      if (last && last.ids === now.ids) {
        if (now.apart === 0) move((now.x - last.x) * DEGREES_PER_PIXEL, (now.y - last.y) * DEGREES_PER_PIXEL, 1);
        else if (last.apart > 0) move(0, 0, now.apart / last.apart);
      }
      last = now;
    });

    const end = handle((event) => {
      if (tap && event.type === 'touchend') tapped(tap.x, tap.y);
      tap = null;
      // A finger that stays down carries on from where it is.
      last = event.targetTouches.length > 0 ? read(event.targetTouches) : null;
    });

    const first = { capture: true, passive: false }; // before NiiVue's listeners, which are on the canvas too
    canvas.addEventListener('touchstart', start, first);
    canvas.addEventListener('touchmove', moved, first);
    canvas.addEventListener('touchend', end, first);
    canvas.addEventListener('touchcancel', end, first);
  }

  return { attach };
})();
