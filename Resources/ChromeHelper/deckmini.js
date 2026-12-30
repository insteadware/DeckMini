// DeckMini opens this page in one profile; the windows API only sees that profile's windows.
//   #toggle  minimize the windows, or bring them back
//   #show    bring them back if DeckMini minimized them
//   #close   close this profile's windows; the browser and other profiles stay open
// Anything else is ignored. Websites can't open this page, because it isn't listed as web accessible,
// and the manifest's content security policy blocks all network access.
const command = location.hash.slice(1);
// If the browser ever reopens this tab (e.g. Reopen Closed Window), it must not run again.
history.replaceState(null, "", location.pathname);

(async () => {
  const me = await chrome.tabs.getCurrent();
  if (!["toggle", "show", "close"].includes(command)) return chrome.tabs.remove(me.id);
  const windows = await chrome.windows.getAll();
  const home = windows.find((w) => w.id === me.windowId);
  if (!home) return chrome.tabs.remove(me.id);

  if (command === "close") {
    await chrome.storage.session.remove(["hidden", "usedAt"]);
    await Promise.all(windows.filter((w) => w.id !== home.id).map((w) => chrome.windows.remove(w.id).catch(() => {})));
    // Still here after a moment: a page asked to stay open, so only this tab goes.
    setTimeout(() => chrome.tabs.remove(me.id), 1500);
    await chrome.windows.remove(home.id).catch(() => {});
    return;
  }

  // Only our window needs its previous tab restored. Do not load other windows' tabs.
  const [tabs, { hidden = [], usedAt = 0 }] = await Promise.all([
    chrome.tabs.query({ windowId: home.id }),
    chrome.storage.session.get(["hidden", "usedAt"]),
  ]);
  let previous;
  for (const tab of tabs) {
    if (tab.id === me.id) continue;
    if (!previous || (tab.lastAccessed ?? 0) > (previous.lastAccessed ?? 0)) previous = tab;
  }
  if (previous) {
    await chrome.tabs.update(previous.id, { active: true }).catch(() => {});
  } else if (windows.length === 1 && command !== "toggle") {
    await chrome.tabs.update(me.id, { url: "chrome://newtab/" });
    return;
  }

  // Chrome restores one window when opening this page. Ignore recent focus
  // events from that automatic restore when deciding which direction to toggle.
  const hiddenIDs = new Set(hidden);
  const minimized = windows.some((w) => hiddenIDs.has(w.id)) && !(usedAt && usedAt < performance.timeOrigin - 1500);
  const change = (id, to) => chrome.windows.update(id, to).catch(() => {});

  if (command === "toggle" && !minimized) {
    const visible = windows.filter((w) => w.state !== "minimized" && (w.id !== home.id || previous)).map((w) => w.id);
    await chrome.storage.session.set({ hidden: visible, usedAt: 0 });
    await Promise.all(visible.map((id) => change(id, { state: "minimized" })));
    await chrome.storage.session.set({ usedAt: 0 });
  } else {
    if (minimized) await Promise.all(hidden.filter((id) => id !== home.id).map((id) => change(id, { state: "normal" })));
    await chrome.storage.session.remove(["hidden", "usedAt"]);
    if (previous) await change(home.id, { focused: true });
  }
  await chrome.tabs.remove(me.id);
})();
