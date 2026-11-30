// NAME: Dynamic Island
// AUTHOR: Dynamic Island pour Mac
// DESCRIPTION: Relie Spotify à l'app Dynamic Island (lecture aléatoire intelligente, répétition, playlists, Canvas).
// Communication locale uniquement : WebSocket vers ws://127.0.0.1:8976.

(function DynamicIslandBridge() {
  if (!window.Spicetify || !Spicetify.Player || !document.body) {
    setTimeout(DynamicIslandBridge, 500);
    return;
  }

  const PORT = 8976;
  let ws = null;
  let retry = 1000;
  let lastSent = "";

  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

  let lastError = "";
  let lastCmd = "";
  let shuffleApi = null;

  function playerState() {
    try { return Spicetify.Player.data || (Spicetify.Platform && Spicetify.Platform.PlayerAPI && Spicetify.Platform.PlayerAPI._state) || {}; }
    catch (e) { return {}; }
  }

  function contextUri() {
    const d = playerState();
    return (d.context && d.context.uri) || d.context_uri || null;
  }

  // Même logique que Spotify : smartShuffle (ou contexte « enrichi ») > shuffle on/off.
  function shuffleState() {
    const d = playerState();
    const enhanced = d.context && d.context.metadata && d.context.metadata.enhanced_context === "true";
    if (d.smartShuffle || enhanced) return "smart";
    if (d.shuffle === true) return "on";
    if (d.shuffle === false) return "off";
    try { return Spicetify.Player.getShuffle() ? "on" : "off"; } catch (e) { return null; }
  }

  // Service interne de Spotify qui gère les modes (normal / aléatoire / intelligent) d'un contexte.
  function findShuffleApi() {
    if (shuffleApi) return shuffleApi;
    const P = Spicetify.Platform || {};
    for (const k of Object.keys(P)) {
      try {
        const o = P[k];
        if (o && typeof o.getAvailableShuffleModes === "function" && typeof o.setShuffle === "function" && typeof o.getShuffle === "function") {
          shuffleApi = { name: k, api: o };
          return shuffleApi;
        }
      } catch (e) {}
    }
    return null;
  }

  let availableCache = { uri: null, modes: null };
  async function availableModes() {
    const found = findShuffleApi();
    const uri = contextUri();
    if (!found || !uri) return null;
    if (availableCache.uri === uri && availableCache.modes) return availableCache.modes;
    try {
      const modes = await found.api.getAvailableShuffleModes(uri);
      availableCache = { uri, modes };
      return modes;
    } catch (e) { lastError = "modes: " + e; return null; }
  }

  let smartAvailableValue = false;
  async function refreshSmartAvailable() {
    const modes = await availableModes();
    smartAvailableValue = !!(modes && modes.length >= 3);
  }

  function shuffleButton() {
    const roots = [
      document.querySelector('[data-testid="player-controls"]'),
      document.querySelector(".player-controls"),
      document.querySelector('[data-testid="now-playing-bar"]'),
      document.querySelector("footer"),
    ].filter(Boolean);
    for (const root of roots) {
      for (const b of root.querySelectorAll("button[aria-label]")) {
        const l = (b.getAttribute("aria-label") || "").toLowerCase();
        if (l.includes("aléatoire") || l.includes("shuffle")) return b;
      }
    }
    return document.querySelector('[data-testid="control-button-shuffle"]');
  }

  function repeatState() {
    try {
      const d = playerState();
      if (typeof d.repeat === "number") return ["off", "context", "track"][d.repeat] || "off";
      const r = Spicetify.Player.getRepeat();
      return ["off", "context", "track"][r] || "off";
    } catch (e) { return null; }
  }

  // Pochette animée (Canvas) du titre en cours.
  let canvas = { track: null, url: null };
  let canvasDbg = "";
  function findMp4(o, depth) {
    if (!o || depth > 8) return null;
    if (typeof o === "string") return /^https:\/\/.+\.mp4/.test(o) ? o : null;
    if (typeof o !== "object") return null;
    for (const k of Object.keys(o)) { const r = findMp4(o[k], depth + 1); if (r) return r; }
    return null;
  }
  async function fetchCanvas(uri) {
    const tries = [];
    // 1. Métadonnées du titre en cours (certaines versions y placent le Canvas).
    const d = playerState();
    const meta = (d.item && d.item.metadata) || {};
    const fromMeta = findMp4(meta, 0);
    if (fromMeta) return fromMeta;
    // 2. Requêtes GraphQL internes de Spotify (plusieurs variantes de paramètres).
    const G = Spicetify.GraphQL;
    if (G && G.Definitions) {
      const defs = Object.keys(G.Definitions).filter((k) => /canvas/i.test(k));
      for (const k of defs) {
        for (const vars of [{ uri }, { trackUri: uri }, { uri, trackUri: uri }]) {
          try {
            const r = await G.Request(G.Definitions[k], vars);
            const url = findMp4(r, 0);
            if (url) return url;
            tries.push(k + ":" + JSON.stringify(vars).slice(0, 20) + ":vide");
            break;
          } catch (e) { tries.push(k + ":" + ((e && (e.message || e.status)) || e)); }
        }
      }
      if (!defs.length) tries.push("aucune définition canvas");
    }
    canvasDbg = tries.join(" | ").slice(0, 400) + " meta:" + Object.keys(meta).filter((x) => /canvas/i.test(x)).join(",");
    return null;
  }
  async function refreshCanvas() {
    const d = playerState();
    const uri = (d.item && d.item.uri) || (d.track && d.track.uri) || null;
    if (!uri || canvas.track === uri) return;
    canvas = { track: uri, url: null };
    try {
      const url = await fetchCanvas(uri);
      if (canvas.track === uri) canvas.url = url;
    } catch (e) { canvasDbg = "canvas: " + e; }
  }

  // Playlists modifiables (bibliothèque).
  async function playlists() {
    const out = [];
    try {
      const R = Spicetify.Platform.RootlistAPI;
      const contents = await R.getContents({ flatten: true });
      const me = Spicetify.Platform.UserAPI ? await Spicetify.Platform.UserAPI.getUser().catch(() => null) : null;
      for (const it of (contents.items || [])) {
        if (it.type !== "playlist") continue;
        const owner = it.owner && (it.owner.username || it.owner.uri);
        const mine = it.isOwnedBySelf || it.isCollaborative || it.collaborative ||
          (me && owner && (owner === me.username || owner === "spotify:user:" + me.username)) || owner === undefined;
        if (!mine) continue;
        const img = (it.images && it.images.length) ? (it.images[it.images.length - 1].url || it.images[0].url) : null;
        out.push({ uri: it.uri, name: it.name || "Sans titre", image: img });
      }
    } catch (e) { lastError = "playlists: " + e; }
    return out.slice(0, 60);
  }

  async function addToPlaylist(playlist, track) {
    try {
      await Spicetify.Platform.PlaylistAPI.add(playlist, [track], { after: "end" });
      return true;
    } catch (e) {
      try {
        await Spicetify.CosmosAsync.post("sp://core-playlist/v1/playlist/" + playlist, { operation: "add", uris: [track], after: "end" });
        return true;
      } catch (e2) { lastError = "add: " + e2; return false; }
    }
  }

  function state() {
    const d = playerState();
    return {
      type: "state",
      version: 2,
      canvas: canvas.url,
      canvasTrack: canvas.track,
      shuffle: shuffleState(),
      repeat: repeatState(),
      smartAvailable: smartAvailableValue,
      dbg: {
        api: shuffleApi ? shuffleApi.name : null,
        shuffle: d.shuffle, smartShuffle: d.smartShuffle, repeatRaw: d.repeat,
        context: contextUri(), modes: availableCache.modes ? JSON.stringify(availableCache.modes) : null,
        button: (shuffleButton() || {}).getAttribute ? shuffleButton().getAttribute("aria-label") : null,
        error: lastError,
        lastCmd: lastCmd,
        canvas: canvasDbg,
      },
    };
  }

  function send(force) {
    if (!ws || ws.readyState !== 1) return;
    const s = JSON.stringify(state());
    if (!force && s === lastSent) return;
    lastSent = s;
    ws.send(s);
  }

  async function setShuffle(target) {
    lastError = "";
    // 1) Service interne : on avance dans le cycle des modes disponibles jusqu'au mode voulu.
    const found = findShuffleApi();
    const uri = contextUri();
    if (found && uri) {
      try {
        const modes = await availableModes();
        for (let i = 0; i < 4 && modes && modes.length && shuffleState() !== target; i++) {
          const current = await found.api.getShuffle(uri);
          const idx = modes.indexOf(current);
          const next = modes[(idx + 1) % modes.length];
          await found.api.setShuffle(uri, next);
          await sleep(700);
        }
      } catch (e) { lastError = "api: " + e; }
    } else {
      lastError = found ? "pas de contexte" : "service introuvable";
    }
    // 2) Secours : clic sur le bouton de la barre de lecture.
    for (let i = 0; i < 3 && shuffleState() !== target; i++) {
      const b = shuffleButton();
      if (!b) break;
      b.click();
      await sleep(700);
    }
    // 3) Dernier recours (aléatoire simple).
    if (target !== "smart" && shuffleState() !== target) {
      try { Spicetify.Player.setShuffle(target !== "off"); } catch (e) {}
    }
    await sleep(250);
    send(true);
  }

  async function setRepeat(target) {
    const value = { off: 0, context: 1, track: 2 }[target];
    if (value === undefined) return;
    try { Spicetify.Player.setRepeat(value); } catch (e) {}
    await sleep(300);
    send(true);
  }

  function connect() {
    try { ws = new WebSocket("ws://127.0.0.1:" + PORT); } catch (e) { schedule(); return; }
    ws.onopen = () => { retry = 1000; send(true); };
    ws.onmessage = (event) => {
      let msg;
      try { msg = JSON.parse(event.data); } catch (e) { return; }
      lastCmd = (msg.cmd || "?") + ":" + (msg.mode || "") + " @" + new Date().toLocaleTimeString();
      if (msg.cmd === "shuffle") setShuffle(msg.mode);
      else if (msg.cmd === "repeat") setRepeat(msg.mode);
      else if (msg.cmd === "get") send(true);
      else if (msg.cmd === "playlists") playlists().then((items) => ws && ws.send(JSON.stringify({ type: "playlists", items })));
      else if (msg.cmd === "addToPlaylist") addToPlaylist(msg.playlist, msg.track).then((ok) =>
        ws && ws.send(JSON.stringify({ type: "added", ok, playlist: msg.playlist, error: ok ? null : lastError })));
    };
    ws.onclose = () => { ws = null; schedule(); };
    ws.onerror = () => { try { ws.close(); } catch (e) {} };
  }

  function schedule() {
    setTimeout(connect, retry);
    retry = Math.min(retry * 2, 30000);
  }

  // Mises à jour : changement de titre / lecture + vérification légère toutes les 2 s (n'envoie que si ça change).
  try {
    Spicetify.Player.addEventListener("songchange", () => setTimeout(async () => { await refreshSmartAvailable(); await refreshCanvas(); send(false); }, 400));
    Spicetify.Player.addEventListener("onplaypause", () => send(false));
  } catch (e) {}
  setInterval(() => send(false), 2000);
  setTimeout(async () => { await refreshSmartAvailable(); await refreshCanvas(); send(true); }, 1500);

  connect();
})();
