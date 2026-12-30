// Run with node Tests/ChromeHelper/behavior.cjs. No browser or network required.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");
const source = file => fs.readFileSync(path.join(__dirname, "../../Resources/ChromeHelper", file), "utf8");

function storage() {
  const data = {};
  return {
    data,
    set: async values => Object.assign(data, values),
    get: async () => ({ ...data }),
    remove: async keys => keys.forEach(key => delete data[key]),
  };
}

async function run() {
  const session = storage(), local = storage();
  let focus, install, queries = 0, lookups = 0;
  const changes = [], closed = [], tabs = [], removed = [];
  const windows = [{ id: 1, state: "normal" }, { id: 2, state: "normal" }, { id: 3, state: "minimized" }];
  const chrome = {
    runtime: { onInstalled: { addListener: fn => { install = fn; } } },
    storage: { local, session },
    windows: {
      WINDOW_ID_NONE: -1,
      onFocusChanged: { addListener: fn => { focus = fn; } },
      get: async id => { lookups++; return windows.find(w => w.id === id); },
      getAll: async options => { assert.ok(!options?.populate); return windows; },
      remove: async id => closed.push(id),
      update: async (id, change) => changes.push([id, change.state || "focus"]),
    },
    tabs: {
      getCurrent: async () => ({ id: 9, windowId: 1 }),
      query: async options => {
        queries++;
        assert.equal(options.windowId, 1);
        return [{ id: 8 }, { id: 7, lastAccessed: 25 }, { id: 9, lastAccessed: 50 }];
      },
      update: async id => tabs.push(id),
      remove: async id => removed.push(id),
    },
  };
  const worker = () => vm.runInNewContext(source("background.js"), { chrome });
  const command = hash => vm.runInNewContext(source("deckmini.js"), {
    chrome, location: { hash, pathname: "/deckmini.html" }, history: { replaceState() {} },
    performance: { timeOrigin: Date.now() }, setTimeout() {},
  });
  worker();
  await local.set({ hidden: [1], usedAt: 1 });
  await install();
  await focus(-1);
  await focus(1);
  assert.equal(lookups, 0);
  assert.deepEqual(session.data, {});
  await command("#toggle");
  assert.deepEqual(changes.splice(0), [[1, "minimized"], [2, "minimized"]]);
  assert.deepEqual(tabs, [7]);
  worker(); // Simulate worker suspension and restart without clearing the session.
  await focus(3);
  assert.equal(session.data.usedAt, 0);
  await focus(1);
  assert.ok(session.data.usedAt > 0);
  await command("#show");
  assert.deepEqual(changes.splice(0), [[2, "normal"], [1, "focus"]]);
  assert.deepEqual(session.data, {});
  await session.set({ hidden: [1], usedAt: Date.now() - 5000 });
  await command("#toggle");
  assert.deepEqual(changes.splice(0), [[1, "minimized"], [2, "minimized"]]);
  const before = queries;
  await command("#close");
  assert.deepEqual(closed, [2, 3, 1]);
  assert.equal(queries, before);
  assert.deepEqual(session.data, {});
  assert.deepEqual(local.data, { installed: true });
  await command("#unknown");
  assert.equal(removed.at(-1), 9);
  console.log("Chrome helper checks passed");
}
run().catch(error => { console.error(error); process.exitCode = 1; });
