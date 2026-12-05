/* WinMac Explorer Frontend Application */
(() => {
  "use strict";

  const state = {
    home: "",
    config: {
      roots: [],
      excludes: [],
      include_hidden: false,
      pinned: [],
      theme: "dark",
    },
    drives: [],
    tabs: [],
    activeTabId: null,
    clipboard: { mode: null, paths: [] }, // mode: 'copy' | 'cut'
    previewVisible: true,
    expandedTreePaths: new Set(),
    treeCache: new Map(), // path -> folder[]
    indexStatus: { scanning: false, indexed_count: 0 },
    editingRoots: [],
  };

  let tabSeq = 1;
  let searchDebounce = null;
  let previewAbort = null;

  const $ = (id) => document.getElementById(id);

  const els = {
    tabsContainer: $("tabs-container"),
    btnNewTab: $("btn-new-tab"),
    btnThemeToggle: $("btn-theme-toggle"),
    btnIndexSettings: $("btn-index-settings"),
    topIndexDot: $("top-index-dot"),

    btnBack: $("btn-back"),
    btnForward: $("btn-forward"),
    btnUp: $("btn-up"),
    btnRefresh: $("btn-refresh"),
    addressBar: $("address-bar"),
    breadcrumbs: $("breadcrumbs"),
    pathInput: $("path-input"),

    searchInput: $("search-input"),
    btnClearSearch: $("btn-clear-search"),
    searchScope: $("search-scope"),
    btnContentSearch: $("btn-content-search"),
    btnSearchHelp: $("btn-search-help"),

    btnNewMenu: $("btn-new-menu"),
    newMenu: $("new-menu"),
    btnCut: $("btn-cut"),
    btnCopy: $("btn-copy"),
    btnPaste: $("btn-paste"),
    btnRename: $("btn-rename"),
    btnTrash: $("btn-trash"),
    sortBy: $("sort-by"),
    btnSortDir: $("btn-sort-dir"),
    btnToggleHidden: $("btn-toggle-hidden"),
    btnTogglePreview: $("btn-toggle-preview"),

    filterBar: $("filter-bar"),
    btnRescanNow: $("btn-rescan-now"),

    sidebar: $("sidebar"),
    quickAccessList: $("quick-access-list"),
    drivesList: $("drives-list"),
    folderTree: $("folder-tree"),

    filePane: $("file-pane"),
    searchBanner: $("search-banner"),
    searchBannerText: $("search-banner-text"),
    btnExitSearch: $("btn-exit-search"),
    fileContainer: $("file-container"),

    previewPane: $("preview-pane"),
    previewEmpty: $("preview-empty"),
    previewContent: $("preview-content"),

    statusItems: $("status-items"),
    statusSelection: $("status-selection"),
    statusClipboard: $("status-clipboard"),
    statusIndexerBtn: $("status-indexer-btn"),
    statusIndexDot: $("status-index-dot"),
    statusIndexText: $("status-index-text"),

    contextMenu: $("context-menu"),
    dialogOverlay: $("dialog-overlay"),
    dialogTitle: $("dialog-title"),
    dialogBody: $("dialog-body"),
    dialogCancel: $("dialog-cancel"),
    dialogConfirm: $("dialog-confirm"),
    dialogClose: $("dialog-close"),

    settingsOverlay: $("settings-overlay"),
    settingsClose: $("settings-close"),
    settingsStats: $("settings-stats"),
    rootsList: $("roots-list"),
    newRootInput: $("new-root-input"),
    btnAddRoot: $("btn-add-root"),
    excludesInput: $("excludes-input"),
    settingsHiddenCheck: $("settings-hidden-check"),
    btnSettingsStop: $("btn-settings-stop"),
    btnSettingsRebuild: $("btn-settings-rebuild"),
    btnSettingsSave: $("btn-settings-save"),

    helpOverlay: $("help-overlay"),
    helpClose: $("help-close"),
    helpOk: $("help-ok"),

    toastContainer: $("toast-container"),
  };

  /* ---------------- Utilities ---------------- */

  function escHtml(str) {
    return String(str)
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  function formatBytes(bytes) {
    if (bytes == null || isNaN(bytes)) return "";
    if (bytes === 0) return "0 B";
    const units = ["B", "KB", "MB", "GB", "TB"];
    const i = Math.min(units.length - 1, Math.floor(Math.log(bytes) / Math.log(1024)));
    const val = bytes / Math.pow(1024, i);
    return `${val >= 10 || i === 0 ? val.toFixed(0) : val.toFixed(1)} ${units[i]}`;
  }

  function formatDate(ts) {
    if (!ts) return "";
    const d = new Date(ts * 1000);
    return d.toLocaleString("tr-TR", {
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
    });
  }

  function toast(msg, isError = false) {
    const div = document.createElement("div");
    div.className = `toast${isError ? " error" : ""}`;
    div.textContent = msg;
    els.toastContainer.appendChild(div);
    setTimeout(() => div.remove(), 3200);
  }

  async function apiGet(url) {
    const res = await fetch(url);
    const data = await res.json().catch(() => ({}));
    if (!res.ok) throw new Error(data.error || `HTTP ${res.status}`);
    return data;
  }

  async function apiPost(url, body = {}) {
    const res = await fetch(url, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body),
    });
    const data = await res.json().catch(() => ({}));
    if (!res.ok) throw new Error(data.error || `HTTP ${res.status}`);
    return data;
  }

  function iconSvg(kind, size = 18) {
    const colors = {
      folder: "#f5b942",
      image: "#60a5fa",
      video: "#c084fc",
      audio: "#f472b6",
      doc: "#38bdf8",
      code: "#4ade80",
      archive: "#fb923c",
      app: "#818cf8",
      other: "#9aa3b2",
    };
    const c = colors[kind] || colors.other;
    if (kind === "folder") {
      return `<svg width="${size}" height="${size}" viewBox="0 0 24 24" fill="none"><path d="M3 6a2 2 0 0 1 2-2h4.2l2 2H19a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V6z" fill="${c}"/><path d="M3 9h18v9a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V9z" fill="#ffd266" opacity=".88"/></svg>`;
    }
    return `<svg width="${size}" height="${size}" viewBox="0 0 24 24" fill="none"><path d="M6 3h8l5 5v13a1 1 0 0 1-1 1H6a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1z" fill="${c}" opacity=".2" stroke="${c}" stroke-width="1.6"/><path d="M14 3v5h5" stroke="${c}" stroke-width="1.6"/></svg>`;
  }

  function pinIcon(iconName) {
    const map = {
      desktop: "🖥",
      downloads: "⬇",
      documents: "📄",
      pictures: "🖼",
      music: "🎵",
      videos: "🎬",
    };
    return map[iconName] || "📁";
  }

  /* ---------------- Tab Management ---------------- */

  function activeTab() {
    return state.tabs.find((t) => t.id === state.activeTabId) || null;
  }

  function createTab(initialPath) {
    const id = `tab-${tabSeq++}`;
    const startPath = initialPath || state.home || "/";
    const tab = {
      id,
      title: startPath === "/" ? "Macintosh HD" : startPath.split("/").filter(Boolean).pop() || "Ana Klasör",
      path: startPath,
      breadcrumbs: [],
      history: [startPath],
      historyIndex: 0,
      items: [],
      selectedPaths: new Set(),
      lastSelectedIndex: -1,
      sortBy: "name",
      sortDir: "asc",
      viewMode: "details",
      searchQuery: "",
      searchScope: "all",
      contentSearch: false,
      isSearchActive: false,
      searchMeta: null,
    };
    state.tabs.push(tab);
    state.activeTabId = id;
    renderTabs();
    loadDirectory(tab, startPath, false);
    return tab;
  }

  function closeTab(id) {
    if (state.tabs.length <= 1) return;
    const idx = state.tabs.findIndex((t) => t.id === id);
    if (idx === -1) return;
    state.tabs.splice(idx, 1);
    if (state.activeTabId === id) {
      const next = state.tabs[Math.min(idx, state.tabs.length - 1)];
      state.activeTabId = next.id;
    }
    syncUiToActiveTab();
  }

  function switchTab(id) {
    if (state.activeTabId === id) return;
    state.activeTabId = id;
    syncUiToActiveTab();
  }

  function renderTabs() {
    els.tabsContainer.innerHTML = state.tabs
      .map((t) => {
        const active = t.id === state.activeTabId ? "active" : "";
        const label = t.isSearchActive ? `Arama: ${t.searchQuery}` : t.title;
        return `
          <div class="tab-item ${active}" data-tab-id="${t.id}" title="${escHtml(t.path)}">
            ${iconSvg(t.isSearchActive ? "doc" : "folder", 14)}
            <span class="tab-title">${escHtml(label)}</span>
            ${state.tabs.length > 1 ? `<button class="tab-close" data-close-tab="${t.id}" title="Sekmeyi Kapat">✕</button>` : ""}
          </div>
        `;
      })
      .join("");
  }

  function syncUiToActiveTab() {
    const tab = activeTab();
    if (!tab) return;
    renderTabs();
    renderBreadcrumbs(tab);
    els.searchInput.value = tab.searchQuery;
    els.searchScope.value = tab.searchScope;
    els.btnContentSearch.classList.toggle("active", tab.contentSearch);
    els.btnClearSearch.classList.toggle("hidden", !tab.searchQuery);
    els.sortBy.value = tab.sortBy;
    els.btnSortDir.textContent = tab.sortDir === "asc" ? "▲" : "▼";
    document.querySelectorAll(".view-switcher .cmd-btn").forEach((b) => {
      b.classList.toggle("active", b.dataset.view === tab.viewMode);
    });
    updateNavButtons(tab);
    updateSearchBanner(tab);
    renderFileList(tab);
    updateCommandButtons(tab);
    updateStatusBar(tab);
    highlightFilterChips(tab.searchQuery);
    highlightSidebar(tab.path);
    refreshPreviewForSelection(tab);
  }

  /* ---------------- Navigation & Loading ---------------- */

  function updateNavButtons(tab) {
    els.btnBack.disabled = tab.historyIndex <= 0;
    els.btnForward.disabled = tab.historyIndex >= tab.history.length - 1;
    els.btnUp.disabled = tab.path === "/";
  }

  async function loadDirectory(tab, path, pushHistory = true) {
    tab.isSearchActive = false;
    tab.searchMeta = null;
    try {
      const hidden = state.config.include_hidden ? "1" : "0";
      const url = `/api/list?path=${encodeURIComponent(path)}&include_hidden=${hidden}&sort_by=${tab.sortBy}&sort_dir=${tab.sortDir}`;
      const data = await apiGet(url);

      tab.path = data.path;
      tab.title = data.name;
      tab.breadcrumbs = data.breadcrumbs || [];
      tab.items = data.items || [];
      tab.selectedPaths = new Set();
      tab.lastSelectedIndex = -1;

      if (pushHistory) {
        tab.history = tab.history.slice(0, tab.historyIndex + 1);
        if (tab.history[tab.history.length - 1] !== data.path) {
          tab.history.push(data.path);
          tab.historyIndex = tab.history.length - 1;
        }
      }

      if (tab.id === state.activeTabId) {
        syncUiToActiveTab();
      } else {
        renderTabs();
      }
    } catch (err) {
      toast(err.message, true);
    }
  }

  function navigateTo(path) {
    const tab = activeTab();
    if (!tab) return;
    tab.searchQuery = "";
    loadDirectory(tab, path, true);
  }

  function goBack() {
    const tab = activeTab();
    if (!tab || tab.historyIndex <= 0) return;
    tab.historyIndex -= 1;
    loadDirectory(tab, tab.history[tab.historyIndex], false);
  }

  function goForward() {
    const tab = activeTab();
    if (!tab || tab.historyIndex >= tab.history.length - 1) return;
    tab.historyIndex += 1;
    loadDirectory(tab, tab.history[tab.historyIndex], false);
  }

  function goUp() {
    const tab = activeTab();
    if (!tab || tab.path === "/") return;
    const parts = tab.path.split("/").filter(Boolean);
    parts.pop();
    const parent = parts.length ? "/" + parts.join("/") : "/";
    navigateTo(parent);
  }

  function refreshCurrent() {
    const tab = activeTab();
    if (!tab) return;
    if (tab.isSearchActive && tab.searchQuery.trim()) {
      runSearch(tab);
    } else {
      loadDirectory(tab, tab.path, false);
    }
  }

  /* ---------------- Search ---------------- */

  async function runSearch(tab) {
    const q = tab.searchQuery.trim();
    if (!q) {
      tab.isSearchActive = false;
      tab.searchMeta = null;
      await loadDirectory(tab, tab.path, false);
      return;
    }

    try {
      const hidden = state.config.include_hidden ? "1" : "0";
      const sortParam = tab.sortBy === "name" && tab.sortDir === "asc" ? "relevance" : tab.sortBy;
      const url = `/api/search?q=${encodeURIComponent(q)}&scope=${encodeURIComponent(tab.searchScope)}&dir=${encodeURIComponent(tab.path)}&include_hidden=${hidden}&sort_by=${sortParam}&sort_dir=${tab.sortDir}&content_search=${tab.contentSearch ? "1" : "0"}&limit=400`;
      const res = await apiGet(url);
      tab.isSearchActive = true;
      tab.items = res.items || [];
      tab.selectedPaths = new Set();
      tab.lastSelectedIndex = -1;
      tab.searchMeta = {
        count: res.count,
        elapsed_ms: res.elapsed_ms,
        scope: res.scope,
        live_fallback: res.live_fallback,
      };
      if (tab.id === state.activeTabId) {
        syncUiToActiveTab();
      }
    } catch (err) {
      toast(err.message, true);
    }
  }

  function scheduleSearch() {
    const tab = activeTab();
    if (!tab) return;
    tab.searchQuery = els.searchInput.value;
    els.btnClearSearch.classList.toggle("hidden", !tab.searchQuery);
    highlightFilterChips(tab.searchQuery);
    clearTimeout(searchDebounce);
    searchDebounce = setTimeout(() => {
      runSearch(tab);
    }, 160);
  }

  function updateSearchBanner(tab) {
    if (!tab.isSearchActive || !tab.searchMeta) {
      els.searchBanner.classList.add("hidden");
      return;
    }
    const scopeLabel =
      tab.searchMeta.scope === "all"
        ? "Tüm İndeks"
        : tab.searchMeta.scope === "subtree"
        ? `${tab.title} ve Alt Klasörler`
        : `Yalnızca ${tab.title}`;
    const fb = tab.searchMeta.live_fallback ? " (canlı tarama)" : "";
    els.searchBannerText.innerHTML = `<strong>"${escHtml(tab.searchQuery)}"</strong> için <strong>${tab.searchMeta.count}</strong> sonuç bulundu · Kapsam: ${escHtml(scopeLabel)} · ${tab.searchMeta.elapsed_ms} ms${fb}`;
    els.searchBanner.classList.remove("hidden");
  }

  function highlightFilterChips(query) {
    const tokens = query.split(/\s+/).filter(Boolean);
    document.querySelectorAll(".filter-chip[data-token]").forEach((btn) => {
      btn.classList.toggle("active", tokens.includes(btn.dataset.token));
    });
  }

  function toggleFilterToken(token) {
    const tab = activeTab();
    if (!tab) return;
    const tokens = els.searchInput.value.trim().split(/\s+/).filter(Boolean);
    const idx = tokens.indexOf(token);
    if (idx >= 0) {
      tokens.splice(idx, 1);
    } else {
      tokens.push(token);
    }
    els.searchInput.value = tokens.join(" ");
    tab.searchQuery = els.searchInput.value;
    els.btnClearSearch.classList.toggle("hidden", !tab.searchQuery);
    highlightFilterChips(tab.searchQuery);
    runSearch(tab);
  }

  /* ---------------- Breadcrumbs & Address Bar ---------------- */

  function renderBreadcrumbs(tab) {
    const crumbs = tab.breadcrumbs.length
      ? tab.breadcrumbs
      : [{ name: tab.path === "/" ? "Macintosh HD" : tab.path, path: tab.path }];
    els.breadcrumbs.innerHTML = crumbs
      .map((c, idx) => {
        const sep = idx > 0 ? `<span class="crumb-sep">›</span>` : "";
        return `${sep}<button class="crumb-btn" data-crumb-path="${escHtml(c.path)}">${escHtml(c.name)}</button>`;
      })
      .join("");
  }

  function enterPathEditMode() {
    const tab = activeTab();
    if (!tab) return;
    els.breadcrumbs.classList.add("hidden");
    els.pathInput.classList.remove("hidden");
    els.pathInput.value = tab.path;
    els.pathInput.focus();
    els.pathInput.select();
  }

  function exitPathEditMode(commit = false) {
    const val = els.pathInput.value.trim();
    els.pathInput.classList.add("hidden");
    els.breadcrumbs.classList.remove("hidden");
    if (commit && val) {
      navigateTo(val);
    }
  }

  /* ---------------- Sidebar & Folder Tree ---------------- */

  function renderQuickAccess() {
    const pins = state.config.pinned || [];
    els.quickAccessList.innerHTML = pins
      .map(
        (p) => `
      <div class="nav-item" data-nav-path="${escHtml(p.path)}" title="${escHtml(p.path)}">
        <span>${pinIcon(p.icon)}</span>
        <span class="nav-item-text">${escHtml(p.name)}</span>
      </div>
    `
      )
      .join("");
  }

  function renderDrives() {
    els.drivesList.innerHTML = state.drives
      .map((d) => {
        const pct = d.total > 0 ? Math.round((d.used / d.total) * 100) : 0;
        const icon = d.kind === "home" ? "🏠" : d.kind === "apps" ? "🧩" : "💽";
        const meta =
          d.total > 0 ? `${formatBytes(d.free)} boş / ${formatBytes(d.total)}` : d.path;
        return `
        <div class="drive-card" data-nav-path="${escHtml(d.path)}" title="${escHtml(d.path)}">
          <div class="drive-top">
            <span>${icon}</span>
            <span class="nav-item-text">${escHtml(d.name)}</span>
          </div>
          ${
            d.total > 0
              ? `<div class="drive-bar-bg"><div class="drive-bar-fill" style="width:${pct}%"></div></div>`
              : ""
          }
          <div class="drive-meta">${escHtml(meta)}</div>
        </div>
      `;
      })
      .join("");
  }

  function highlightSidebar(currentPath) {
    document.querySelectorAll("[data-nav-path]").forEach((el) => {
      el.classList.toggle("active", el.dataset.navPath === currentPath);
    });
    document.querySelectorAll(".tree-row").forEach((el) => {
      el.classList.toggle("active", el.dataset.treePath === currentPath);
    });
  }

  async function ensureTreeChildren(path) {
    if (state.treeCache.has(path)) return state.treeCache.get(path);
    const hidden = state.config.include_hidden ? "1" : "0";
    try {
      const data = await apiGet(`/api/tree?path=${encodeURIComponent(path)}&include_hidden=${hidden}`);
      state.treeCache.set(path, data.folders || []);
      return data.folders || [];
    } catch {
      return [];
    }
  }

  async function renderFolderTree() {
    const roots = [
      { name: state.home ? `Ana Klasör (${state.home.split("/").pop()})` : "Ana Klasör", path: state.home || "/", has_children: true },
      { name: "Macintosh HD", path: "/", has_children: true },
    ];

    const htmlParts = [];
    async function renderNodes(nodes, depth) {
      for (const node of nodes) {
        const expanded = state.expandedTreePaths.has(node.path);
        const arrow = node.has_children ? (expanded ? "▾" : "▸") : "·";
        const pad = 6 + depth * 14;
        htmlParts.push(`
          <div class="tree-row" data-tree-path="${escHtml(node.path)}" style="padding-left:${pad}px">
            <span class="tree-toggle" data-tree-toggle="${escHtml(node.path)}">${arrow}</span>
            ${iconSvg("folder", 15)}
            <span class="tree-label">${escHtml(node.name)}</span>
          </div>
        `);
        if (expanded) {
          const children = await ensureTreeChildren(node.path);
          await renderNodes(children, depth + 1);
        }
      }
    }

    await renderNodes(roots, 0);
    els.folderTree.innerHTML = htmlParts.join("");
    const tab = activeTab();
    if (tab) highlightSidebar(tab.path);
  }

  /* ---------------- File List / Grid Rendering ---------------- */

  function highlightMatches(name, query) {
    const safe = escHtml(name);
    if (!query) return safe;
    const plainTerms = query
      .split(/\s+/)
      .filter((t) => t && !t.includes(":") && !t.startsWith("-") && !t.startsWith("*."))
      .map((t) => t.replace(/^"|"$/g, ""))
      .filter((t) => t.length >= 2);
    if (!plainTerms.length) return safe;

    let out = safe;
    for (const term of plainTerms) {
      const escapedRe = term.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
      out = out.replace(new RegExp(`(${escapedRe})`, "ig"), '<mark class="match-hl">$1</mark>');
    }
    return out;
  }

  function renderFileList(tab) {
    const items = tab.items || [];
    if (!items.length) {
      els.fileContainer.innerHTML = tab.isSearchActive
        ? `<div class="empty-state">
            <div class="empty-icon">⌕</div>
            <div><strong>"${escHtml(tab.searchQuery)}"</strong> ile eşleşen dosya bulunamadı.</div>
            <div class="muted-col">Kapsamı "Tüm İndeks" yapmayı veya farklı anahtar kelimeler denemeyi düşünün.</div>
          </div>`
        : `<div class="empty-state">
            <div class="empty-icon">📁</div>
            <div>Bu klasör boş.</div>
          </div>`;
      return;
    }

    const q = tab.isSearchActive ? tab.searchQuery : "";

    if (tab.viewMode === "grid") {
      els.fileContainer.innerHTML = `
        <div class="grid-view">
          ${items
            .map((item, idx) => {
              const sel = tab.selectedPaths.has(item.path) ? "selected" : "";
              const thumb =
                item.kind === "image" && !["heic", "heif", "raw"].includes(item.ext)
                  ? `<img loading="lazy" src="/api/raw?path=${encodeURIComponent(item.path)}" alt="" />`
                  : iconSvg(item.kind, 42);
              return `
                <div class="grid-item ${sel}" data-idx="${idx}" data-path="${escHtml(item.path)}" title="${escHtml(item.path)}">
                  <div class="grid-thumb">${thumb}</div>
                  <div class="grid-name">${highlightMatches(item.name, q)}</div>
                </div>
              `;
            })
            .join("")}
        </div>
      `;
      return;
    }

    if (tab.viewMode === "compact") {
      els.fileContainer.innerHTML = `
        <div class="compact-view">
          ${items
            .map((item, idx) => {
              const sel = tab.selectedPaths.has(item.path) ? "selected" : "";
              return `
                <div class="compact-item ${sel}" data-idx="${idx}" data-path="${escHtml(item.path)}" title="${escHtml(item.path)}">
                  ${iconSvg(item.kind, 18)}
                  <span class="name-cell-text">${highlightMatches(item.name, q)}</span>
                </div>
              `;
            })
            .join("")}
        </div>
      `;
      return;
    }

    // Details table view (default Windows Explorer look)
    const sortArrow = (col) => (tab.sortBy === col ? (tab.sortDir === "asc" ? " ▲" : " ▼") : "");
    const showPathCol = tab.isSearchActive;

    els.fileContainer.innerHTML = `
      <table class="details-table">
        <thead>
          <tr>
            <th class="col-name" data-sort="name">Ad${sortArrow("name")}</th>
            ${showPathCol ? `<th class="col-path">Konum</th>` : ""}
            <th class="col-date" data-sort="mtime">Değiştirme Tarihi${sortArrow("mtime")}</th>
            <th class="col-type" data-sort="type">Tür${sortArrow("type")}</th>
            <th class="col-size" data-sort="size">Boyut${sortArrow("size")}</th>
          </tr>
        </thead>
        <tbody>
          ${items
            .map((item, idx) => {
              const sel = tab.selectedPaths.has(item.path) ? "selected" : "";
              return `
                <tr class="${sel}" data-idx="${idx}" data-path="${escHtml(item.path)}">
                  <td>
                    <div class="name-cell">
                      ${iconSvg(item.kind, 18)}
                      <span class="name-cell-text" title="${escHtml(item.name)}">${highlightMatches(item.name, q)}</span>
                    </div>
                  </td>
                  ${
                    showPathCol
                      ? `<td class="muted-col" title="${escHtml(item.parent)}">${escHtml(item.parent)}</td>`
                      : ""
                  }
                  <td class="muted-col">${formatDate(item.mtime)}</td>
                  <td class="muted-col">${escHtml(item.type_label)}</td>
                  <td class="muted-col" style="text-align:right">${item.is_dir ? "" : formatBytes(item.size)}</td>
                </tr>
              `;
            })
            .join("")}
        </tbody>
      </table>
    `;
  }

  /* ---------------- Selection & Command State ---------------- */

  function selectItemByIndex(tab, idx, opts = {}) {
    const items = tab.items;
    if (idx < 0 || idx >= items.length) return;
    const item = items[idx];

    if (opts.shift && tab.lastSelectedIndex >= 0) {
      const start = Math.min(tab.lastSelectedIndex, idx);
      const end = Math.max(tab.lastSelectedIndex, idx);
      if (!opts.ctrl) tab.selectedPaths.clear();
      for (let i = start; i <= end; i++) {
        tab.selectedPaths.add(items[i].path);
      }
    } else if (opts.ctrl) {
      if (tab.selectedPaths.has(item.path)) {
        tab.selectedPaths.delete(item.path);
      } else {
        tab.selectedPaths.add(item.path);
      }
      tab.lastSelectedIndex = idx;
    } else {
      tab.selectedPaths.clear();
      tab.selectedPaths.add(item.path);
      tab.lastSelectedIndex = idx;
    }

    document.querySelectorAll("[data-idx]").forEach((el) => {
      el.classList.toggle("selected", tab.selectedPaths.has(el.dataset.path));
    });
    updateCommandButtons(tab);
    updateStatusBar(tab);
    refreshPreviewForSelection(tab);
  }

  function updateCommandButtons(tab) {
    const selCount = tab.selectedPaths.size;
    els.btnCut.disabled = selCount === 0;
    els.btnCopy.disabled = selCount === 0;
    els.btnRename.disabled = selCount !== 1;
    els.btnTrash.disabled = selCount === 0;
    els.btnPaste.disabled = state.clipboard.paths.length === 0 || tab.isSearchActive;
  }

  function updateStatusBar(tab) {
    const total = tab.items.length;
    els.statusItems.textContent = `${total} öğe`;

    const selCount = tab.selectedPaths.size;
    if (selCount > 0) {
      let bytes = 0;
      for (const item of tab.items) {
        if (tab.selectedPaths.has(item.path) && !item.is_dir) bytes += item.size || 0;
      }
      els.statusSelection.textContent = `${selCount} öğe seçili${bytes > 0 ? ` (${formatBytes(bytes)})` : ""}`;
    } else {
      els.statusSelection.textContent = "";
    }

    if (state.clipboard.paths.length > 0) {
      const modeLabel = state.clipboard.mode === "cut" ? "Kesildi" : "Kopyalandı";
      els.statusClipboard.textContent = `Pano: ${state.clipboard.paths.length} öğe (${modeLabel})`;
    } else {
      els.statusClipboard.textContent = "";
    }
  }

  /* ---------------- Preview Pane ---------------- */

  async function refreshPreviewForSelection(tab) {
    if (!state.previewVisible) return;
    const selected = Array.from(tab.selectedPaths);
    if (selected.length !== 1) {
      els.previewContent.classList.add("hidden");
      els.previewEmpty.classList.remove("hidden");
      els.previewEmpty.querySelector("p").textContent =
        selected.length > 1
          ? `${selected.length} öğe seçili.`
          : "Önizleme ve ayrıntılar için bir dosya veya klasör seçin.";
      return;
    }

    const targetPath = selected[0];
    if (previewAbort) previewAbort.abort();
    previewAbort = new AbortController();

    try {
      const res = await fetch(`/api/preview?path=${encodeURIComponent(targetPath)}`, {
        signal: previewAbort.signal,
      });
      const data = await res.json();
      if (!res.ok) throw new Error(data.error || "Önizleme yüklenemedi");

      let boxHtml = "";
      if (data.preview_type === "image") {
        boxHtml = `<div class="preview-box"><img src="/api/raw?path=${encodeURIComponent(data.path)}" alt="${escHtml(data.name)}" /></div>`;
      } else if (data.preview_type === "pdf") {
        boxHtml = `<div class="preview-box"><iframe src="/api/raw?path=${encodeURIComponent(data.path)}"></iframe></div>`;
      } else if (data.preview_type === "video") {
        boxHtml = `<div class="preview-box"><video controls src="/api/raw?path=${encodeURIComponent(data.path)}"></video></div>`;
      } else if (data.preview_type === "audio") {
        boxHtml = `<div class="preview-box" style="padding:16px"><audio controls src="/api/raw?path=${encodeURIComponent(data.path)}"></audio></div>`;
      } else if (data.preview_type === "text") {
        boxHtml = `<div class="preview-box"><pre class="preview-text">${escHtml(data.text || "")}${data.truncated ? "\n\n... (dosya önizleme sınırı nedeniyle kısaltıldı)" : ""}</pre></div>`;
      } else if (data.preview_type === "folder") {
        boxHtml = `<div class="preview-box" style="flex-direction:column;gap:6px;padding:18px">${iconSvg("folder", 48)}<div class="muted-col">${data.folder_count} klasör, ${data.file_count} dosya</div></div>`;
      } else {
        boxHtml = `<div class="preview-box" style="flex-direction:column;gap:8px;padding:18px">${iconSvg(data.kind, 48)}<div class="muted-col">Önizleme desteklenmiyor</div></div>`;
      }

      els.previewContent.innerHTML = `
        <div class="preview-header">
          <div class="preview-title">${escHtml(data.name)}</div>
          <div class="preview-sub">${escHtml(data.type_label)}</div>
        </div>
        ${boxHtml}
        <div class="preview-actions">
          <button class="pill-btn" data-pv-action="open">Aç</button>
          <button class="pill-btn" data-pv-action="reveal">Finder'da Göster</button>
          <button class="pill-btn" data-pv-action="terminal">Terminal'de Aç</button>
          <button class="pill-btn" data-pv-action="copypath">Yolu Kopyala</button>
        </div>
        <div class="meta-grid">
          <div class="meta-key">Konum</div>
          <div class="meta-val">${escHtml(data.parent || "/")}</div>
          ${data.is_dir ? "" : `<div class="meta-key">Boyut</div><div class="meta-val">${formatBytes(data.size)} (${data.size.toLocaleString("tr-TR")} B)</div>`}
          <div class="meta-key">Değiştirilme</div>
          <div class="meta-val">${formatDate(data.mtime)}</div>
          <div class="meta-key">Oluşturulma</div>
          <div class="meta-val">${formatDate(data.ctime)}</div>
        </div>
      `;

      els.previewContent.querySelectorAll("[data-pv-action]").forEach((btn) => {
        btn.addEventListener("click", () => handleQuickAction(btn.dataset.pvAction, data.path));
      });

      els.previewEmpty.classList.add("hidden");
      els.previewContent.classList.remove("hidden");
    } catch (err) {
      if (err.name === "AbortError") return;
    }
  }

  /* ---------------- File Actions & Dialogs ---------------- */

  function openItemEntry(item) {
    if (item.is_dir && item.ext !== "app") {
      navigateTo(item.path);
    } else {
      handleQuickAction("open", item.path);
    }
  }

  async function handleQuickAction(action, path) {
    if (action === "copypath") {
      try {
        await navigator.clipboard.writeText(path);
        toast("Dosya yolu panoya kopyalandı.");
      } catch {
        const ta = document.createElement("textarea");
        ta.value = path;
        ta.style.position = "fixed";
        ta.style.opacity = "0";
        document.body.appendChild(ta);
        ta.select();
        const copied = document.execCommand("copy");
        ta.remove();
        toast(copied ? "Dosya yolu panoya kopyalandı." : path);
      }
      return;
    }
    try {
      await apiPost("/api/fs/open", { path, action });
    } catch (err) {
      toast(err.message, true);
    }
  }

  function showDialog({ title, bodyHtml, confirmText = "Onayla", confirmDanger = false, onMount }) {
    return new Promise((resolve) => {
      els.dialogTitle.textContent = title;
      els.dialogBody.innerHTML = bodyHtml;
      els.dialogConfirm.textContent = confirmText;
      els.dialogConfirm.className = confirmDanger ? "cmd-btn primary" : "cmd-btn primary";
      els.dialogOverlay.classList.remove("hidden");

      const close = (ok) => {
        els.dialogOverlay.classList.add("hidden");
        els.dialogConfirm.onclick = null;
        els.dialogCancel.onclick = null;
        els.dialogClose.onclick = null;
        resolve(ok);
      };

      els.dialogConfirm.onclick = () => close(true);
      els.dialogCancel.onclick = () => close(false);
      els.dialogClose.onclick = () => close(false);
      if (onMount) onMount(() => close(true));
    });
  }

  async function promptText(title, label, initialVal = "") {
    let inputEl = null;
    const ok = await showDialog({
      title,
      bodyHtml: `<label class="settings-label">${escHtml(label)}</label><input id="dialog-text-input" class="full-input" type="text" value="${escHtml(initialVal)}" />`,
      onMount: (submit) => {
        inputEl = $("dialog-text-input");
        setTimeout(() => {
          inputEl.focus();
          inputEl.select();
        }, 20);
        inputEl.addEventListener("keydown", (e) => {
          if (e.key === "Enter") submit();
        });
      },
    });
    return ok && inputEl ? inputEl.value.trim() : null;
  }

  async function actionNewFolder() {
    const tab = activeTab();
    if (!tab) return;
    const name = await promptText("Yeni Klasör", "Klasör adı:", "Yeni Klasör");
    if (!name) return;
    try {
      await apiPost("/api/fs/mkdir", { parent: tab.path, name });
      toast(`Klasör oluşturuldu: ${name}`);
      refreshCurrent();
      state.treeCache.delete(tab.path);
      renderFolderTree();
    } catch (err) {
      toast(err.message, true);
    }
  }

  async function actionNewFile() {
    const tab = activeTab();
    if (!tab) return;
    const name = await promptText("Yeni Metin Dosyası", "Dosya adı:", "yeni_dosya.txt");
    if (!name) return;
    try {
      await apiPost("/api/fs/mkfile", { parent: tab.path, name });
      toast(`Dosya oluşturuldu: ${name}`);
      refreshCurrent();
    } catch (err) {
      toast(err.message, true);
    }
  }

  async function actionRename() {
    const tab = activeTab();
    if (!tab || tab.selectedPaths.size !== 1) return;
    const targetPath = Array.from(tab.selectedPaths)[0];
    const currentName = targetPath.split("/").pop();
    const newName = await promptText("Yeniden Adlandır", "Yeni ad:", currentName);
    if (!newName || newName === currentName) return;
    try {
      await apiPost("/api/fs/rename", { path: targetPath, new_name: newName });
      toast("Öğe yeniden adlandırıldı.");
      refreshCurrent();
    } catch (err) {
      toast(err.message, true);
    }
  }

  function actionCopy(mode) {
    const tab = activeTab();
    if (!tab || tab.selectedPaths.size === 0) return;
    state.clipboard = { mode, paths: Array.from(tab.selectedPaths) };
    updateCommandButtons(tab);
    updateStatusBar(tab);
    toast(`${state.clipboard.paths.length} öğe ${mode === "cut" ? "kesildi" : "kopyalandı"}.`);
  }

  async function actionPaste() {
    const tab = activeTab();
    if (!tab || !state.clipboard.paths.length || tab.isSearchActive) return;
    try {
      if (state.clipboard.mode === "cut") {
        await apiPost("/api/fs/move", { paths: state.clipboard.paths, dest_dir: tab.path });
        toast("Öğeler taşındı.");
        state.clipboard = { mode: null, paths: [] };
      } else {
        await apiPost("/api/fs/copy", { paths: state.clipboard.paths, dest_dir: tab.path });
        toast("Öğeler yapıştırıldı.");
      }
      refreshCurrent();
      updateCommandButtons(tab);
      updateStatusBar(tab);
    } catch (err) {
      toast(err.message, true);
    }
  }

  async function actionTrash() {
    const tab = activeTab();
    if (!tab || tab.selectedPaths.size === 0) return;
    const paths = Array.from(tab.selectedPaths);
    const ok = await showDialog({
      title: "Çöp Kutusuna Taşı",
      confirmText: "Çöp Kutusuna Taşı",
      bodyHtml: `<p>${paths.length} seçili öğe Mac Çöp Kutusu'na (~/.Trash) taşınsın mı?</p>`,
    });
    if (!ok) return;
    try {
      await apiPost("/api/fs/trash", { paths });
      toast(`${paths.length} öğe Çöp Kutusu'na taşındı.`);
      refreshCurrent();
    } catch (err) {
      toast(err.message, true);
    }
  }

  async function pinFolder(path) {
    const pins = [...(state.config.pinned || [])];
    if (pins.some((p) => p.path === path)) {
      toast("Bu klasör zaten Hızlı Erişim'de.");
      return;
    }
    const name = path.split("/").filter(Boolean).pop() || path;
    pins.push({ name, path, icon: "folder" });
    try {
      state.config = await apiPost("/api/config", { pinned: pins });
      renderQuickAccess();
      toast(`Hızlı Erişim'e sabitlendi: ${name}`);
    } catch (err) {
      toast(err.message, true);
    }
  }

  async function unpinFolder(path) {
    const pins = (state.config.pinned || []).filter((p) => p.path !== path);
    try {
      state.config = await apiPost("/api/config", { pinned: pins });
      renderQuickAccess();
      toast("Hızlı Erişim'den kaldırıldı.");
    } catch (err) {
      toast(err.message, true);
    }
  }

  /* ---------------- Context Menu ---------------- */

  function hideContextMenu() {
    els.contextMenu.classList.add("hidden");
  }

  function showContextMenu(x, y, item) {
    const tab = activeTab();
    const isPinned = item && (state.config.pinned || []).some((p) => p.path === item.path);
    const itemsHtml = item
      ? `
        <button class="ctx-item" data-ctx="open"><span>Aç</span></button>
        ${item.is_dir ? `<button class="ctx-item" data-ctx="newtab"><span>Yeni Sekmede Aç</span></button>` : ""}
        <button class="ctx-item" data-ctx="reveal"><span>Finder'da Göster</span></button>
        <button class="ctx-item" data-ctx="terminal"><span>Terminal'de Aç</span></button>
        <div class="ctx-sep"></div>
        <button class="ctx-item" data-ctx="cut"><span>Kes</span><span class="muted-col">⌘X</span></button>
        <button class="ctx-item" data-ctx="copy"><span>Kopyala</span><span class="muted-col">⌘C</span></button>
        <button class="ctx-item" data-ctx="rename"><span>Yeniden Adlandır</span><span class="muted-col">F2</span></button>
        <button class="ctx-item" data-ctx="copypath"><span>Tam Yolu Kopyala</span></button>
        ${
          item.is_dir
            ? `<button class="ctx-item" data-ctx="${isPinned ? "unpin" : "pin"}"><span>${isPinned ? "Hızlı Erişim'den Kaldır" : "Hızlı Erişim'e Sabitle"}</span></button>`
            : ""
        }
        <div class="ctx-sep"></div>
        <button class="ctx-item danger" data-ctx="trash"><span>Çöp Kutusuna Taşı</span><span class="muted-col">Del</span></button>
      `
      : `
        <button class="ctx-item" data-ctx="newfolder"><span>Yeni Klasör</span></button>
        <button class="ctx-item" data-ctx="newfile"><span>Yeni Metin Dosyası</span></button>
        ${state.clipboard.paths.length && !tab.isSearchActive ? `<button class="ctx-item" data-ctx="paste"><span>Yapıştır</span><span class="muted-col">⌘V</span></button>` : ""}
        <div class="ctx-sep"></div>
        <button class="ctx-item" data-ctx="terminal-cur"><span>Bu Klasörü Terminal'de Aç</span></button>
        <button class="ctx-item" data-ctx="refresh"><span>Yenile</span></button>
      `;

    els.contextMenu.innerHTML = itemsHtml;
    els.contextMenu.classList.remove("hidden");

    const rect = els.contextMenu.getBoundingClientRect();
    const left = Math.min(x, window.innerWidth - rect.width - 8);
    const top = Math.min(y, window.innerHeight - rect.height - 8);
    els.contextMenu.style.left = `${Math.max(4, left)}px`;
    els.contextMenu.style.top = `${Math.max(4, top)}px`;

    els.contextMenu.querySelectorAll("[data-ctx]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const act = btn.dataset.ctx;
        hideContextMenu();
        if (act === "open") openItemEntry(item);
        else if (act === "newtab") createTab(item.path);
        else if (act === "reveal") handleQuickAction("reveal", item.path);
        else if (act === "terminal") handleQuickAction("terminal", item.path);
        else if (act === "cut") actionCopy("cut");
        else if (act === "copy") actionCopy("copy");
        else if (act === "rename") actionRename();
        else if (act === "copypath") handleQuickAction("copypath", item.path);
        else if (act === "pin") pinFolder(item.path);
        else if (act === "unpin") unpinFolder(item.path);
        else if (act === "trash") actionTrash();
        else if (act === "newfolder") actionNewFolder();
        else if (act === "newfile") actionNewFile();
        else if (act === "paste") actionPaste();
        else if (act === "terminal-cur") handleQuickAction("terminal", tab.path);
        else if (act === "refresh") refreshCurrent();
      });
    });
  }

  /* ---------------- Index Status & Settings Modal ---------------- */

  function renderIndexStatus(status) {
    state.indexStatus = status;
    const scanning = Boolean(status.scanning);
    els.statusIndexDot.classList.toggle("scanning", scanning);
    els.topIndexDot.classList.toggle("scanning", scanning);

    const countStr = (status.indexed_count || 0).toLocaleString("tr-TR");
    if (scanning) {
      const rootShort = status.current_root ? ` (${status.current_root})` : "";
      els.statusIndexText.textContent = `İndeksleniyor: ${countStr} öğe${rootShort}`;
    } else {
      const dur = status.last_duration_sec ? ` · ${status.last_duration_sec}s` : "";
      els.statusIndexText.textContent = `İndeks hazır: ${countStr} öğe${dur}`;
    }

    if (!els.settingsOverlay.classList.contains("hidden")) {
      renderSettingsStats();
    }
  }

  function renderSettingsStats() {
    const st = state.indexStatus;
    els.settingsStats.innerHTML = `
      <div><strong>Durum:</strong> ${st.scanning ? "Taranıyor..." : "Hazır"}</div>
      <div><strong>Toplam İndekslenen Öğe:</strong> ${(st.indexed_count || 0).toLocaleString("tr-TR")}</div>
      <div><strong>Son Süre:</strong> ${st.last_duration_sec || 0} sn</div>
      <div><strong>Erişim Hatası (Atlanan):</strong> ${st.errors || 0}</div>
    `;
  }

  function renderSettingsRoots() {
    els.rootsList.innerHTML = state.editingRoots
      .map(
        (r, i) => `
      <div class="root-row">
        <span>${escHtml(r)}</span>
        <button class="icon-btn" data-remove-root="${i}" title="Kaldır">✕</button>
      </div>
    `
      )
      .join("");
    els.rootsList.querySelectorAll("[data-remove-root]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const idx = Number(btn.dataset.removeRoot);
        state.editingRoots.splice(idx, 1);
        renderSettingsRoots();
      });
    });
  }

  function openSettingsModal() {
    state.editingRoots = [...(state.config.roots || [])];
    els.excludesInput.value = (state.config.excludes || []).join(", ");
    els.settingsHiddenCheck.checked = Boolean(state.config.include_hidden);
    renderSettingsStats();
    renderSettingsRoots();
    els.settingsOverlay.classList.remove("hidden");
  }

  async function pollIndexStatus() {
    try {
      const st = await apiGet("/api/index/status");
      renderIndexStatus(st);
      setTimeout(pollIndexStatus, st.scanning ? 1400 : 8000);
    } catch {
      setTimeout(pollIndexStatus, 8000);
    }
  }

  /* ---------------- Resizers & Theme ---------------- */

  function applyTheme(theme) {
    document.documentElement.setAttribute("data-theme", theme);
  }

  function setupResizer(resizerEl, cssVar, isRight = false) {
    let dragging = false;
    resizerEl.addEventListener("mousedown", (e) => {
      e.preventDefault();
      dragging = true;
    });
    window.addEventListener("mousemove", (e) => {
      if (!dragging) return;
      const w = isRight
        ? Math.max(220, Math.min(520, window.innerWidth - e.clientX))
        : Math.max(180, Math.min(420, e.clientX));
      document.documentElement.style.setProperty(cssVar, `${w}px`);
    });
    window.addEventListener("mouseup", () => {
      dragging = false;
    });
  }

  /* ---------------- Event Wiring ---------------- */

  function bindEvents() {
    // Tabs
    els.btnNewTab.addEventListener("click", () => {
      const tab = activeTab();
      createTab(tab ? tab.path : state.home);
    });
    els.tabsContainer.addEventListener("click", (e) => {
      const closeBtn = e.target.closest("[data-close-tab]");
      if (closeBtn) {
        e.stopPropagation();
        closeTab(closeBtn.dataset.closeTab);
        return;
      }
      const tabEl = e.target.closest("[data-tab-id]");
      if (tabEl) switchTab(tabEl.dataset.tabId);
    });

    // Theme
    els.btnThemeToggle.addEventListener("click", async () => {
      const next = document.documentElement.getAttribute("data-theme") === "dark" ? "light" : "dark";
      applyTheme(next);
      try {
        state.config = await apiPost("/api/config", { theme: next });
      } catch {}
    });

    // Navigation
    els.btnBack.addEventListener("click", goBack);
    els.btnForward.addEventListener("click", goForward);
    els.btnUp.addEventListener("click", goUp);
    els.btnRefresh.addEventListener("click", refreshCurrent);

    els.breadcrumbs.addEventListener("click", (e) => {
      const btn = e.target.closest("[data-crumb-path]");
      if (btn) {
        e.stopPropagation();
        navigateTo(btn.dataset.crumbPath);
      } else {
        enterPathEditMode();
      }
    });
    els.addressBar.addEventListener("click", (e) => {
      if (e.target === els.addressBar) enterPathEditMode();
    });
    els.pathInput.addEventListener("keydown", (e) => {
      if (e.key === "Enter") exitPathEditMode(true);
      else if (e.key === "Escape") exitPathEditMode(false);
    });
    els.pathInput.addEventListener("blur", () => exitPathEditMode(false));

    // Search
    els.searchInput.addEventListener("input", scheduleSearch);
    els.searchInput.addEventListener("keydown", (e) => {
      if (e.key === "Enter") {
        clearTimeout(searchDebounce);
        const tab = activeTab();
        if (tab) {
          tab.searchQuery = els.searchInput.value;
          runSearch(tab);
        }
      } else if (e.key === "Escape") {
        els.searchInput.value = "";
        const tab = activeTab();
        if (tab) {
          tab.searchQuery = "";
          runSearch(tab);
        }
      }
    });
    els.btnClearSearch.addEventListener("click", () => {
      els.searchInput.value = "";
      const tab = activeTab();
      if (tab) {
        tab.searchQuery = "";
        runSearch(tab);
      }
    });
    els.btnExitSearch.addEventListener("click", () => {
      els.searchInput.value = "";
      const tab = activeTab();
      if (tab) {
        tab.searchQuery = "";
        runSearch(tab);
      }
    });
    els.searchScope.addEventListener("change", () => {
      const tab = activeTab();
      if (!tab) return;
      tab.searchScope = els.searchScope.value;
      if (tab.searchQuery.trim()) runSearch(tab);
    });
    els.btnContentSearch.addEventListener("click", () => {
      const tab = activeTab();
      if (!tab) return;
      tab.contentSearch = !tab.contentSearch;
      els.btnContentSearch.classList.toggle("active", tab.contentSearch);
      if (tab.searchQuery.trim()) runSearch(tab);
    });

    // Quick Filter Chips
    els.filterBar.addEventListener("click", (e) => {
      const chip = e.target.closest(".filter-chip[data-token]");
      if (chip) toggleFilterToken(chip.dataset.token);
    });
    els.btnRescanNow.addEventListener("click", async () => {
      try {
        const res = await apiPost("/api/index/scan", { rebuild: false });
        renderIndexStatus(res.status);
        toast(res.started ? "Arka plan indeksleme başlatıldı." : "Tarama zaten devam ediyor.");
      } catch (err) {
        toast(err.message, true);
      }
    });

    // Command Bar
    els.btnNewMenu.addEventListener("click", (e) => {
      e.stopPropagation();
      els.newMenu.classList.toggle("hidden");
    });
    els.newMenu.addEventListener("click", (e) => {
      const act = e.target.closest("[data-action]")?.dataset.action;
      els.newMenu.classList.add("hidden");
      if (act === "new-folder") actionNewFolder();
      if (act === "new-file") actionNewFile();
    });
    els.btnCut.addEventListener("click", () => actionCopy("cut"));
    els.btnCopy.addEventListener("click", () => actionCopy("copy"));
    els.btnPaste.addEventListener("click", actionPaste);
    els.btnRename.addEventListener("click", actionRename);
    els.btnTrash.addEventListener("click", actionTrash);

    els.sortBy.addEventListener("change", () => {
      const tab = activeTab();
      if (!tab) return;
      tab.sortBy = els.sortBy.value;
      refreshCurrent();
    });
    els.btnSortDir.addEventListener("click", () => {
      const tab = activeTab();
      if (!tab) return;
      tab.sortDir = tab.sortDir === "asc" ? "desc" : "asc";
      refreshCurrent();
    });
    document.querySelectorAll(".view-switcher .cmd-btn").forEach((btn) => {
      btn.addEventListener("click", () => {
        const tab = activeTab();
        if (!tab) return;
        tab.viewMode = btn.dataset.view;
        syncUiToActiveTab();
      });
    });

    els.btnToggleHidden.addEventListener("click", async () => {
      const next = !state.config.include_hidden;
      try {
        state.config = await apiPost("/api/config", { include_hidden: next });
        els.btnToggleHidden.classList.toggle("active", next);
        state.treeCache.clear();
        renderFolderTree();
        refreshCurrent();
      } catch (err) {
        toast(err.message, true);
      }
    });

    els.btnTogglePreview.addEventListener("click", () => {
      state.previewVisible = !state.previewVisible;
      els.previewPane.classList.toggle("hidden", !state.previewVisible);
      els.btnTogglePreview.classList.toggle("active", state.previewVisible);
      const tab = activeTab();
      if (tab && state.previewVisible) refreshPreviewForSelection(tab);
    });

    // Sidebar clicks
    els.sidebar.addEventListener("click", async (e) => {
      const toggle = e.target.closest("[data-tree-toggle]");
      if (toggle) {
        e.stopPropagation();
        const p = toggle.dataset.treeToggle;
        if (state.expandedTreePaths.has(p)) state.expandedTreePaths.delete(p);
        else state.expandedTreePaths.add(p);
        renderFolderTree();
        return;
      }
      const treeRow = e.target.closest("[data-tree-path]");
      if (treeRow) {
        navigateTo(treeRow.dataset.treePath);
        return;
      }
      const navEl = e.target.closest("[data-nav-path]");
      if (navEl) {
        navigateTo(navEl.dataset.navPath);
      }
    });

    // File container interactions
    els.fileContainer.addEventListener("click", (e) => {
      const sortTh = e.target.closest("th[data-sort]");
      if (sortTh) {
        const tab = activeTab();
        if (!tab) return;
        const col = sortTh.dataset.sort;
        if (tab.sortBy === col) tab.sortDir = tab.sortDir === "asc" ? "desc" : "asc";
        else {
          tab.sortBy = col;
          tab.sortDir = "asc";
        }
        refreshCurrent();
        return;
      }

      const row = e.target.closest("[data-idx]");
      const tab = activeTab();
      if (!tab) return;
      if (!row) {
        tab.selectedPaths.clear();
        document.querySelectorAll("[data-idx]").forEach((el) => el.classList.remove("selected"));
        updateCommandButtons(tab);
        updateStatusBar(tab);
        refreshPreviewForSelection(tab);
        return;
      }
      const idx = Number(row.dataset.idx);
      selectItemByIndex(tab, idx, {
        shift: e.shiftKey,
        ctrl: e.metaKey || e.ctrlKey,
      });
    });

    els.fileContainer.addEventListener("dblclick", (e) => {
      const row = e.target.closest("[data-idx]");
      const tab = activeTab();
      if (!row || !tab) return;
      const item = tab.items[Number(row.dataset.idx)];
      if (item) openItemEntry(item);
    });

    els.fileContainer.addEventListener("contextmenu", (e) => {
      e.preventDefault();
      const tab = activeTab();
      if (!tab) return;
      const row = e.target.closest("[data-idx]");
      let item = null;
      if (row) {
        const idx = Number(row.dataset.idx);
        item = tab.items[idx];
        if (item && !tab.selectedPaths.has(item.path)) {
          selectItemByIndex(tab, idx);
        }
      }
      showContextMenu(e.clientX, e.clientY, item);
    });

    // Global dismiss for dropdown & context menu
    document.addEventListener("click", (e) => {
      if (!e.target.closest("#context-menu")) hideContextMenu();
      if (!e.target.closest(".dropdown-wrap")) els.newMenu.classList.add("hidden");
    });

    // Settings Modal
    els.btnIndexSettings.addEventListener("click", openSettingsModal);
    els.statusIndexerBtn.addEventListener("click", openSettingsModal);
    els.settingsClose.addEventListener("click", () => els.settingsOverlay.classList.add("hidden"));
    els.btnAddRoot.addEventListener("click", () => {
      const val = els.newRootInput.value.trim();
      if (!val) return;
      if (!state.editingRoots.includes(val)) {
        state.editingRoots.push(val);
        renderSettingsRoots();
      }
      els.newRootInput.value = "";
    });
    document.querySelectorAll(".preset-root-btn").forEach((btn) => {
      btn.addEventListener("click", () => {
        const r = btn.dataset.root;
        if (!state.editingRoots.includes(r)) {
          state.editingRoots.push(r);
          renderSettingsRoots();
        }
      });
    });
    els.btnSettingsStop.addEventListener("click", async () => {
      const res = await apiPost("/api/index/stop");
      renderIndexStatus(res.status);
      toast("İndeks taraması durduruldu.");
    });
    els.btnSettingsRebuild.addEventListener("click", async () => {
      const excludes = els.excludesInput.value
        .split(",")
        .map((s) => s.trim())
        .filter(Boolean);
      state.config = await apiPost("/api/config", {
        roots: state.editingRoots,
        excludes,
        include_hidden: els.settingsHiddenCheck.checked,
      });
      const res = await apiPost("/api/index/scan", { rebuild: true });
      renderIndexStatus(res.status);
      els.settingsOverlay.classList.add("hidden");
      toast("Sıfırdan yeniden indeksleme başlatıldı.");
    });
    els.btnSettingsSave.addEventListener("click", async () => {
      const excludes = els.excludesInput.value
        .split(",")
        .map((s) => s.trim())
        .filter(Boolean);
      state.config = await apiPost("/api/config", {
        roots: state.editingRoots,
        excludes,
        include_hidden: els.settingsHiddenCheck.checked,
        rescan: true,
      });
      els.btnToggleHidden.classList.toggle("active", Boolean(state.config.include_hidden));
      els.settingsOverlay.classList.add("hidden");
      toast("Ayarlar kaydedildi ve tarama başlatıldı.");
    });

    // Help Modal
    els.btnSearchHelp.addEventListener("click", () => els.helpOverlay.classList.remove("hidden"));
    els.helpClose.addEventListener("click", () => els.helpOverlay.classList.add("hidden"));
    els.helpOk.addEventListener("click", () => els.helpOverlay.classList.add("hidden"));

    // Keyboard shortcuts
    window.addEventListener("keydown", (e) => {
      const mod = e.metaKey || e.ctrlKey;
      const inInput = ["INPUT", "TEXTAREA", "SELECT"].includes(document.activeElement?.tagName);

      if (mod && e.key.toLowerCase() === "f") {
        e.preventDefault();
        els.searchInput.focus();
        els.searchInput.select();
        return;
      }
      if (mod && e.key.toLowerCase() === "l") {
        e.preventDefault();
        enterPathEditMode();
        return;
      }
      if (mod && e.key.toLowerCase() === "t") {
        e.preventDefault();
        const tab = activeTab();
        createTab(tab ? tab.path : state.home);
        return;
      }
      if (mod && e.key.toLowerCase() === "w") {
        e.preventDefault();
        if (state.activeTabId) closeTab(state.activeTabId);
        return;
      }
      if (e.key === "Escape") {
        hideContextMenu();
        els.helpOverlay.classList.add("hidden");
        els.settingsOverlay.classList.add("hidden");
        return;
      }
      if (e.altKey && e.key === "ArrowLeft") {
        e.preventDefault();
        goBack();
        return;
      }
      if (e.altKey && e.key === "ArrowRight") {
        e.preventDefault();
        goForward();
        return;
      }
      if (e.altKey && e.key === "ArrowUp") {
        e.preventDefault();
        goUp();
        return;
      }
      if (e.key === "F5") {
        e.preventDefault();
        refreshCurrent();
        return;
      }

      if (inInput) return;

      const tab = activeTab();
      if (!tab) return;

      if (e.key === "F2") {
        e.preventDefault();
        actionRename();
      } else if (mod && e.key.toLowerCase() === "c") {
        e.preventDefault();
        actionCopy("copy");
      } else if (mod && e.key.toLowerCase() === "x") {
        e.preventDefault();
        actionCopy("cut");
      } else if (mod && e.key.toLowerCase() === "v") {
        e.preventDefault();
        actionPaste();
      } else if (e.key === "Delete" || e.key === "Backspace") {
        if (tab.selectedPaths.size > 0) {
          e.preventDefault();
          actionTrash();
        }
      } else if (e.key === "ArrowDown") {
        e.preventDefault();
        const next = tab.lastSelectedIndex < tab.items.length - 1 ? tab.lastSelectedIndex + 1 : 0;
        selectItemByIndex(tab, next);
      } else if (e.key === "ArrowUp") {
        e.preventDefault();
        const prev = tab.lastSelectedIndex > 0 ? tab.lastSelectedIndex - 1 : 0;
        selectItemByIndex(tab, prev);
      } else if (e.key === "Enter" && tab.selectedPaths.size === 1) {
        const path = Array.from(tab.selectedPaths)[0];
        const item = tab.items.find((i) => i.path === path);
        if (item) openItemEntry(item);
      }
    });

    setupResizer($("resizer-left"), "--sidebar-w", false);
    setupResizer($("resizer-right"), "--preview-w", true);
  }

  /* ---------------- Boot ---------------- */

  async function init() {
    bindEvents();
    try {
      const data = await apiGet("/api/init");
      state.home = data.home;
      state.config = data.config || state.config;
      state.drives = data.drives || [];
      applyTheme(state.config.theme || "dark");
      els.btnToggleHidden.classList.toggle("active", Boolean(state.config.include_hidden));
      renderIndexStatus(data.index_status || {});
      renderQuickAccess();
      renderDrives();
      await renderFolderTree();
      createTab(state.home);
      pollIndexStatus();
    } catch (err) {
      toast(`Başlatma hatası: ${err.message}`, true);
    }
  }

  init();
})();
