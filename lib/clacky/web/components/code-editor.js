/* global CM, marked */
/**
 * CodeEditor — a reusable wrapper around CodeMirror 6.
 *
 * Usage:
 *   CodeEditor.open({
 *     content: '# Hello',
 *     language: 'markdown',
 *     title: 'SKILL.md',
 *     readOnly: false,
 *     onSave: async (content) => { ... }
 *   });
 */
;(function(window) {
  "use strict";

  // CodeMirror bundles every language pack (~1 MB raw, 340 KB gzipped) and is
  // only needed once a file is opened. Loading it with the page put it first in
  // the script queue, so the sixty scripts behind it waited on it before they
  // could even start. Fetch it on demand instead.
  let cmPromise = null;
  let keyHandler = null;

  function ensureLoaded() {
    if (window.CM) return Promise.resolve(window.CM);
    if (cmPromise) return cmPromise;

    cmPromise = new Promise((resolve, reject) => {
      const script = document.createElement("script");
      script.src = "/vendor/codemirror/codemirror.min.js";
      script.onload = () => resolve(window.CM);
      script.onerror = () => {
        cmPromise = null;
        reject(new Error("failed to load /vendor/codemirror/codemirror.min.js"));
      };
      document.head.appendChild(script);
    });
    return cmPromise;
  }

  const LANG_MAP = {
    markdown: () => CM.markdown({ base: CM.markdownLanguage }),
    md:       () => CM.markdown({ base: CM.markdownLanguage }),
    python:   () => CM.python(),
    javascript: () => CM.javascript(),
    jsx:      () => CM.jsx(),
    typescript: () => CM.typescript(),
    tsx:      () => CM.tsx(),
    html:     () => CM.html(),
    css:      () => CM.css(),
    json:     () => CM.json(),
    sql:      () => CM.sql(),
    xml:      () => CM.xml(),
    rust:     () => CM.rust(),
    java:     () => CM.java(),
    cpp:      () => CM.cpp(),
    php:      () => CM.php(),
    ruby:     () => CM.ruby(),
    go:       () => CM.go(),
    shell:    () => CM.shell(),
    yaml:     () => CM.yaml(),
    toml:     () => CM.toml(),
    dockerfile: () => CM.dockerfile(),
  };

  // Extension → language id. Keyed by lowercase extension (no leading dot).
  const EXT_LANG = {
    md: "markdown", markdown: "markdown", mdx: "markdown",
    py: "python", pyw: "python",
    js: "javascript", mjs: "javascript", cjs: "javascript",
    jsx: "jsx",
    ts: "typescript", mts: "typescript", cts: "typescript",
    tsx: "tsx",
    html: "html", htm: "html",
    css: "css",
    json: "json", jsonc: "json",
    sql: "sql",
    xml: "xml", svg: "xml", xsd: "xml", xsl: "xml", plist: "xml",
    rs: "rust",
    java: "java",
    c: "cpp", h: "cpp", cpp: "cpp", cc: "cpp", cxx: "cpp", hpp: "cpp", hxx: "cpp", hh: "cpp",
    php: "php", php3: "php", php4: "php", php5: "php", phtml: "php",
    rb: "ruby", rbw: "ruby", gemspec: "ruby", rake: "ruby", ru: "ruby",
    go: "go",
    sh: "shell", bash: "shell", zsh: "shell", ksh: "shell",
    yaml: "yaml", yml: "yaml",
    toml: "toml",
    vue: "html", svelte: "html",
  };

  // Whole filename (no extension) → language id.
  const FILENAME_LANG = {
    dockerfile: "dockerfile",
    gemfile: "ruby", rakefile: "ruby", vagrantfile: "ruby", guardfile: "ruby",
    podfile: "ruby", berksfile: "ruby", brewfile: "ruby",
  };

  const IMAGE_EXTS  = new Set(["png","jpg","jpeg","gif","bmp","webp","svg","ico","tiff","tif","avif"]);
  const PDF_EXTS    = new Set(["pdf"]);
  const VIDEO_EXTS  = new Set(["mp4","webm","mov"]);
  const AUDIO_EXTS  = new Set(["mp3","wav","ogg","aac","flac","m4a"]);
  const BINARY_EXTS = new Set([
    // archives
    "zip","gz","7z","tar","dmg","rar","tgz","iso","jar","war",
    // office docs (previewed via the "open with app" fallback instead)
    "xls","xlsx","doc","docx","ppt","pptx","pot","pps","ppsx","dot",
    "odt","ods","odp","wps","et","dps","key","numbers","pages",
    // media formats without reliable browser-native playback
    "avi","mkv","wmv","weba","aiff",
    // fonts
    "ttf","otf","woff","woff2","eot",
    // system / misc
    "exe","msi","db","db3","sqlite","sqlite3","dat","wasm","bin","so","dylib","dll",
    "class","pyc","psd","ai","eps","indd","sketch","fig",
  ]);

  // Sample size matches the server-side 512-byte sniff; the ratio tolerates a
  // few stray replacement chars in otherwise valid text.
  const SNIFF_SAMPLE_CHARS = 512;
  const SNIFF_REPLACEMENT_RATIO = 0.1;

  const TABLE_EXTS = new Set(["csv","tsv"]);

  // Rendering a full <table> forces the browser to lay out every cell to resolve
  // column widths, so cost grows with cells rather than lines. Measured in Chrome:
  // 1000x20 (20k cells) ~73ms, 3000x20 (60k cells) ~231ms.
  const TABLE_MAX_ROWS = 1000;
  const TABLE_MAX_CELLS = 50000;

  function _fileKind(filename) {
    if (!filename) return "text";
    const ext = filename.split(".").pop().toLowerCase();
    if (IMAGE_EXTS.has(ext))  return "image";
    if (PDF_EXTS.has(ext))   return "pdf";
    if (VIDEO_EXTS.has(ext)) return "video";
    if (AUDIO_EXTS.has(ext)) return "audio";
    if (BINARY_EXTS.has(ext)) return "binary";
    if (TABLE_EXTS.has(ext))  return "table";
    return "text";
  }

  // BINARY_EXTS can only list what we thought of, so unlisted binaries still
  // reach the text branch and render as noise. Mirrors the server-side sniff in
  // Utils::FileProcessor.binary_file_path?: a NUL byte means "not text". Decoding
  // already turned invalid sequences into U+FFFD, so a high density of those is
  // the same signal for encodings that carry no NUL.
  function _looksBinary(text) {
    if (!text) return false;
    const head = text.slice(0, SNIFF_SAMPLE_CHARS);
    if (head.indexOf("\u0000") >= 0) return true;
    let replacements = 0;
    for (let i = 0; i < head.length; i++) {
      if (head.charCodeAt(i) === 0xFFFD) replacements++;
    }
    return replacements / head.length > SNIFF_REPLACEMENT_RATIO;
  }

  function _tableDelimiter(filename) {
    const ext = (filename || "").split(".").pop().toLowerCase();
    return ext === "tsv" ? "\t" : ",";
  }

  // RFC 4180: quoted fields may contain the delimiter, newlines and "" escapes.
  function _parseDelimited(text, delimiter, maxRows) {
    const rows = [];
    let row = [];
    let field = "";
    let quoted = false;
    let i = 0;
    const limit = typeof maxRows === "number" ? maxRows : Infinity;

    const endRow = () => {
      row.push(field);
      field = "";
      rows.push(row);
      row = [];
    };

    while (i < text.length) {
      const ch = text[i];
      if (quoted) {
        if (ch === '"') {
          if (text[i + 1] === '"') { field += '"'; i += 2; continue; }
          quoted = false; i++; continue;
        }
        field += ch; i++; continue;
      }
      if (ch === '"' && field === "") { quoted = true; i++; continue; }
      if (ch === delimiter) { row.push(field); field = ""; i++; continue; }
      if (ch === "\r") { i += text[i + 1] === "\n" ? 2 : 1; endRow(); if (rows.length >= limit) return rows; continue; }
      if (ch === "\n") { i++; endRow(); if (rows.length >= limit) return rows; continue; }
      field += ch; i++;
    }
    if (field !== "" || row.length) endRow();
    return rows;
  }

  // Returns { table, rows, cols, truncated }. Cells are set via textContent so
  // untrusted file data can never be interpreted as markup.
  function _renderTable(text, filename) {
    const delimiter = _tableDelimiter(filename);
    const rows = _parseDelimited(text, delimiter, TABLE_MAX_ROWS + 1);

    let truncated = rows.length > TABLE_MAX_ROWS;
    if (truncated) rows.length = TABLE_MAX_ROWS;

    const cols = rows.reduce((max, r) => (r.length > max ? r.length : max), 0);
    if (cols > 0) {
      const maxRowsByCells = Math.max(1, Math.floor(TABLE_MAX_CELLS / cols));
      if (rows.length > maxRowsByCells) {
        rows.length = maxRowsByCells;
        truncated = true;
      }
    }

    const table = document.createElement("table");
    if (rows.length) {
      const thead = document.createElement("thead");
      const headTr = document.createElement("tr");
      rows[0].forEach((cell) => {
        const th = document.createElement("th");
        th.textContent = cell;
        headTr.appendChild(th);
      });
      thead.appendChild(headTr);
      table.appendChild(thead);

      const tbody = document.createElement("tbody");
      for (let r = 1; r < rows.length; r++) {
        const tr = document.createElement("tr");
        for (let c = 0; c < cols; c++) {
          const td = document.createElement("td");
          td.textContent = rows[r][c] == null ? "" : rows[r][c];
          tr.appendChild(td);
        }
        tbody.appendChild(tr);
      }
      table.appendChild(tbody);
    }
    return { table: table, rows: rows.length, cols: cols, truncated: truncated };
  }

  function _detectLanguage(filename) {
    if (!filename) return null;
    const base = filename.split(/[\\/]/).pop().toLowerCase();
    if (FILENAME_LANG[base]) return FILENAME_LANG[base];
    const dot = base.lastIndexOf(".");
    if (dot < 0) return null;
    return EXT_LANG[base.slice(dot + 1)] || null;
  }

  function _isDark() {
    return document.documentElement.getAttribute("data-theme") === "dark";
  }

  function _isMarkdown(language) {
    return language === "markdown" || language === "md";
  }

  function _buildExtensions(opts) {
    const extensions = [
      CM.lineNumbers(),
      CM.highlightActiveLineGutter(),
      CM.highlightSpecialChars(),
      CM.history(),
      CM.drawSelection(),
      CM.dropCursor(),
      CM.indentOnInput(),
      CM.bracketMatching(),
      CM.rectangularSelection(),
      CM.crosshairCursor(),
      CM.highlightActiveLine(),
      CM.highlightSelectionMatches(),
      CM.keymap.of([
        ...CM.defaultKeymap,
        ...CM.historyKeymap,
        ...CM.searchKeymap,
        ...CM.foldKeymap,
        CM.indentWithTab,
      ]),
      CM.search(),
      CM.foldGutter(),
      CM.syntaxHighlighting(CM.defaultHighlightStyle, { fallback: true }),
      CM.EditorView.lineWrapping,
    ];

    if (_isDark()) {
      extensions.push(CM.oneDark);
    }

    const langFn = opts.language ? LANG_MAP[opts.language] : null;
    if (langFn) extensions.push(langFn());

    if (opts.readOnly) {
      extensions.push(CM.EditorState.readOnly.of(true));
    }

    if (opts.onSave) {
      extensions.push(CM.keymap.of([{
        key: "Mod-s",
        run: () => { opts.onSave(opts._getContent()); return true; }
      }]));
    }

    if (opts.onChange) {
      extensions.push(CM.EditorView.updateListener.of((update) => {
        if (update.docChanged) opts.onChange(update.state.doc.toString());
      }));
    }

    return extensions;
  }

  // Keep two scroll containers aligned by relative position, so editing and
  // preview show the same part of the document. Scrolling either one drives
  // the other; the resulting scroll event on the follower is treated as an
  // echo and does not bounce back.
  function _linkScrollSync(a, b) {
    let echo = null;

    const ratioOf = (el) => {
      const max = el.scrollHeight - el.clientHeight;
      return max > 0 ? el.scrollTop / max : null;
    };

    const follow = (src, dst) => {
      const ratio = ratioOf(src);
      const max = dst.scrollHeight - dst.clientHeight;
      if (ratio === null || max <= 0) return;
      const top = ratio * max;
      if (Math.abs(dst.scrollTop - top) < 1) return;
      dst.scrollTop = top;
      echo = { el: dst, top: dst.scrollTop };
    };

    const handler = (src, dst) => () => {
      if (echo && echo.el === src) {
        const isEcho = Math.abs(src.scrollTop - echo.top) < 2;
        echo = null;
        if (isEcho) return;
      }
      follow(src, dst);
    };

    const onA = handler(a, b);
    const onB = handler(b, a);
    a.addEventListener("scroll", onA, { passive: true });
    b.addEventListener("scroll", onB, { passive: true });

    return {
      // Re-align after a re-render or when the panes are revealed.
      syncFrom: (src) => follow(src, src === a ? b : a),
      destroy: () => {
        a.removeEventListener("scroll", onA);
        b.removeEventListener("scroll", onB);
      },
    };
  }

  function _renderMarkdownHtml(text) {
    if (typeof marked !== "undefined") {
      try {
        return marked.parse(text, { breaks: true, gfm: true });
      } catch (_) { /* fall through */ }
    }
    return `<pre>${text.replace(/</g, "&lt;")}</pre>`;
  }

  // Inline (non-modal) editor: mount a CodeMirror instance into `container`
  // without any modal chrome. Used by the workspace file viewer.
  // Returns { view, getContent, setContent, destroy }.
  function createInline(container, opts = {}) {
    if (!window.CM) {
      throw new Error("CodeMirror is not loaded; await CodeEditor.ensureLoaded() first");
    }
    let suppressingChange = false;
    const getContent = () => view.state.doc.toString();
    const setContent = (text) => {
      const next = text == null ? "" : String(text);
      if (getContent() === next) return;
      suppressingChange = true;
      try {
        view.dispatch({
          changes: { from: 0, to: view.state.doc.length, insert: next },
        });
      } finally {
        suppressingChange = false;
      }
    };
    const editorOpts = {
      language: opts.language,
      readOnly: !!opts.readOnly,
      onSave: opts.onSave ? () => opts.onSave(getContent()) : null,
      onChange: opts.onChange ? (val) => {
        if (!suppressingChange) opts.onChange(val);
      } : null,
      _getContent: () => getContent(),
    };
    const view = new CM.EditorView({
      state: CM.EditorState.create({
        doc: opts.content || "",
        extensions: _buildExtensions(editorOpts),
      }),
      parent: container,
    });
    return {
      view,
      getContent,
      setContent,
      destroy: () => { try { view.destroy(); } catch (_e) { /* already gone */ } },
    };
  }

  function open(opts) {
    _open(opts).catch((e) => console.error("[CodeEditor] open failed", e));
  }

  async function _open(opts) {
    const {
      content = "",
      title = "Editor",
      readOnly = false,
      onSave = null,
      onClose = null,
      imageUrl = null,
      actions = [],
    } = opts;

    const kind = opts.kind || (opts.filename ? _fileKind(opts.filename) : "text");
    const language = opts.language || _detectLanguage(opts.filename);
    const isMd = _isMarkdown(language) && kind !== "image";

    let overlay = document.getElementById("code-editor-overlay");
    if (overlay) {
      if (keyHandler) document.removeEventListener("keydown", keyHandler, true);
      keyHandler = null;
      overlay.remove();
    }

    overlay = document.createElement("div");
    overlay.id = "code-editor-overlay";
    overlay.className = "modal-overlay";

    const cancelLabel = I18n.t("modal.cancel");
    const closeLabel  = I18n.t("modal.close");
    const saveLabel   = I18n.t("modal.save");

    const isReadOnlyOrImage = readOnly || kind === "image";
    const footerActions = isReadOnlyOrImage
      ? `<button class="btn btn-secondary code-editor-cancel">${closeLabel}</button>`
      : `<button class="btn btn-secondary code-editor-cancel">${cancelLabel}</button><button class="btn btn-primary code-editor-save">${saveLabel}</button>`;

    overlay.innerHTML = `
      <div class="code-editor-modal${kind === "image" ? " code-editor-modal--image" : ""}${isMd ? " code-editor-modal--md" : ""}">
        <div class="code-editor-header">
          <h3 class="code-editor-title"></h3>
          <div class="code-editor-header-actions">
            ${isMd ? `<button type="button" class="code-editor-fs-btn" title="${I18n.t("editor.fullscreen")}"></button>` : ""}
            <button class="code-editor-close" title="${closeLabel}">&times;</button>
          </div>
        </div>
        <div class="code-editor-body${isMd ? " code-editor-body--split" : ""}">
          ${isMd ? `<div class="code-editor-split-left"><div class="code-editor-pane-head">${I18n.t("editor.edit")}</div></div><div class="code-editor-split-divider"></div><div class="code-editor-split-right"><div class="code-editor-pane-head">${I18n.t("editor.preview")}</div><div class="code-editor-markdown-preview"></div></div>` : ""}
        </div>
        <div class="code-editor-footer">
          <span class="code-editor-status"></span>
          <div class="code-editor-actions">${footerActions}</div>
        </div>
      </div>`;

    document.body.appendChild(overlay);
    overlay.querySelector(".code-editor-title").textContent = title;

    const body      = overlay.querySelector(".code-editor-body");
    const status    = overlay.querySelector(".code-editor-status");
    const closeBtn  = overlay.querySelector(".code-editor-close");
    const fsBtn     = overlay.querySelector(".code-editor-fs-btn");
    const modalEl   = overlay.querySelector(".code-editor-modal");
    const cancelBtn = overlay.querySelector(".code-editor-cancel");
    const saveBtn   = overlay.querySelector(".code-editor-save");

    // Caller-supplied buttons (e.g. "tidy up with AI") sit left of Save.
    // `setContent` is a no-op until CodeMirror finishes loading, so the text is
    // queued and applied once the view exists.
    let view = null;
    let pending = null;
    const getContent = () => (view ? view.state.doc.toString() : pending !== null ? pending : content);
    const setContent = (text) => {
      if (!view) { pending = text; return; }
      view.dispatch({ changes: { from: 0, to: view.state.doc.length, insert: text } });
    };
    const actionsBox = overlay.querySelector(".code-editor-actions");
    actions.forEach((action) => {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = action.className || "btn btn-secondary";
      btn.textContent = action.label;
      btn.addEventListener("click", () => action.onClick({ getContent, setContent, button: btn }));
      if (actionsBox) actionsBox.insertBefore(btn, actionsBox.firstChild);
    });

    function close() {
      document.removeEventListener("keydown", onKey, true);
      if (keyHandler === onKey) keyHandler = null;
      overlay.remove();
      if (onClose) onClose();
    }

    // Capture phase so a panel dialog behind the editor (e.g. the knowledge
    // recall results) does not read the same Escape as closing itself.
    const onKey = (e) => {
      if (e.key !== "Escape") return;
      e.stopPropagation();
      close();
    };
    keyHandler = onKey;
    document.addEventListener("keydown", onKey, true);

    closeBtn.addEventListener("click", close);
    if (cancelBtn) cancelBtn.addEventListener("click", close);

    if (fsBtn) {
      const ICON_EXPAND = '<svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><polyline points="15 3 21 3 21 9"/><polyline points="9 21 3 21 3 15"/><line x1="21" y1="3" x2="14" y2="10"/><line x1="3" y1="21" x2="10" y2="14"/></svg>';
      const ICON_RESTORE = '<svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><polyline points="4 14 10 14 10 20"/><polyline points="20 10 14 10 14 4"/><line x1="14" y1="10" x2="21" y2="3"/><line x1="3" y1="21" x2="10" y2="14"/></svg>';
      fsBtn.innerHTML = ICON_EXPAND;
      fsBtn.addEventListener("click", () => {
        const on = modalEl.classList.toggle("code-editor-modal--fullscreen");
        fsBtn.innerHTML = on ? ICON_RESTORE : ICON_EXPAND;
        fsBtn.title = on ? I18n.t("editor.exitFullscreen") : I18n.t("editor.fullscreen");
        if (view) { view.requestMeasure(); view.focus(); }
      });
    }

    if (kind === "image") {
      body.classList.add("code-editor-body--image");
      const img = document.createElement("img");
      img.className = "code-editor-img-preview";
      img.alt = title;
      img.src = imageUrl || "";
      body.appendChild(img);
      return { close };
    }

    // Editor mount target: left pane for markdown split, body itself otherwise
    const editorParent = isMd ? overlay.querySelector(".code-editor-split-left") : body;
    const previewPane  = isMd ? overlay.querySelector(".code-editor-markdown-preview") : null;

    if (isMd) {
      const divider = overlay.querySelector(".code-editor-split-divider");
      divider.addEventListener("pointerdown", (e) => {
        e.preventDefault();
        const rect = body.getBoundingClientRect();
        const startX = e.clientX;
        const startWidth = editorParent.getBoundingClientRect().width;
        const minWidth = Math.min(240, rect.width * 0.3);
        divider.setPointerCapture(e.pointerId);
        divider.classList.add("is-dragging");
        document.body.classList.add("code-editor-resizing");
        const onMove = (ev) => {
          const width = Math.max(minWidth, Math.min(rect.width - minWidth, startWidth + ev.clientX - startX));
          editorParent.style.width = `${(width / rect.width) * 100}%`;
        };
        const onUp = () => {
          divider.removeEventListener("pointermove", onMove);
          divider.removeEventListener("pointerup", onUp);
          divider.removeEventListener("pointercancel", onUp);
          divider.classList.remove("is-dragging");
          document.body.classList.remove("code-editor-resizing");
          if (view) view.requestMeasure();
        };
        divider.addEventListener("pointermove", onMove);
        divider.addEventListener("pointerup", onUp);
        divider.addEventListener("pointercancel", onUp);
      });
    }

    function updatePreview(text) {
      if (!previewPane) return;
      const top = previewPane.scrollTop;
      previewPane.innerHTML = _renderMarkdownHtml(text);
      previewPane.scrollTop = top;
    }

    const editorOpts = {
      language: language || "markdown",
      readOnly,
      onSave: null,
      _getContent: null,
      onChange: isMd ? updatePreview : null,
    };
    editorOpts._getContent = getContent;
    editorOpts.onSave = onSave ? () => doSave() : null;

    // The modal shell is already on screen, so the wait for the bundle reads as
    // a still-opening dialog rather than a dead click.
    try {
      await ensureLoaded();
    } catch (e) {
      console.error("[CodeEditor] failed to load CodeMirror", e);
      status.textContent = I18n.t("editor.loadFailed");
      if (saveBtn) saveBtn.disabled = true;
      return { close };
    }

    // The user may have closed the modal while the bundle was still in flight.
    if (!overlay.isConnected) return { close };

    view = new CM.EditorView({
      state: CM.EditorState.create({
        doc: content,
        extensions: _buildExtensions(editorOpts),
      }),
      parent: editorParent,
    });
    if (pending !== null) {
      const queued = pending;
      pending = null;
      setContent(queued);
    }

    // Render initial preview
    if (isMd) {
      updatePreview(content);
      if (previewPane) _linkScrollSync(view.scrollDOM, previewPane);
    }

    async function doSave() {
      if (!onSave) return;
      if (saveBtn) saveBtn.disabled = true;
      status.textContent = I18n.t("modal.saving");
      status.className = "code-editor-status";
      try {
        await onSave(getContent());
        close();
      } catch (e) {
        status.textContent = e.message || "Save failed";
        status.className = "code-editor-status code-editor-status-error";
        if (saveBtn) saveBtn.disabled = false;
      }
    }

    if (saveBtn) saveBtn.addEventListener("click", doSave);
    setTimeout(() => view.focus(), 50);

    return { view, close, getContent };
  }

  window.CodeEditor = {
    open,
    createInline,
    ensureLoaded,
    fileKind: _fileKind,
    looksBinary: _looksBinary,
    detectLanguage: _detectLanguage,
    renderMarkdown: _renderMarkdownHtml,
    renderTable: _renderTable,
    linkScrollSync: _linkScrollSync,
  };
})(window);
