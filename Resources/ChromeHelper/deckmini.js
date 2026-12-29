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
  const windows = await chrome.windows.getAll({ populate: true });
  const home = windows.find((w) => w.id === me.windowId);
  const others = home.tabs.filter((t) => t.id !== me.id);
  const { hidden = [], usedAt = 0 } = await chrome.storage.local.get(["hidden", "usedAt"]);

  // Opening this page makes Chrome restore one window by itself, so its state says nothing.
  // They count as minimized unless a window was used well before this page opened.
  const minimized = hidden.some((id) => windows.some((w) => w.id === id)) && !(usedAt && usedAt < performance.timeOrigin - 1500);
  const change = (id, to) => chrome.windows.update(id, to).catch(() => {});

  if (command === "close") {
    await chrome.storage.local.set({ hidden: [] });
    await Promise.all(windows.filter((w) => w.id !== home.id).map((w) => chrome.windows.remove(w.id).catch(() => {})));
    // Still here after a moment: a page asked to stay open, so only this tab goes.
    setTimeout(() => chrome.tabs.remove(me.id), 1500);
    await chrome.windows.remove(home.id).catch(() => {});
    return;
  }
  if (others.length) {
    // Put back the tab that was in front before this page opened.
    others.sort((a, b) => (b.lastAccessed ?? 0) - (a.lastAccessed ?? 0));
    await chrome.tabs.update(others[0].id, { active: true });
  } else if (windows.length === 1 && command !== "toggle") {
    await chrome.tabs.update(me.id, { url: "chrome://newtab/" }); // the profile had no window
    return;
  }

  if (command === "toggle" && !minimized) {
    const visible = windows.filter((w) => w.state !== "minimized" && (w.id !== home.id || others.length)).map((w) => w.id);
    await chrome.storage.local.set({ hidden: visible, usedAt: 0 });
    await Promise.all(visible.map((id) => change(id, { state: "minimized" })));
    await chrome.storage.local.set({ usedAt: 0 });
  } else {
    if (minimized) await Promise.all(hidden.filter((id) => id !== home.id).map((id) => change(id, { state: "normal" })));
    await chrome.storage.local.set({ hidden: [] });
    if (others.length) await change(home.id, { focused: true });
  }
  await chrome.tabs.remove(me.id);
})();
