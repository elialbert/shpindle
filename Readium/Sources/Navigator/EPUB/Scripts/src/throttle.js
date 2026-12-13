//
//  Shpindle 0184: selection-message throttle.
//

// Calls `func` at once when it is idle, then at most once every `interval`
// ms while calls keep coming, and once more `interval` ms after the last
// call of a burst. So a selection made by a long press posts at once, a
// handle drag keeps the app at most `interval` ms behind, and the final
// state always posts. `timers` ({ set }) defaults to setTimeout; tests pass
// a fake one.
export function selectionThrottle(interval, func, timers) {
  var set =
    (timers && timers.set) ||
    function (callback, ms) {
      return setTimeout(callback, ms);
    };
  var timeout = null;
  var pending = false;
  var self;
  var args;
  function tick() {
    if (pending) {
      pending = false;
      // Scheduled first, so a throwing `func` cannot leave it stuck.
      timeout = set(tick, interval);
      func.apply(self, args);
    } else {
      timeout = null;
    }
  }
  return function () {
    self = this;
    args = arguments;
    if (timeout === null) {
      timeout = set(tick, interval);
      func.apply(self, args);
    } else {
      pending = true;
    }
  };
}
