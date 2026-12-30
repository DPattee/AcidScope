(() => {
  "use strict";

  const UUID_PREFIX = "com.acidscope.streamdeck.";

  let websocket = null;
  let piUUID = null;
  let actionUUID = "";
  let actionContext = "";
  let controllerType = "Keypad";
  let actionSettings = {};
  let globalSettings = {};
  let library = { presets: [], playlists: [], tags: [] };
  let lastConnectionStatus = "";
  let libraryLoaded = false;
  let presetSearchQuery = "";

  const el = (id) => document.getElementById(id);

  function sendToSD(eventName, payload) {
    if (!websocket || websocket.readyState !== WebSocket.OPEN) return;
    websocket.send(JSON.stringify({ event: eventName, context: piUUID, ...payload }));
  }

  function sendToPlugin(payload) {
    sendToSD("sendToPlugin", { action: actionUUID, payload });
  }

  function saveActionSettings(partial) {
    actionSettings = { ...actionSettings, ...partial };
    sendToSD("setSettings", { payload: actionSettings });
  }

  function showNotice(message, level = "info") {
    const box = el("notice-box");
    if (!message) {
      box.hidden = true;
      return;
    }
    box.hidden = false;
    box.className = `notice ${level}`;
    box.textContent = message;
  }

  function updateConnectionUI(statusPayload) {
    const status = statusPayload.status || "disconnected";
    const pill = el("status-pill");
    pill.className = `status-pill status-${status}`;
    const labels = {
      connected: "Connected",
      connecting: "Connecting",
      unauthorized: "Unauthorized",
      error: "Error",
      disconnected: "Disconnected",
    };
    pill.textContent = labels[status] || status;

    const hostInput = el("host-input");
    if (document.activeElement !== hostInput) {
      hostInput.value = statusPayload.host || globalSettings.host || "http://127.0.0.1:8765";
    }
    const clientInput = el("client-name-input");
    if (document.activeElement !== clientInput) {
      clientInput.value = statusPayload.clientName || globalSettings.clientName || "Elgato Stream Deck";
    }

    const serverLabel = el("server-name-label");
    if (status === "connected" && statusPayload.serverName) {
      const preset = statusPayload.presetTitle ? ` • ${statusPayload.presetTitle}` : "";
      serverLabel.textContent = `${statusPayload.serverName}${preset}`;
    } else if (statusPayload.lastError) {
      serverLabel.textContent = statusPayload.lastError;
    } else {
      serverLabel.textContent = statusPayload.serverName || "Not connected";
    }

    const authBadge = el("auth-source-badge");
    const authLabels = {
      paired: "Paired Token",
      "local-file": "Local Auto-Token",
      none: "No Auth",
    };
    authBadge.textContent = authLabels[statusPayload.authSource] || "No Auth";

    el("unpair-btn").hidden = statusPayload.authSource !== "paired";
  }

  function makeField(labelText, control) {
    const wrap = document.createElement("label");
    wrap.className = "field";
    const label = document.createElement("span");
    label.className = "field-label";
    label.textContent = labelText;
    wrap.appendChild(label);
    wrap.appendChild(control);
    return wrap;
  }

  function makeCheckbox(labelText, checked, onChange) {
    const wrap = document.createElement("label");
    wrap.className = "checkbox-row";
    const input = document.createElement("input");
    input.type = "checkbox";
    input.checked = Boolean(checked);
    input.addEventListener("change", () => onChange(input.checked));
    const text = document.createElement("span");
    text.textContent = labelText;
    wrap.appendChild(input);
    wrap.appendChild(text);
    return wrap;
  }

  function makeSelect(options, value, onChange) {
    const select = document.createElement("select");
    for (const opt of options) {
      const o = document.createElement("option");
      o.value = String(opt.value);
      o.textContent = opt.label;
      if (String(opt.value) === String(value)) o.selected = true;
      select.appendChild(o);
    }
    select.addEventListener("change", () => onChange(select.value));
    return select;
  }

  function renderTransitionField(container) {
    const select = makeSelect(
      [
        { value: "soft", label: "Soft Cut (Blend)" },
        { value: "hard", label: "Hard Cut (Instant)" },
      ],
      actionSettings.transition || "soft",
      (v) => saveActionSettings({ transition: v }),
    );
    container.appendChild(makeField("Transition", select));
  }

  function renderActionFields() {
    const shortId = actionUUID.startsWith(UUID_PREFIX)
      ? actionUUID.slice(UUID_PREFIX.length)
      : actionUUID;

    const card = el("action-card");
    const container = el("action-fields");
    const refreshBtn = el("refresh-library-btn");
    const titleEl = el("action-title");
    container.innerHTML = "";
    refreshBtn.hidden = true;

    if (shortId === "preset-next" || shortId === "preset-prev") {
      card.hidden = false;
      titleEl.textContent = shortId === "preset-next" ? "Next Preset" : "Previous Preset";
      renderTransitionField(container);
      return;
    }

    if (shortId === "preset-random") {
      card.hidden = false;
      refreshBtn.hidden = false;
      titleEl.textContent = "Random Preset";
      renderTransitionField(container);
      container.appendChild(
        makeCheckbox("Favorites Only", actionSettings.favoritesOnly, (checked) =>
          saveActionSettings({ favoritesOnly: checked }),
        ),
      );

      const tagOptions = [{ value: "", label: "Any Tag" }];
      for (const t of library.tags) {
        tagOptions.push({ value: t.tag, label: `#${t.tag} (${t.count})` });
      }
      if (actionSettings.tag && !library.tags.some((t) => t.tag === actionSettings.tag)) {
        tagOptions.push({ value: actionSettings.tag, label: `#${actionSettings.tag}` });
      }
      container.appendChild(
        makeField(
          "Filter by Tag",
          makeSelect(tagOptions, actionSettings.tag || "", (v) => saveActionSettings({ tag: v })),
        ),
      );

      const playlistOptions = [{ value: "", label: "Any Playlist" }];
      for (const pl of library.playlists) {
        playlistOptions.push({ value: pl.id, label: `${pl.name} (${pl.count})` });
      }
      if (actionSettings.playlistId && !library.playlists.some((pl) => pl.id === actionSettings.playlistId || pl.slug === actionSettings.playlistId)) {
        playlistOptions.push({ value: actionSettings.playlistId, label: actionSettings.playlistId });
      }
      container.appendChild(
        makeField(
          "Filter by Playlist",
          makeSelect(playlistOptions, actionSettings.playlistId || "", (v) =>
            saveActionSettings({ playlistId: v }),
          ),
        ),
      );
      return;
    }

    if (shortId === "preset-select") {
      card.hidden = false;
      refreshBtn.hidden = false;
      titleEl.textContent = "Select Preset";

      const filterInput = document.createElement("input");
      filterInput.type = "text";
      filterInput.placeholder = "Filter presets…";
      filterInput.value = presetSearchQuery;

      const presetSelect = document.createElement("select");
      const manualInput = document.createElement("input");
      manualInput.type = "text";
      manualInput.placeholder = "Preset ID or slug";
      manualInput.value = actionSettings.presetId || "";

      function populatePresets(query) {
        const q = (query || "").trim().toLowerCase();
        presetSelect.innerHTML = "";
        const emptyOpt = document.createElement("option");
        emptyOpt.value = "";
        emptyOpt.textContent = library.presets.length ? "Choose a preset…" : "Connect & refresh list";
        presetSelect.appendChild(emptyOpt);

        for (const p of library.presets) {
          if (q && !p.title.toLowerCase().includes(q) && !p.slug.toLowerCase().includes(q) && !(p.author || "").toLowerCase().includes(q)) {
            continue;
          }
          const opt = document.createElement("option");
          opt.value = p.id;
          opt.dataset.title = p.title;
          opt.textContent = p.author ? `${p.title} — ${p.author}` : p.title;
          if (actionSettings.presetId === p.id || actionSettings.presetId === p.slug) {
            opt.selected = true;
          }
          presetSelect.appendChild(opt);
        }
      }

      populatePresets(presetSearchQuery);
      filterInput.addEventListener("input", () => {
        presetSearchQuery = filterInput.value;
        populatePresets(filterInput.value);
      });
      presetSelect.addEventListener("change", () => {
        const selected = presetSelect.selectedOptions[0];
        const id = presetSelect.value;
        const title = selected?.dataset?.title || "";
        manualInput.value = id;
        saveActionSettings({ presetId: id, presetTitle: title });
      });
      manualInput.addEventListener("change", () => {
        const value = manualInput.value.trim();
        const matched = library.presets.find((p) => p.id === value || p.slug === value);
        presetSelect.value = matched ? matched.id : "";
        saveActionSettings({ presetId: value, presetTitle: matched ? matched.title : "" });
      });

      container.appendChild(makeField("Search Presets", filterInput));
      container.appendChild(makeField("Preset", presetSelect));
      container.appendChild(makeField("Preset ID / Slug", manualInput));
      renderTransitionField(container);
      container.appendChild(
        makeCheckbox("Show Preset Title on Key", actionSettings.showTitle !== false, (checked) =>
          saveActionSettings({ showTitle: checked }),
        ),
      );
      return;
    }

    if (shortId === "visualizer-power") {
      card.hidden = false;
      titleEl.textContent = "Start / Stop Visualizer";
      container.appendChild(
        makeCheckbox("Start Local Display", actionSettings.startLocal ?? true, (checked) =>
          saveActionSettings({ startLocal: checked }),
        ),
      );
      container.appendChild(
        makeCheckbox("Start NDI Output", actionSettings.startNdi ?? false, (checked) =>
          saveActionSettings({ startNdi: checked }),
        ),
      );
      return;
    }

    if (shortId === "now-playing") {
      card.hidden = false;
      titleEl.textContent = "Now Playing";
      container.appendChild(
        makeCheckbox("Show Live Snapshot Thumbnail", actionSettings.showThumbnail !== false, (checked) =>
          saveActionSettings({ showThumbnail: checked }),
        ),
      );
      container.appendChild(
        makeField(
          "Thumbnail Refresh",
          makeSelect(
            [
              { value: 1000, label: "Every 1 second" },
              { value: 2000, label: "Every 2 seconds" },
              { value: 5000, label: "Every 5 seconds" },
              { value: 10000, label: "Every 10 seconds" },
              { value: 0, label: "On preset change only" },
            ],
            actionSettings.refreshIntervalMs ?? 2000,
            (v) => saveActionSettings({ refreshIntervalMs: Number(v) }),
          ),
        ),
      );
      container.appendChild(
        makeField(
          "On Key Press",
          makeSelect(
            [
              { value: "next", label: "Next Preset" },
              { value: "lock", label: "Toggle Preset Lock" },
              { value: "refresh", label: "Refresh Thumbnail" },
            ],
            actionSettings.pressAction || "next",
            (v) => saveActionSettings({ pressAction: v }),
          ),
        ),
      );
      return;
    }

    if (shortId === "dial-beat-sensitivity" || shortId === "dial-preset-duration") {
      card.hidden = false;
      const isBeat = shortId === "dial-beat-sensitivity";
      titleEl.textContent = isBeat ? "Beat Sensitivity" : "Preset Duration";

      const stepInput = document.createElement("input");
      stepInput.type = "number";
      stepInput.step = isBeat ? "0.05" : "1";
      stepInput.min = isBeat ? "0.05" : "1";
      stepInput.max = isBeat ? "1.0" : "60";
      stepInput.value = String(actionSettings.step ?? (isBeat ? 0.1 : 5));
      stepInput.addEventListener("change", () => {
        const num = Number(stepInput.value);
        if (Number.isFinite(num) && num > 0) {
          saveActionSettings({ step: num });
        }
      });
      container.appendChild(makeField(isBeat ? "Step Size (×)" : "Step Size (seconds)", stepInput));

      if (controllerType === "Keypad") {
        container.appendChild(
          makeField(
            "Keypad Button Mode",
            makeSelect(
              [
                { value: "increase", label: "Increase (+)" },
                { value: "decrease", label: "Decrease (−)" },
                { value: "reset", label: isBeat ? "Reset (1.0x)" : "Reset (30s)" },
              ],
              actionSettings.keypadMode || "increase",
              (v) => saveActionSettings({ keypadMode: v }),
            ),
          ),
        );
      } else if (isBeat) {
        container.appendChild(
          makeField(
            "Touch Strip Tap",
            makeSelect(
              [
                { value: "lock", label: "Toggle Preset Lock" },
                { value: "reset", label: "Reset to 1.0x" },
              ],
              actionSettings.touchAction || "lock",
              (v) => saveActionSettings({ touchAction: v }),
            ),
          ),
        );
      }
      return;
    }

    card.hidden = true;
  }

  function wireStaticButtons() {
    el("save-connect-btn").addEventListener("click", () => {
      sendToPlugin({
        cmd: "saveConnection",
        host: el("host-input").value.trim(),
        clientName: el("client-name-input").value.trim(),
      });
    });

    el("test-btn").addEventListener("click", () => {
      showNotice("Testing connection…", "info");
      sendToPlugin({
        cmd: "testConnection",
        host: el("host-input").value.trim(),
      });
    });

    el("pair-btn").addEventListener("click", () => {
      const pin = el("pin-input").value.trim();
      showNotice("Pairing…", "info");
      sendToPlugin({
        cmd: "pair",
        host: el("host-input").value.trim(),
        pin,
        clientName: el("client-name-input").value.trim(),
      });
    });

    el("unpair-btn").addEventListener("click", () => {
      sendToPlugin({ cmd: "unpair" });
    });

    el("refresh-library-btn").addEventListener("click", () => {
      sendToPlugin({ cmd: "fetchLibrary" });
    });
  }

  function handlePluginMessage(payload) {
    if (!payload || typeof payload !== "object") return;
    switch (payload.event) {
      case "status": {
        const prevStatus = lastConnectionStatus;
        lastConnectionStatus = payload.status || "disconnected";
        updateConnectionUI(payload);
        if (lastConnectionStatus !== "connected") {
          libraryLoaded = false;
        } else if (needsLibrary() && (!libraryLoaded || prevStatus !== "connected")) {
          libraryLoaded = true;
          sendToPlugin({ cmd: "fetchLibrary" });
        }
        break;
      }
      case "notice":
        showNotice(payload.message, payload.level || "info");
        break;
      case "pairResult":
        showNotice(payload.message, payload.ok ? "success" : "error");
        if (payload.ok) {
          el("pin-input").value = "";
        }
        break;
      case "library":
        library = {
          presets: Array.isArray(payload.presets) ? payload.presets : [],
          playlists: Array.isArray(payload.playlists) ? payload.playlists : [],
          tags: Array.isArray(payload.tags) ? payload.tags : [],
        };
        renderActionFields();
        break;
      case "libraryError":
        libraryLoaded = false;
        showNotice(payload.message, "error");
        break;
      default:
        break;
    }
  }

  function needsLibrary() {
    return (
      actionUUID === `${UUID_PREFIX}preset-select` ||
      actionUUID === `${UUID_PREFIX}preset-random`
    );
  }

  window.connectElgatoStreamDeckSocket = function (
    inPort,
    inPropertyInspectorUUID,
    inRegisterEvent,
    _inInfo,
    inActionInfo,
  ) {
    piUUID = inPropertyInspectorUUID;
    let parsedActionInfo = {};
    try {
      parsedActionInfo = JSON.parse(inActionInfo || "{}");
    } catch {
      parsedActionInfo = {};
    }

    actionUUID = parsedActionInfo.action || "";
    actionContext = parsedActionInfo.context || "";
    controllerType = parsedActionInfo.payload?.controller || "Keypad";
    actionSettings = parsedActionInfo.payload?.settings || {};

    wireStaticButtons();
    renderActionFields();

    websocket = new WebSocket(`ws://127.0.0.1:${inPort}`);
    websocket.addEventListener("open", () => {
      websocket.send(JSON.stringify({ event: inRegisterEvent, uuid: inPropertyInspectorUUID }));
      sendToSD("getGlobalSettings", {});
      sendToPlugin({ cmd: "getStatus" });
    });

    websocket.addEventListener("message", (evt) => {
      let msg;
      try {
        msg = JSON.parse(evt.data);
      } catch {
        return;
      }

      if (msg.event === "didReceiveGlobalSettings") {
        globalSettings = msg.payload?.settings || {};
        if (document.activeElement !== el("host-input") && globalSettings.host) {
          el("host-input").value = globalSettings.host;
        }
        if (document.activeElement !== el("client-name-input") && globalSettings.clientName) {
          el("client-name-input").value = globalSettings.clientName;
        }
      } else if (msg.event === "didReceiveSettings" && (!msg.context || msg.context === actionContext)) {
        actionSettings = msg.payload?.settings || {};
        renderActionFields();
      } else if (msg.event === "sendToPropertyInspector") {
        handlePluginMessage(msg.payload);
      }
    });
  };
})();
