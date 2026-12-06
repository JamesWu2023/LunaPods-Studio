(() => {
  "use strict";

  const copy = {
    capture:"Capture", takes:"Library", workspace:"Workspace", shoot:"Shoot",
    notConnected:"Not connected", connected:"iPhone connected", pairPhone:"Pair iPhone",
    portableStation:"Camera station", title:"Camera station",
    subtitle:"Control Luna Ultra from your paired iPhone.",
    localSession:"LOCAL SESSION", viewfinder:"Viewfinder", waitingForPhone:"Waiting for iPhone",
    phoneFrame:"iPhone frame", readyWhenYouAre:"No camera preview",
    pairToStart:"Pair your iPhone to see the camera view here.", latestFrame:"LATEST FRAME",
    previewNote:"Preview refreshes about once per second", cameraState:"CAMERA STATE",
    unknown:"Unknown", moveState:"CAMERA MOVE", notTaught:"No positions saved",
    waitingToSync:"Waiting to sync", repeatableMove:"REPEATABLE MOVE", movement:"Camera move",
    moveInstruction:"Aim the camera, then save the start and end positions.",
    startPoint:"Start point", endPoint:"End point", markStart:"Mark start", markEnd:"Mark end",
    duration:"Duration", seconds:"seconds", replayMove:"Replay move", connectToEnable:"Connect to enable controls",
    captureControl:"CAPTURE CONTROL", recording:"Recording", recordDescription:"The camera confirms each start and stop.",
    startRecording:"Start recording", stopRecording:"Stop recording", ackOnly:"Status follows camera confirmation",
    onDeviceCollection:"IMPORTED FROM IPHONE", savedFrames:"Library", noSavedFrames:"No media yet",
    refresh:"Refresh", takesExplain:"Save a frame from the iPhone to review or download it here.",
    localOnly:"Connected directly to your iPhone.", pairing:"PAIRING",
    pairTitle:"Connect your iPhone",
    pairHint:"On iPhone, open Library → More (•••) → Connect a computer. Keep LunaPods open and enter the pairing code.",
    eightDigitCode:"8-digit pairing code", cancel:"Cancel", connect:"Connect",
    codeRequired:"Enter the 8-digit code shown in LunaPods.",
    badCode:"That code could not connect. Check the code and try again.",
    cameraOffline:"Camera offline", cameraReady:"Camera ready", cameraLive:"Live view active",
    snapshotStale:"Preview temporarily unavailable", previewUnavailable:"Waiting for a fresh frame",
    pointNotSet:"Not set", pointSet:"Set", durationSeconds:s=>s+" s",
    moveReturning:"Returning to start", moveReplaying:"Replaying move",
    moveComplete:"Move complete", moveFailed:"Move stopped", stopMove:"Stop move",
    stopped:"Stopped", recordingNow:"Recording", recordingIdle:"Ready",
    recordingBusy:"Camera busy", starting:"Starting…", stopping:"Stopping…",
    takeCount:n=>n===1?"1 item":n+" items",
    savedAt:s=>s, download:"Download", preview:"Preview", favorite:"Saved",
    noFrames:"Import media or keep a frame in LunaPods to see it here.",
    certificateCheck:"Before entering the code, inspect this page’s certificate and compare its SHA-256 fingerprint with the one shown in LunaPods. Continue only if they match.",
    allItems:"All items", allTypes:"All types", photos:"Photos", videos:"Videos",
    favorites:"Favorites", untagged:"Untagged", selectVisible:"Select visible",
    deselectVisible:"Deselect visible", downloadSelected:"Download selected", sentToBrowser:"Sent to browser",
    noFilteredFrames:"No media matches these filters.", videoThumbnail:"Video thumbnail",
    pairingNeeded:"Pair with the code on your iPhone to connect this station.",
    stateOffline:"iPhone not connected", connectMessage:"Waiting for iPhone station",
    cameraNotLive:"Camera view is offline", cameraUnconfirmed:"Camera state unconfirmed",
    running:"Move in progress", noMove:"Set both positions to enable replay",
    replayReady:"Move ready to replay", startHint:"Aim the camera and mark the start of the move.",
    endHint:"A is saved. Set the camera where the move should end.",
    markBlocked:"Live view is required to mark a position.",
    actionFailed:"Could not complete the action. The phone may have disconnected.",
    networkFailed:"Could not reach the iPhone. Check that both devices are on the same network.",
    lastUpdated:s=>"Updated "+s, waiting:"Waiting for iPhone",
    durationLabel:"Move duration in seconds", cameraConfirmed:"Camera confirmed",
    recordingUncertain:"State not confirmed", controls:"CAMERA CONTROLS",
  };

  const $ = (id) => document.getElementById(id);
  const state = {
    code: "",
    paired: false,
    connected: false,
    camera: null,
    requestBusy: false,
    polling: false,
    imageURL: null,
    lastStateAt: 0,
    snapshotBusy: false,
    downloadInFlight: false,
    sessionStartedAt: Date.now(),
    alive: true,
    selected: new Set(),
    thumbnails: new Map(),
    thumbnailJobs: [],
    thumbnailActive: 0,
    thumbnailObserver: null,
    allItems: [],
    libraryRevision: null,
    filter:{search:"",album:"all",kind:"all",favorites:false,untagged:false},
  };
  const words = (key, ...args) => {
    const value = copy[key] ?? key;
    return typeof value === "function" ? value(...args) : value;
  };

  function applyLabels() {
    document.documentElement.lang = "en";
    document.querySelectorAll("[data-copy]").forEach(el => {
      el.textContent = words(el.dataset.copy);
    });
    $("pair-open").setAttribute("aria-label", words("pairPhone"));
    $("pair-code").setAttribute("aria-label", words("eightDigitCode"));
    $("duration-minus").setAttribute("aria-label", "Decrease move duration");
    $("duration-plus").setAttribute("aria-label", "Increase move duration");
    $("move-duration").setAttribute("aria-label", words("durationLabel"));
    $("pair-dialog").querySelector(".icon-button").setAttribute("aria-label", "Close dialog");
    $("pair-dialog").querySelector(".icon-button").textContent = "×";
    $("move-duration").value = state.camera?.duration ?? $("move-duration").value;
    $("duration-value").textContent = words("durationSeconds", $("move-duration").value);
    $("record-tag").textContent = recordingLabel(state.camera?.recording ?? "unknown");
    $("record-label").textContent = recordingLabel(state.camera?.recording ?? "unknown");
    $("connection-label").textContent = state.connected ? words("connected") : words("notConnected");
    $("rail-status").textContent = state.connected ? words("connected") : words("notConnected");
    if (state.camera) renderState(state.camera);
    renderAlbums(state.camera?.albums ?? []);
    renderFrames(state.camera?.items ?? []);
  }

  function formatTime(date) {
    return new Intl.DateTimeFormat("en-GB", {
      hour:"2-digit", minute:"2-digit", second:"2-digit", hour12:false
    }).format(date);
  }

  function statusMessage(message, mode = "normal") {
    const box = $("move-status");
    box.classList.toggle("error", mode === "error");
    box.classList.toggle("good", mode === "good");
    const target = box.lastElementChild;
    target.textContent = message;
  }

  function connectStatus(kind, message) {
    const pill = $("connection-pill");
    pill.classList.toggle("connected", kind === "connected");
    pill.classList.toggle("error", kind === "error");
    $("rail-dot").classList.toggle("ready", kind === "connected");
    $("connection-label").textContent = message;
    $("rail-status").textContent = kind === "connected" ? words("connected") : message;
    state.connected = kind === "connected";
  }

  function recordingLabel(value) {
    const key = ({
      unknown:"unknown", idle:"recordingIdle", recording:"recordingNow", busy:"recordingBusy",
      starting:"starting", stopping:"stopping"
    })[value] ?? "unknown";
    return words(key);
  }

  function angleLabel(point) {
    if (!point) return words("pointNotSet");
    const pan = Number(point.yaw), tilt = Number(point.pitch);
    if (!Number.isFinite(pan) || !Number.isFinite(tilt)) return words("pointNotSet");
    return "Marked";
  }

  function renderState(camera) {
    state.camera = camera;
    if (Array.isArray(camera.items)) state.allItems = camera.items;
    if (state.connected && !camera.live) showUnavailableFrame("cameraNotLive");
    const items = state.allItems;
    const knownIDs = new Set(items.map(item => item.id));
    for (const id of state.selected) if (!knownIDs.has(id)) state.selected.delete(id);
    $("connection-label").textContent = state.connected ? words("connected") : words("notConnected");
    $("rail-status").textContent = state.connected ? words("connected") : words("notConnected");
    $("live-mark").classList.toggle("on", camera.live === true);
    $("record-led").classList.toggle("recording", camera.recording === "recording");
    $("record-led").classList.toggle("confirmed", camera.recording === "idle");
    $("record-tag").classList.toggle("is-recording", camera.recording === "recording");
    $("record-tag").classList.toggle("is-confirmed", camera.recording === "idle");
    $("record-tag").textContent = recordingLabel(camera.recording);
    $("record-label").textContent = recordingLabel(camera.recording);
    $("record-stop").hidden = !["recording", "stopping"].includes(camera.recording);
    $("record-start").hidden = !$("record-stop").hidden;
    if (camera.running) $("move-panel").open = true;
    $("record-start").disabled = !camera.canStartRecording || state.requestBusy;
    $("record-stop").disabled = !camera.canStopRecording || state.requestBusy;
    $("refresh-button").disabled = !state.paired || state.requestBusy;
    const hasA = Boolean(camera.start);
    const hasB = Boolean(camera.end);
    $("waypoint-a").classList.toggle("waypoint-set", hasA);
    $("waypoint-b").classList.toggle("waypoint-set", hasB);
    $("point-a-value").textContent = angleLabel(camera.start);
    $("point-b-value").textContent = angleLabel(camera.end);
    $("step-a").classList.toggle("done", hasA);
    $("step-b").classList.toggle("done", hasB);
    $("move-label").textContent = camera.running ? words("running") :
      hasA && hasB ? words("replayReady") : hasA ? words("endHint") : words("notTaught");
    $("move-hint").textContent = camera.running ? words(camera.message?.includes("回到起点") || camera.message?.includes("Returning") ? "moveReturning" : "moveReplaying") :
      !state.connected ? words("connectToEnable") : !camera.live ? words("markBlocked") :
      hasA ? words("endHint") : words("startHint");
    $("move-action").disabled = !camera.canMark || state.requestBusy || camera.running;
    $("move-action-label").textContent = camera.shutterArmed
      ? ("Waiting for shutter mark…")
      : hasA ? words("markEnd") : words("markStart");
    $("move-action-icon").textContent = camera.shutterArmed ? "…" : hasA ? "B" : "A";
    $("replay-action").disabled = !camera.canPlay || state.requestBusy;
    $("stop-move").disabled = !camera.canStop || state.requestBusy;
    $("move-duration").disabled = !camera.canPlay || state.requestBusy;
    $("duration-minus").disabled = !camera.canPlay || state.requestBusy;
    $("duration-plus").disabled = !camera.canPlay || state.requestBusy;
    $("duration-value").textContent = words("durationSeconds", $("move-duration").value);
    if (camera.running) statusMessage(words(camera.message?.toLowerCase().includes("start") || camera.message?.includes("起点") ? "moveReturning" : "moveReplaying"), "good");
    else if (!state.connected) statusMessage(words("cameraOffline"));
    else if (camera.message) statusMessage(camera.message, /failed|stop|未|不|超时|断开|limit/i.test(camera.message) ? "error" : "good");
    else statusMessage(hasA && hasB ? words("replayReady") : words("startHint"), camera.live ? "good" : "normal");

    const stamp = state.lastStateAt ? formatTime(new Date(state.lastStateAt)) : "--:--:--";
    $("sync-caption").lastElementChild.textContent = state.lastStateAt ? words("lastUpdated", stamp) : words("waitingToSync");
    renderAlbums(Array.isArray(camera.albums) ? camera.albums : (state.camera?.albums ?? []));
    renderFrames(items);
    updateSelectionControls();
  }

  function renderAlbums(albums) {
    const select = $("album-filter");
    const current = state.filter.album;
    const signature = albums.map(album => album.id + "|" + album.name).join(";");
    if (select.dataset.signature === signature) return;
    select.dataset.signature = signature;
    const all = document.createElement("option");
    all.value = "all";
    all.textContent = words("allItems");
    select.replaceChildren(all);
    for (const album of albums) {
      const option = document.createElement("option");
      option.value = album.id;
      option.textContent = album.name || album.id;
      select.append(option);
    }
    select.value = albums.some(album => album.id === current) ? current : "all";
    state.filter.album = select.value;
  }

  function filteredItems(items) {
    const album = state.camera?.albums?.find(entry => entry.id === state.filter.album);
    const albumItems = album ? new Set(album.itemIDs) : null;
    const search = state.filter.search.trim().toLocaleLowerCase();
    return items.filter(item => {
      if (albumItems && !albumItems.has(item.id)) return false;
      const kind = item.kind || "photo";
      if (state.filter.kind !== "all" && kind !== state.filter.kind) return false;
      if (state.filter.favorites && !item.favorite) return false;
      const tags = Array.isArray(item.tags) ? item.tags : [];
      if (state.filter.untagged && tags.length) return false;
      if (search && !tags.some(tag => String(tag).toLocaleLowerCase().includes(search))) return false;
      return true;
    });
  }

  function renderFrames(items) {
    const grid = $("take-grid");
    const placeholder = $("takes-empty");
    const validItems = filteredItems(items);
    const visibleIDs = new Set(validItems.map(item => item.id));
    grid.querySelectorAll(".take-card").forEach(card => {
      if (!visibleIDs.has(card.dataset.id)) {
        state.thumbnailObserver?.unobserve(card);
        card.remove();
      }
    });
    placeholder.hidden = validItems.length > 0;
    placeholder.lastElementChild.textContent = items.length && !validItems.length ? words("noFilteredFrames") : words("takesExplain");
    $("take-count").textContent = String(items.length);
    $("takes-caption").textContent = validItems.length !== items.length
      ? words("takeCount", validItems.length) + " / " + items.length
      : items.length ? words("takeCount", items.length) : words("noSavedFrames");
    for (const item of validItems) {
      let card = [...grid.querySelectorAll(".take-card")].find(element => element.dataset.id === item.id);
      if (card) {
        updateTakeCard(card,item);
        grid.append(card);
        continue;
      }
      card = document.createElement("article");
      card.className = "take-card";
      card.dataset.id = item.id;
      const image = document.createElement("img");
      image.className = "take-image";
      image.alt = item.kind === "video" ? "Video thumbnail" : "Photo thumbnail";
      image.loading = "lazy";
      const imageWrap = document.createElement("div");
      imageWrap.className = "take-image-wrap";
      imageWrap.append(image);
      const checkbox = document.createElement("input");
      checkbox.type = "checkbox";
      checkbox.className = "take-check";
      checkbox.checked = state.selected.has(item.id);
      checkbox.setAttribute("aria-label", "Select this item");
      checkbox.addEventListener("change", () => {
        if (checkbox.checked) state.selected.add(item.id);
        else state.selected.delete(item.id);
        card.classList.toggle("selected",checkbox.checked);
        updateSelectionControls();
      });
      imageWrap.append(checkbox);
      const kind = document.createElement("span");
      kind.className = "kind-badge";
      imageWrap.append(kind);
      card.append(imageWrap);
      const meta = document.createElement("div");
      meta.className = "take-info";
      const timestamp = document.createElement("span");
      timestamp.className = "take-meta";
      timestamp.textContent = item.date ? new Intl.DateTimeFormat("en-GB", {dateStyle:"medium", timeStyle:"short"}).format(new Date(item.date)) : "—";
      const fav = document.createElement("span");
      fav.textContent = item.favorite ? "★" : "☆";
      fav.setAttribute("aria-label", item.favorite ? words("favorite") : "");
      meta.append(timestamp, fav);
      const tags = document.createElement("div");
      tags.className = "take-tags";
      const actions = document.createElement("div");
      actions.className = "take-actions";
      const preview = document.createElement("button");
      preview.type = "button"; preview.textContent = words("preview");
      preview.addEventListener("click", () => showPreview(item));
      const download = document.createElement("a");
      download.textContent = words("download");
      download.href = "#";
      download.addEventListener("click", event => {
        event.preventDefault();
        downloadItem(item);
      });
      actions.append(preview, download);
      card.append(meta, tags, actions);
      grid.append(card);
      updateTakeCard(card,item);
      state.thumbnailObserver?.observe(card);
    }
    updateSelectionControls();
  }

  function updateTakeCard(card,item) {
    const image = card.querySelector(".take-image");
    card.classList.toggle("selected",state.selected.has(item.id));
    card.querySelector(".take-check").checked = state.selected.has(item.id);
    card.querySelector(".kind-badge").textContent = item.kind === "video" ? words("videos") : words("photos");
    card.querySelector(".take-meta").textContent = item.date
      ? new Intl.DateTimeFormat("en-GB", {dateStyle:"medium",timeStyle:"short"}).format(new Date(item.date)) : "—";
    card.querySelector(".take-info span:last-child").textContent = item.favorite ? "★" : "☆";
    card.querySelector(".take-check").setAttribute("aria-label", "Select this item");
    card.querySelector(".take-actions button").textContent = words("preview");
    card.querySelector(".take-actions a").textContent = words("download");
    const tags = card.querySelector(".take-tags");
    tags.replaceChildren(...(item.tags || []).slice(0,3).map(value => {
      const tag = document.createElement("span");
      tag.className = "take-tag"; tag.textContent = String(value); return tag;
    }));
    const url = state.thumbnails.get(item.id);
    if (url && image.src !== url) image.src = url;
    image.alt = item.kind === "video" ? "Video thumbnail" : "Photo thumbnail";
  }

  function updateSelectionControls() {
    const selected = [...state.selected].filter(id => state.allItems.some(item => item.id === id));
    $("selection-count").textContent = String(selected.length);
    $("download-selected").disabled = !state.connected || !selected.length || state.requestBusy;
    $("select-visible").disabled = !state.connected || !filteredItems(state.allItems).length || state.requestBusy;
    const visible = filteredItems(state.allItems);
    $("select-visible").textContent = visible.length && visible.every(item => state.selected.has(item.id))
      ? words("deselectVisible") : words("selectVisible");
  }

  function queueThumbnail(card,item) {
    if (state.thumbnails.has(item.id) || card.dataset.queued === "true" || !state.paired) return;
    card.dataset.queued = "true";
    state.thumbnailJobs.push({card,item});
    runThumbnailQueue();
  }

  function runThumbnailQueue() {
    while (state.thumbnailActive < 2 && state.thumbnailJobs.length) {
      const {card,item} = state.thumbnailJobs.shift();
      if (!card.isConnected || !state.paired) { card.dataset.queued = "false"; continue; }
      state.thumbnailActive++;
      loadThumbnail(item).finally(() => {
        state.thumbnailActive--;
        card.dataset.queued = "false";
        if (card.isConnected) updateTakeCard(card,item);
        runThumbnailQueue();
      });
    }
  }

  async function authorizedFetch(path, options = {}) {
    if (!state.paired || !state.code) throw new Error("pairing");
    const headers = new Headers(options.headers ?? {});
    headers.set("X-Luna-Code", state.code);
    return fetch(path, { ...options, headers, cache:"no-store", credentials:"same-origin" });
  }

  async function loadThumbnail(item) {
    if (state.thumbnails.has(item.id)) return;
    const requestCode = state.code;
    try {
      const response = await authorizedFetch("/api/thumbs/" + encodeURIComponent(item.id));
      if (!response.ok || requestCode !== state.code || !state.paired) return;
      const blob = await response.blob();
      if (requestCode !== state.code || !state.paired || (blob.type && !blob.type.includes("image/"))) return;
      const url = URL.createObjectURL(blob);
      const previous = state.thumbnails.get(item.id);
      if (previous) URL.revokeObjectURL(previous);
      state.thumbnails.set(item.id, url);
    } catch {}
  }

  async function showPreview(item) {
    const url = state.thumbnails.get(item.id);
    if (!url) return;
    window.open(url, "_blank", "noopener,noreferrer");
  }

  async function downloadItem(item) {
    if (state.downloadInFlight || !state.paired) return false;
    state.downloadInFlight = true;
    const requestCode = state.code;
    try {
      await waitForTransferClear(requestCode);
      const response = await authorizedFetch("/api/download/" + encodeURIComponent(item.id));
      if (requestCode !== state.code || !state.paired) return false;
      if (!response.ok) throw new Error("download-ticket");
      const ticket = await response.json();
      if (typeof ticket.url !== "string") throw new Error("download-ticket");
      const url = new URL(ticket.url,location.href);
      if (url.origin !== location.origin) throw new Error("download-origin");
      const anchor = document.createElement("a");
      anchor.href = url.href;
      anchor.download = ticket.filename || `Luna-${item.kind || "photo"}-${new Date(item.date || Date.now()).toISOString().replace(/[:.]/g,"-")}.${item.extension || (item.kind === "video" ? "mp4" : "jpg")}`;
      anchor.click();
      await waitForTransferClear(requestCode, url.pathname.split("/").pop());
      statusMessage(words("sentToBrowser"), "good");
      return true;
    } catch {
      statusMessage(words("networkFailed"), "error");
      return false;
    } finally {
      state.downloadInFlight = false;
    }
  }

  async function waitForTransferClear(requestCode, ticket) {
    for (;;) {
      if (requestCode !== state.code || !state.paired) throw new Error("pairing");
      const response = await authorizedFetch(ticket ? "/api/transfer?ticket=" + encodeURIComponent(ticket) : "/api/transfer");
      if (!response.ok) throw new Error("transfer");
      const transfer = await response.json();
      if (ticket) {
        if (transfer.state === "complete") return;
        if (transfer.state !== "pending" && transfer.state !== "sending") throw new Error("transfer-incomplete");
      } else if (!transfer.busy) return;
      await new Promise(resolve => setTimeout(resolve, 750));
    }
  }

  async function downloadSelected() {
    if (!state.connected || state.requestBusy) return;
    state.requestBusy = true;
    updateSelectionControls();
    const items = state.allItems.filter(item => state.selected.has(item.id));
    let completed = 0;
    for (const item of items) {
      if (!state.connected) break;
      if (await downloadItem(item)) completed++;
      await new Promise(resolve => setTimeout(resolve,500));
    }
    statusMessage(`Sent ${completed} of ${items.length} files to browser`,completed === items.length ? "good" : "normal");
    state.requestBusy = false;
    updateSelectionControls();
  }

  function showUnavailableFrame(reason) {
    $("camera-frame").hidden = true;
    $("frame-empty").hidden = false;
    $("frame-overlay").hidden = true;
    $("stage-caption").hidden = true;
    $("frame-state").textContent = words(reason);
    $("empty-detail").textContent = words("previewUnavailable");
  }

  async function refreshSnapshot() {
    if (!state.connected || !state.camera?.live || location.hash === "#takes" || document.hidden || state.snapshotBusy) return;
    state.snapshotBusy = true;
    const requestCode = state.code;
    try {
      const response = await authorizedFetch("/api/frame", {signal: AbortSignal.timeout(4500)});
      if (requestCode !== state.code || !state.paired) return;
      if (!response.ok) {
        if (response.status === 401) throw new Error("auth");
        showUnavailableFrame("snapshotStale");
        return;
      }
      const blob = await response.blob();
      if (requestCode !== state.code || !state.connected || !state.camera?.live) return;
      if (!blob.type.includes("image/")) { showUnavailableFrame("snapshotStale"); return; }
      const url = URL.createObjectURL(blob);
      const previous = state.imageURL;
      state.imageURL = url;
      $("camera-frame").src = url;
      $("camera-frame").hidden = false;
      $("frame-empty").hidden = true;
      $("frame-overlay").hidden = false;
      $("stage-caption").hidden = false;
      $("frame-state").textContent = words("cameraLive");
      $("frame-time").textContent = formatTime(new Date());
      const oldURL = previous;
      if (oldURL) setTimeout(() => URL.revokeObjectURL(oldURL), 1000);
    } catch (error) {
      if (error.message === "auth") {
        clearPairing(words("badCode"));
        return;
      }
      if (state.code) {
        showUnavailableFrame("snapshotStale");
      }
    } finally {
      state.snapshotBusy = false;
    }
  }

  async function pollState() {
    if (!state.paired || document.hidden || state.polling) return;
    state.polling = true;
    const requestCode = state.code;
    try {
      const suffix = state.libraryRevision ? "?library=" + encodeURIComponent(state.libraryRevision) : "";
      const response = await authorizedFetch("/api/state" + suffix, {signal: AbortSignal.timeout(5500)});
      if (requestCode !== state.code) return;
      if (response.status === 401) { clearPairing(words("badCode")); return; }
      if (!response.ok) throw new Error("state");
      const incoming = await response.json();
      if (requestCode !== state.code || !state.paired) return;
      if (incoming.libraryRevision !== undefined) state.libraryRevision = incoming.libraryRevision;
      const camera = {
        ...state.camera,
        ...incoming,
        items: Array.isArray(incoming.items) ? incoming.items : (state.camera?.items ?? []),
        albums: Array.isArray(incoming.albums) ? incoming.albums : (state.camera?.albums ?? [])
      };
      state.lastStateAt = Date.now();
      connectStatus("connected", words("connected"));
      renderState(camera);
    } catch {
      if (state.paired && requestCode === state.code) {
        renderState({ ...state.camera, live:false, recording:"unknown", canPlay:false, canStop:false, canMark:false, canStartRecording:false, canStopRecording:false });
        showUnavailableFrame("snapshotStale");
        connectStatus("error", words("networkFailed"));
        statusMessage(words("networkFailed"), "error");
      }
    } finally {
      state.polling = false;
    }
  }

  async function postAction(action) {
    if (!state.connected || state.requestBusy) return;
    const camera = state.camera;
    const allowed = {
      markStart: camera?.canMark && !camera.running && !camera.start,
      markEnd: camera?.canMark && !camera.running && camera.start,
      play: camera?.canPlay,
      stop: camera?.canStop,
      startRecording: camera?.canStartRecording,
      stopRecording: camera?.canStopRecording
    };
    if (!allowed[action]) return;
    state.requestBusy = true;
    renderState(state.camera);
    try {
      const response = await authorizedFetch("/api/action", {
        method:"POST", signal: AbortSignal.timeout(6500),
        headers:{"Content-Type":"application/json"},
        body:JSON.stringify({action, ...(action === "play" ? {seconds:Number($("move-duration").value)} : {})})
      });
      if (response.status === 409) {
        statusMessage(words("markBlocked"), "error");
      } else if (response.status === 401) {
        clearPairing(words("badCode"));
      } else if (!response.ok) {
        throw new Error("action");
      } else {
        statusMessage("Request sent");
      }
    } catch {
      statusMessage(words("actionFailed"), "error");
      if (state.connected) connectStatus("error", words("networkFailed"));
    } finally {
      state.requestBusy = false;
      if (state.connected) await pollState();
    }
  }

  async function submitPairing(code) {
    if (!/^[0-9]{8}$/.test(code)) {
      $("pair-error").textContent = words("codeRequired");
      return false;
    }
    state.code = code;
    state.paired = true;
    state.libraryRevision = null;
    $("pair-error").textContent = "";
    connectStatus("error", words("waiting"));
    try {
      const response = await authorizedFetch("/api/state", {signal: AbortSignal.timeout(5500)});
      if (response.status === 401) {
        state.code = "";
        state.paired = false;
        $("pair-error").textContent = words("badCode");
        connectStatus("error", words("notConnected"));
        return false;
      }
      if (!response.ok) throw new Error("network");
      const camera = await response.json();
      if (state.code !== code || !state.paired) return false;
      state.libraryRevision = camera.libraryRevision ?? null;
      state.lastStateAt = Date.now();
      renderState(camera);
      connectStatus("connected", words("connected"));
      $("pair-open").hidden = true;
      document.body.classList.remove("awaiting-pair");
      $("pair-dialog").close();
      state.camera = camera;
      statusMessage(camera.message || words(camera.live ? "cameraLive" : "cameraNotLive"), camera.live ? "good" : "normal");
      await refreshSnapshot();
      return true;
    } catch {
      state.code = "";
      state.paired = false;
      $("pair-error").textContent = words("networkFailed");
      connectStatus("error", words("notConnected"));
      return false;
    }
  }

  function clearPairing(message = "") {
    $("pair-open").hidden = false;
    document.body.classList.add("awaiting-pair");
    state.code = "";
    state.paired = false;
    state.libraryRevision = null;
    state.camera = null;
    state.lastStateAt = 0;
    state.connected = false;
    if (state.imageURL) URL.revokeObjectURL(state.imageURL);
    state.imageURL = null;
    for (const url of state.thumbnails.values()) URL.revokeObjectURL(url);
    state.thumbnails.clear();
    state.thumbnailJobs = [];
    state.selected.clear();
    state.allItems = [];
    $("camera-frame").removeAttribute("src");
    $("camera-frame").hidden = true;
    $("frame-overlay").hidden = true;
    $("stage-caption").hidden = true;
    $("frame-empty").hidden = false;
    $("frame-state").textContent = words("waitingForPhone");
    $("empty-detail").textContent = message || words("pairingNeeded");
    renderState({
      live:false,recording:"unknown",start:null,end:null,running:false,canMark:false,canPlay:false,canStop:false,
      canStartRecording:false,canStopRecording:false,shutterArmed:false,items:[],message:""
    });
    connectStatus("disconnected", words("notConnected"));
  }

  function selectWorkspace() {
    const library = location.hash === "#takes";
    document.querySelector(".workspace").hidden = library;
    $("takes").hidden = !library;
    $("workspace-title").textContent = library ? "Library" : "Camera station";
    document.querySelectorAll(".rail-link").forEach(link => {
      const current = link.hash === (library ? "#takes" : "#capture");
      link.classList.toggle("active", current);
      if (current) link.setAttribute("aria-current", "page");
      else link.removeAttribute("aria-current");
    });
    window.scrollTo(0, 0);
  }

  function bind() {
    $("pair-open").addEventListener("click", () => {
      $("pair-error").textContent = "";
      $("pair-dialog").showModal();
      $("pair-code").value = "";
      setTimeout(() => $("pair-code").focus(), 0);
    });
    $("pair-cancel").addEventListener("click", () => $("pair-dialog").close());
    $("pair-code").addEventListener("input", event => {
      event.target.value = event.target.value.replace(/\D/g, "").slice(0,8);
      $("pair-error").textContent = "";
    });
    $("pair-form").addEventListener("submit", event => {
      event.preventDefault();
      if (!$("pair-form").reportValidity()) return;
      submitPairing($("pair-code").value);
    });
    $("move-action").addEventListener("click", () => {
      const camera = state.camera;
      if (!camera) return;
      postAction(camera.start ? "markEnd" : "markStart");
    });
    $("replay-action").addEventListener("click", () => postAction("play"));
    $("stop-move").addEventListener("click", () => postAction("stop"));
    $("record-start").addEventListener("click", () => postAction("startRecording"));
    $("record-stop").addEventListener("click", () => postAction("stopRecording"));
    $("refresh-button").addEventListener("click", async () => {
      await pollState();
      await refreshSnapshot();
    });
    $("move-duration").addEventListener("input", event => {
      $("duration-value").textContent = words("durationSeconds", event.target.value);
    });
    $("media-search").addEventListener("input", event => {
      state.filter.search = event.target.value;
      renderFrames(state.allItems);
    });
    $("album-filter").addEventListener("change", event => {
      state.filter.album = event.target.value;
      renderFrames(state.allItems);
    });
    $("kind-filter").addEventListener("change", event => {
      state.filter.kind = event.target.value;
      renderFrames(state.allItems);
    });
    $("favorite-filter").addEventListener("click", event => {
      state.filter.favorites = !state.filter.favorites;
      event.currentTarget.setAttribute("aria-pressed", String(state.filter.favorites));
      renderFrames(state.allItems);
    });
    $("untagged-filter").addEventListener("click", event => {
      state.filter.untagged = !state.filter.untagged;
      event.currentTarget.setAttribute("aria-pressed", String(state.filter.untagged));
      renderFrames(state.allItems);
    });
    $("select-visible").addEventListener("click", () => {
      const visible = filteredItems(state.allItems);
      const allSelected = visible.length > 0 && visible.every(item => state.selected.has(item.id));
      for (const item of visible) allSelected ? state.selected.delete(item.id) : state.selected.add(item.id);
      renderFrames(state.allItems);
    });
    $("download-selected").addEventListener("click", downloadSelected);
    $("duration-minus").addEventListener("click", () => adjustDuration(-1));
    $("duration-plus").addEventListener("click", () => adjustDuration(1));
    document.addEventListener("visibilitychange", () => {
      if (!document.hidden && state.paired) { pollState(); refreshSnapshot(); }
    });
    state.thumbnailObserver = new IntersectionObserver(entries => {
      for (const entry of entries) {
        if (!entry.isIntersecting) continue;
        const card = entry.target;
        const item = state.allItems.find(value => value.id === card.dataset.id);
        if (item) queueThumbnail(card,item);
        state.thumbnailObserver.unobserve(card);
      }
    }, {rootMargin:"120px"});
    document.addEventListener("keydown", event => {
      if (event.key === "Escape" && $("pair-dialog").open) $("pair-dialog").close();
    });
  }

  function adjustDuration(delta) {
    const slider = $("move-duration");
    slider.value = String(Math.max(Number(slider.min), Math.min(Number(slider.max), Number(slider.value) + delta)));
    $("duration-value").textContent = words("durationSeconds", slider.value);
  }

  async function loop() {
    if (!state.alive) return;
    await pollState();
    if (state.paired && state.camera?.live && location.hash !== "#takes") await refreshSnapshot();
    setTimeout(loop, state.connected ? 1000 : 3000);
  }

  applyLabels();
  bind();
  selectWorkspace();
  window.addEventListener("hashchange", selectWorkspace);
  clearPairing();
  $("pair-open").click();
  loop();
})();
