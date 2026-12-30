// ── Workspace · view - Files tab (tree + inline tabbed viewer) ─────────────
//
// Renders the working-directory file tree plus an inline file viewer in the
// "Files" tab of the session aside. Clicking a file opens it in the viewer
// right of the tree as a tab: files can be switched / closed, text files are
// editable with Cmd+S save, images preview inline and markdown has an
// edit/preview toggle. Right-click on the tree still reveals / copies paths /
// downloads.
//
// Registered as a host-owned (built-in) tab via Clacky.ext.ui.mountBuiltin so
// it shows for every session regardless of agent profile. All I/O goes through
// WorkspaceStore.
//
// Depends on: WorkspaceStore, Clacky.ext, Composer, I18n, Modal, CodeEditor,
// ImageZoom.
// ───────────────────────────────────────────────────────────────────────────
"use strict";

const WorkspaceView = (() => {
  const t = (key, vars) => (typeof I18n !== "undefined" ? I18n.t(key, vars) : key);

  const ICON_FOLDER = '<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M22 19a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h5l2 3h9a2 2 0 0 1 2 2z"/></svg>';
  const ICON_FOLDER_OPEN = '<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m6 14 1.5-2.9A2 2 0 0 1 9.24 10H20a2 2 0 0 1 1.94 2.5l-1.54 6a2 2 0 0 1-1.95 1.5H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h3.9a2 2 0 0 1 1.69.9l.81 1.2a2 2 0 0 0 1.67.9H18a2 2 0 0 1 2 2v2"/></svg>';
  const ICON_FILE   = '<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8z"/><polyline points="14 2 14 8 20 8"/></svg>';
  const ICON_CARET  = '<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"><polyline points="9 18 15 12 9 6"/></svg>';
  const ICON_COPY    = '<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="9" y="9" width="13" height="13" rx="2"/><path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"/></svg>';
  const ICON_DOWNLOAD= '<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 3v12"/><path d="M7.5 11l4.5 4.5 4.5-4.5"/><path d="M5 20h14"/></svg>';
  const ICON_ADD_TO_CHAT = '<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h6"/><path d="M16 5h6"/><path d="M19 2v6"/></svg>';
  const ICON_SAVE    = '<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M19 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h11l5 5v11a2 2 0 0 1-2 2z"/><polyline points="17 21 17 13 7 13 7 21"/><polyline points="7 3 7 8 15 8"/></svg>';
  const ICON_EYE     = '<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M1 12s4-8 11-8 11 8 11 8-4 8-11 8-11-8-11-8z"/><circle cx="12" cy="12" r="3"/></svg>';
  const ICON_CLOSE   = '<svg viewBox="0 0 24 24" width="12" height="12" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round"><path d="M18 6L6 18M6 6l12 12"/></svg>';
  const ICON_CHEVRON_DOWN = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><polyline points="6 9 12 15 18 9"/></svg>';
  const ICON_CHEVRON_RIGHT = '<svg viewBox="0 0 24 24" width="12" height="12" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"><path d="M9 18l6-6-6-6"/></svg>';
  const ICON_OPEN_WITH = '<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M14 4h6v6"/><path d="M20 4l-8 8"/><path d="M18 14v5a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h5"/></svg>';
  const ICON_EXTERNAL = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="12" height="12" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6"/><polyline points="15 3 21 3 21 9"/><line x1="10" y1="14" x2="21" y2="3"/></svg>';
  const ICON_TREE = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M21 12h-8"/><path d="M21 6H8"/><path d="M21 18h-8"/><path d="M3 6v4c0 1.1.9 2 2 2h3"/><path d="M3 10v6c0 1.1.9 2 2 2h3"/></svg>';
  const ICON_ARROW_LEFT = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M19 12H5"/><path d="m12 19-7-7 7-7"/></svg>';
  const ICON_COLUMNS = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="3" width="18" height="18" rx="2"/><line x1="12" y1="3" x2="12" y2="21"/></svg>';
  const ICON_COPY_REL_PATH = '<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="9" y="9" width="13" height="13" rx="2"/><path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"/><path d="M12 19l3-3"/></svg>';
  const ICON_CLOSE_MD = '<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><path d="M18 6L6 18M6 6l12 12"/></svg>';
  const ICON_CLOSE_OTHERS = '<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M3 7h8"/><path d="M3 17h8"/><path d="m20 8-5 5"/><path d="m15 8 5 5"/></svg>';
  const ICON_CLOSE_RIGHT = '<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M4 4v16"/><path d="m20 8-6 6"/><path d="m14 8 6 6"/></svg>';
  const ICON_CLOSE_ALL = '<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="3" width="18" height="18" rx="2"/><path d="m9 9 6 6"/><path d="m15 9-6 6"/></svg>';
  const ICON_ZOOM_IN  = '<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="11" cy="11" r="7"/><path d="m20 20-3.6-3.6"/><path d="M11 8v6"/><path d="M8 11h6"/></svg>';
  const ICON_ZOOM_OUT = '<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="11" cy="11" r="7"/><path d="m20 20-3.6-3.6"/><path d="M8 11h6"/></svg>';
  const ICON_ZOOM_FIT = '<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M8 3H5a2 2 0 0 0-2 2v3"/><path d="M16 3h3a2 2 0 0 1 2 2v3"/><path d="M16 21h3a2 2 0 0 0 2-2v-3"/><path d="M8 21H5a2 2 0 0 1-2-2v-3"/></svg>';

  function el(tag, cls) {
    const d = document.createElement(tag);
    if (cls) d.className = cls;
    return d;
  }

  function formatSize(bytes) {
    if (bytes == null) return "";
    if (bytes < 1024) return `${bytes} B`;
    const units = ["KB", "MB", "GB", "TB"];
    let n = bytes / 1024, i = 0;
    while (n >= 1024 && i < units.length - 1) { n /= 1024; i++; }
    return `${n < 10 ? n.toFixed(1) : Math.round(n)} ${units[i]}`;
  }

  // ── File-type icons (VS Code Seti-style colored SVGs) ────────────────────

  const ICON_FONT = 'font-family="ui-sans-serif, system-ui, -apple-system, \'Segoe UI\', sans-serif"';

  function svgWrap(inner) {
    return '<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 16 16">' + inner + '</svg>';
  }

  function boxIcon(label, bg, fg, fontSize) {
    const size = fontSize || (label.length >= 2 ? 6.5 : 8);
    return svgWrap(
      `<rect x="1" y="2" width="14" height="12" rx="2.2" fill="${bg}"/>` +
      `<text x="8" y="11.3" text-anchor="middle" ${ICON_FONT} font-size="${size}" font-weight="800" fill="${fg || "#fff"}">${label}</text>`
    );
  }

  function glyphIcon(glyph, color, fontSize) {
    return svgWrap(
      `<text x="8" y="12.3" text-anchor="middle" ${ICON_FONT} font-size="${fontSize}" font-weight="800" fill="${color}">${glyph}</text>`
    );
  }

  const ICON_REACT = svgWrap(
    '<g fill="none" stroke="#61dafb" stroke-width="1">' +
    '<ellipse cx="8" cy="8" rx="6.5" ry="2.7"/>' +
    '<ellipse cx="8" cy="8" rx="6.5" ry="2.7" transform="rotate(60 8 8)"/>' +
    '<ellipse cx="8" cy="8" rx="6.5" ry="2.7" transform="rotate(120 8 8)"/>' +
    '<circle cx="8" cy="8" r="1.5" fill="#61dafb" stroke="none"/></g>'
  );

  const ICON_GIT = svgWrap(
    '<g fill="#e87d3e"><circle cx="5" cy="3.6" r="1.7"/><circle cx="11.5" cy="3.6" r="1.7"/><circle cx="5" cy="12.4" r="1.7"/></g>' +
    '<path d="M5 5.6v5" fill="none" stroke="#e87d3e" stroke-width="1.2"/>' +
    '<path d="M11.5 5.6c0 3-6.5 2-6.5 5" fill="none" stroke="#e87d3e" stroke-width="1.2"/>'
  );

  const ICON_RUBY = svgWrap('<path fill="#cc342d" d="M3.2 3h9.6l2.7 3.8L8 14.2.5 6.8z"/>');

  const ICON_LOCK = svgWrap(
    '<rect x="3" y="7" width="10" height="7" rx="1.5" fill="#8a8d94"/>' +
    '<path d="M5.5 7V5.2a2.5 2.5 0 0 1 5 0V7" fill="none" stroke="#8a8d94" stroke-width="1.5"/>'
  );

  const ICON_ZAP = svgWrap('<path fill="#fbc02d" d="M9.5 1.5L3 9h4l-1.5 5.5L13 7H8.5z"/>');

  const ICON_WAVE = svgWrap(
    '<g fill="none" stroke="#38bdf8" stroke-width="1.7" stroke-linecap="round">' +
    '<path d="M1.5 6.5q2.5-3 5 0t5 0t3-1.5"/>' +
    '<path d="M1.5 11q2.5-3 5 0t5 0t3-1.5"/></g>'
  );

  const ICON_DB = svgWrap(
    '<path d="M2.5 4v8.2c0 1.3 2.5 2.3 5.5 2.3s5.5-1 5.5-2.3V4" fill="#e38c00"/>' +
    '<ellipse cx="8" cy="4" rx="5.5" ry="2.3" fill="#f0a830"/>'
  );

  const ICON_MD = svgWrap(
    '<rect x="1" y="2" width="14" height="12" rx="2.2" fill="#519aba"/>' +
    `<text x="8" y="11.3" text-anchor="middle" ${ICON_FONT} font-size="6" font-weight="800" fill="#fff">M↓</text>`
  );

  const ICON_NPM = svgWrap(
    '<rect x="1" y="2" width="14" height="12" rx="2.2" fill="#cb3837"/>' +
    `<text x="8" y="11.5" text-anchor="middle" ${ICON_FONT} font-size="8.5" font-weight="800" fill="#fff">n</text>`
  );

  function imgIcon(color) {
    return svgWrap(
      `<circle cx="5.5" cy="5" r="1.7" fill="${color}" opacity="0.75"/>` +
      `<path d="M2.5 13l3.5-4.5L9 12l2-2.5L13.5 13z" fill="${color}"/>`
    );
  }

  function tableIcon(color) {
    return svgWrap(
      `<g fill="none" stroke="${color}" stroke-width="1.3">` +
      '<rect x="2" y="3" width="12" height="10" rx="1.2"/>' +
      '<path d="M2 6.7h12M2 10.3h12M7.3 3v10"/></g>'
    );
  }

  const ICON_DOC = svgWrap(
    '<path fill="#90a4ae" d="M3.5 1.5h6.2L13 4.8v9.2a1 1 0 0 1-1 1H3.5a1 1 0 0 1-1-1v-11a1 1 0 0 1 1-1z"/>' +
    '<path fill="#c3ccd4" d="M9.7 1.5v3.3H13z"/>'
  );

  const ICON_TEXT = svgWrap(
    '<path fill="#90a4ae" d="M3.5 1.5h6.2L13 4.8v9.2a1 1 0 0 1-1 1H3.5a1 1 0 0 1-1-1v-11a1 1 0 0 1 1-1z"/>' +
    '<path fill="#c3ccd4" d="M9.7 1.5v3.3H13z"/>' +
    '<path d="M4.8 7.5h5.4M4.8 9.9h5.4M4.8 12.3h3.4" stroke="#fff" stroke-width="1.1" stroke-linecap="round"/>'
  );

  const ICON_PDF = svgWrap(
    '<rect x="1" y="1" width="14" height="14" rx="3" fill="#e5383b"/>' +
    `<text x="8" y="10.4" text-anchor="middle" ${ICON_FONT} font-size="5.6" font-weight="700" letter-spacing="-0.2" fill="#fff">PDF</text>`
  );

  // Office-style tile: a lettered square overlapping a tinted page
  function officeIcon(label, color) {
    return svgWrap(
      `<path fill="${color}" opacity="0.35" d="M5.5 1.5h6.2L14.5 4.3v9.7a.9.9 0 0 1-.9.9H5.5a.9.9 0 0 1-.9-.9V2.4a.9.9 0 0 1 .9-.9z"/>` +
      `<rect x="1" y="4" width="9" height="9" rx="1.6" fill="${color}"/>` +
      `<text x="5.5" y="11.1" text-anchor="middle" ${ICON_FONT} font-size="7" font-weight="800" fill="#fff">${label}</text>`
    );
  }

  const ICON_WORD = officeIcon("W", "#2b579a");
  const ICON_EXCEL = officeIcon("X", "#217346");
  const ICON_PPT = officeIcon("P", "#d24726");

  const ICON_VIDEO = svgWrap(
    '<rect x="1.5" y="3" width="13" height="10" rx="2" fill="#5c8ee6"/>' +
    '<path d="m6.5 5.8 4 2.2-4 2.2z" fill="#fff"/>'
  );

  const ICON_AUDIO = svgWrap(
    '<path d="M6.5 3.5v7.2a2.4 2.4 0 1 1-1.2-2.1V5l6-1.5v5.7a2.4 2.4 0 1 1-1.2-2.1V2z" fill="#38a6a5"/>'
  );

  function extOf(name) {
    const n = name.toLowerCase();
    if (n.startsWith(".git")) return "gitfile";
    if (n === ".env" || n.startsWith(".env.")) return "dotenv";
    const i = n.lastIndexOf(".");
    return i > 0 ? n.slice(i + 1) : "";
  }

  const EXT_ICON_MAP = {
    ts: boxIcon("TS", "#3178c6"), mts: boxIcon("TS", "#3178c6"), cts: boxIcon("TS", "#3178c6"),
    tsx: ICON_REACT, jsx: ICON_REACT,
    js: boxIcon("JS", "#f1e05a", "#20240a"), mjs: boxIcon("JS", "#f1e05a", "#20240a"), cjs: boxIcon("JS", "#f1e05a", "#20240a"),
    json: glyphIcon("{}", "#cbcb41", 9), jsonc: glyphIcon("{}", "#cbcb41", 9),
    rb: ICON_RUBY, rake: ICON_RUBY, erb: ICON_RUBY, gemspec: ICON_RUBY,
    py: boxIcon("PY", "#3572a5"),
    go: boxIcon("GO", "#00add8"),
    rs: boxIcon("RS", "#dea584"),
    java: boxIcon("J", "#b07219"), kt: boxIcon("K", "#a97bff"), kts: boxIcon("K", "#a97bff"),
    swift: boxIcon("SW", "#f05138"),
    php: boxIcon("P", "#777bb4"), lua: boxIcon("L", "#4b63c9"), dart: boxIcon("D", "#0175c2"),
    c: boxIcon("C", "#283593"), h: boxIcon("H", "#55606a"),
    cpp: boxIcon("C+", "#f34b7d"), hpp: boxIcon("C+", "#f34b7d"), cc: boxIcon("C+", "#f34b7d"), hh: boxIcon("C+", "#f34b7d"),
    css: glyphIcon("#", "#519aba", 12), less: glyphIcon("#", "#519aba", 12),
    scss: glyphIcon("#", "#c6538c", 12), sass: glyphIcon("#", "#c6538c", 12),
    html: glyphIcon("<>", "#e44d26", 8.5), htm: glyphIcon("<>", "#e44d26", 8.5),
    xml: glyphIcon("<>", "#519aba", 8.5),
    vue: boxIcon("V", "#41b883"), svelte: boxIcon("S", "#ff3e00"),
    md: ICON_MD, mdx: ICON_MD, markdown: ICON_MD,
    yml: glyphIcon("Y", "#a074c4", 12), yaml: glyphIcon("Y", "#a074c4", 12),
    toml: boxIcon("T", "#9c4221"), ini: boxIcon("I", "#9c4221"), conf: boxIcon("C", "#9c4221"), config: boxIcon("C", "#9c4221"),
    sh: glyphIcon("$", "#89e051", 12), bash: glyphIcon("$", "#89e051", 12), zsh: glyphIcon("$", "#89e051", 12), fish: glyphIcon("$", "#89e051", 12),
    ps1: boxIcon("PS", "#2671be"), bat: boxIcon("B", "#6d8086"),
    svg: imgIcon("#ffb13b"),
    png: imgIcon("#a074c4"), jpg: imgIcon("#a074c4"), jpeg: imgIcon("#a074c4"),
    gif: imgIcon("#a074c4"), webp: imgIcon("#a074c4"), ico: imgIcon("#a074c4"), bmp: imgIcon("#a074c4"), avif: imgIcon("#a074c4"),
    mp4: ICON_VIDEO, webm: ICON_VIDEO, mov: ICON_VIDEO, mkv: ICON_VIDEO, avi: ICON_VIDEO,
    mp3: ICON_AUDIO, wav: ICON_AUDIO, ogg: ICON_AUDIO, aac: ICON_AUDIO, flac: ICON_AUDIO, m4a: ICON_AUDIO,
    pdf: ICON_PDF,
    doc: ICON_WORD, docx: ICON_WORD, odt: ICON_WORD, rtf: ICON_WORD, wps: ICON_WORD,
    xls: ICON_EXCEL, xlsx: ICON_EXCEL, ods: ICON_EXCEL, numbers: ICON_EXCEL,
    ppt: ICON_PPT, pptx: ICON_PPT, odp: ICON_PPT, key: ICON_PPT,
    txt: ICON_TEXT, log: ICON_TEXT,
    zip: boxIcon("Z", "#dba15d"), tar: boxIcon("Z", "#dba15d"), gz: boxIcon("Z", "#dba15d"),
    "7z": boxIcon("Z", "#dba15d"), rar: boxIcon("Z", "#dba15d"), dmg: boxIcon("Z", "#dba15d"), iso: boxIcon("Z", "#dba15d"),
    lock: ICON_LOCK,
    sql: ICON_DB,
    csv: tableIcon("#89e051"), tsv: tableIcon("#89e051"),
    ttf: glyphIcon("A", "#d4157f", 12), otf: glyphIcon("A", "#d4157f", 12),
    woff: glyphIcon("A", "#d4157f", 12), woff2: glyphIcon("A", "#d4157f", 12),
    gitfile: ICON_GIT,
    dotenv: boxIcon("E", "#ecd53f", "#3a3000"),
  };

  function fileIconSvg(name) {
    const n = name.toLowerCase();
    if (n === "package.json" || n === "package-lock.json" || n === "npm-shrinkwrap.json") return ICON_NPM;
    if (n.startsWith("vite.config")) return ICON_ZAP;
    if (n.startsWith("tailwind.config")) return ICON_WAVE;
    if (n.startsWith("postcss.config")) return boxIcon("P", "#dd3a0a");
    if (n.startsWith("eslint.config")) return boxIcon("E", "#4b32c3");
    if (n.startsWith("webpack.config")) return boxIcon("W", "#1c78c0");
    if (n.startsWith("next.config")) return boxIcon("N", "#111827");
    if (n === "dockerfile" || n.startsWith("dockerfile.")) return boxIcon("D", "#0db7ed");
    if (n === "gemfile" || n === "rakefile") return ICON_RUBY;
    if (n === "makefile" || n.startsWith("makefile.")) return boxIcon("M", "#6d8086");
    if (n.startsWith("license") || n.startsWith("licence") || n.startsWith("copying")) return ICON_DOC;
    return EXT_ICON_MAP[extOf(name)] || ICON_DOC;
  }


  // ── File tree ───────────────────────────────────────────────────────────

  const treeState = { activePath: null, treeEl: null, indexPromise: null, loadPromise: null };

  function highlightActiveRow() {
    const tree = treeState.treeEl;
    if (!tree) return;
    tree.querySelectorAll(".wt-row.active").forEach((r) => r.classList.remove("active"));
    if (!treeState.activePath) return;
    const row = tree.querySelector(`.wt-row[data-path="${CSS.escape(treeState.activePath)}"]`);
    if (row) {
      row.classList.add("active");
      row.scrollIntoView({ block: "nearest" });
    }
  }

  function setActiveFilePath(path) {
    treeState.activePath = path;
    highlightActiveRow();
  }

  let lastGuidedRow = null;

  function updateIndentGuides(row) {
    const tree = treeState.treeEl;
    if (!tree) return;
    if (row === lastGuidedRow) return;
    lastGuidedRow = row;
    tree.querySelectorAll(".wt-children.guide-on").forEach((c) => c.classList.remove("guide-on"));
    if (!row) return;
    let p = row.parentElement;
    while (p && p !== tree) {
      if (p.classList.contains("wt-children")) p.classList.add("guide-on");
      p = p.parentElement;
    }
  }

  function renderEntries(entries, openFile) {
    const frag = document.createDocumentFragment();
    if (!entries.length) {
      const empty = document.createElement("div");
      empty.className = "wt-empty";
      empty.textContent = t("workspace.empty");
      frag.appendChild(empty);
      return frag;
    }
    for (const entry of entries) frag.appendChild(buildNode(entry, openFile));
    return frag;
  }

  function buildNode(entry, openFile) {
    const node = document.createElement("div");
    node.className = "wt-node";
    node.dataset.type = entry.type;
    node.dataset.path = entry.path;

    const row = document.createElement("div");
    row.className = "wt-row";
    row.title = entry.name;
    row.dataset.path = entry.path;

    const caret = document.createElement("span");
    caret.className = "wt-caret" + (entry.type === "dir" ? "" : " leaf");
    if (entry.type === "dir") caret.innerHTML = ICON_CARET;

    const icon = document.createElement("span");
    icon.className = "wt-icon";
    if (entry.type === "dir") {
      icon.innerHTML = ICON_FOLDER;
    } else {
      icon.innerHTML = fileIconSvg(entry.name);
    }

    const name = document.createElement("span");
    name.className = "wt-name";
    name.textContent = entry.name;

    row.appendChild(caret);
    row.appendChild(icon);
    row.appendChild(name);

    if (entry.type === "file") {
      const size = document.createElement("span");
      size.className = "wt-size";
      size.textContent = formatSize(entry.size);
      row.appendChild(size);
    }

    node.appendChild(row);

    if (entry.type === "dir") {
      const children = document.createElement("div");
      children.className = "wt-children";
      children.style.display = "none";
      node.appendChild(children);
      row.addEventListener("click", () => toggleDir(entry, caret, children, icon, openFile));
    } else {
      row.draggable = true;
      row.addEventListener("dragstart", (e) => {
        if (!e.dataTransfer || typeof Composer === "undefined" ||
            typeof Composer.beginWorkspaceFileDrag !== "function") {
          e.preventDefault();
          return;
        }
        const started = Composer.beginWorkspaceFileDrag(e.dataTransfer, chatAttachment(entry));
        if (!started) e.preventDefault();
      });
      row.addEventListener("click", () => openFile(entry));
    }

    row.addEventListener("contextmenu", (e) => {
      e.preventDefault();
      showContextMenu(e, entry);
    });

    return node;
  }

  function showContextMenu(e, entry) {
    closeContextMenu();

    const downloadItem = entry.type === "file" ? `
      <div class="session-actions-menu-item" data-action="download">
        <span class="session-actions-menu-icon">${ICON_DOWNLOAD}</span>
        <span class="session-actions-menu-label">${t("workspace.download")}</span>
      </div>` : "";

    const addToChatItem = entry.type === "file" ? `
      <div class="session-actions-menu-item" data-action="addtochat">
        <span class="session-actions-menu-icon">${ICON_ADD_TO_CHAT}</span>
        <span class="session-actions-menu-label">${t("workspace.addToChat")}</span>
      </div>` : "";

    const openWithItem = entry.type === "file" ? `
      <div class="session-actions-menu-item session-actions-menu-item--has-submenu" data-action="openwith">
        <span class="session-actions-menu-icon">${ICON_OPEN_WITH}</span>
        <span class="session-actions-menu-label">${t("workspace.openWithMenu")}</span>
        <span class="session-actions-menu-arrow">${ICON_CHEVRON_RIGHT}</span>
      </div>` : "";

    const menu = document.createElement("div");
    menu.className = "wt-context-menu session-context-menu";
    menu.innerHTML = `
      ${addToChatItem}
      ${openWithItem}
      <div class="session-actions-menu-item" data-action="reveal">
        <span class="session-actions-menu-icon">${ICON_FOLDER}</span>
        <span class="session-actions-menu-label">${t("workspace.revealInFinder")}</span>
      </div>
      <div class="session-actions-menu-item" data-action="copypath">
        <span class="session-actions-menu-icon">${ICON_COPY}</span>
        <span class="session-actions-menu-label">${t("workspace.copyPath")}</span>
      </div>
      <div class="session-actions-menu-item" data-action="copyrelpath">
        <span class="session-actions-menu-icon">${ICON_COPY_REL_PATH}</span>
        <span class="session-actions-menu-label">${t("workspace.copyRelPath")}</span>
      </div>
      ${downloadItem}
    `;

    document.body.appendChild(menu);
    menu.addEventListener("contextmenu", (ev) => ev.preventDefault());
    menu.style.position = "fixed";
    menu.style.top = e.clientY + "px";
    menu.style.left = e.clientX + "px";
    requestAnimationFrame(() => {
      const r = menu.getBoundingClientRect();
      if (r.right > window.innerWidth)   menu.style.left = (window.innerWidth - r.width - 8) + "px";
      if (r.bottom > window.innerHeight) menu.style.top  = (window.innerHeight - r.height - 8) + "px";
    });

    if (entry.type === "file") {
      const row = menu.querySelector('[data-action="openwith"]');
      if (row) OpenWith.mount(row, entry, { menu: menu });
    }

    menu.addEventListener("click", async (ev) => {
      const item = ev.target.closest(".session-actions-menu-item");
      if (!item) return;
      closeContextMenu();
      if (item.dataset.action === "reveal")    await revealFile(entry);
      if (item.dataset.action === "download")  await downloadFile(entry);
      if (item.dataset.action === "copypath")    copyPath(entry);
      if (item.dataset.action === "copyrelpath") copyRelPath(entry);
      if (item.dataset.action === "addtochat")   addToChat(entry);
    });

    setTimeout(() => {
      document.addEventListener("click", closeContextMenu, { once: true });
    }, 0);
  }

  function closeContextMenu() {
    const existing = document.querySelector(".wt-context-menu");
    if (existing) existing.remove();
  }

  function showOpenWithMenu(anchorBtn, entry) {
    // Clicking the same chevron again toggles the menu closed instead of
    // tearing it down and rebuilding it (which made it flicker).
    const wasOpen = !!document.querySelector(".wv-open-menu");
    closeOpenWithMenu();
    if (wasOpen) return;

    const menu = el("div", "wt-context-menu session-context-menu wv-open-menu");
    const appendAction = (iconSvg, label, onClick) => {
      const item = el("div", "session-actions-menu-item");
      const iconEl = el("span", "session-actions-menu-icon");
      iconEl.innerHTML = iconSvg;
      const labelEl = el("span", "session-actions-menu-label");
      labelEl.textContent = label;
      item.appendChild(iconEl);
      item.appendChild(labelEl);
      item.addEventListener("click", () => {
        closeOpenWithMenu();
        onClick();
      });
      menu.appendChild(item);
    };
    const loadingRow = OpenWith.loadingRow("session-actions-menu");
    const loadingSeparator = el("div", "wv-open-menu-separator");
    menu.appendChild(loadingRow);
    menu.appendChild(loadingSeparator);
    appendAction(ICON_FOLDER, t("workspace.revealInFinder"), () => revealFile(entry));
    appendAction(ICON_DOWNLOAD, t("workspace.download"), () => downloadFile(entry));

    document.body.appendChild(menu);
    menu.addEventListener("contextmenu", (ev) => ev.preventDefault());
    menu.style.position = "fixed";
    const fitMenu = () => {
      const r = anchorBtn.getBoundingClientRect();
      const mr = menu.getBoundingClientRect();
      if (mr.right > window.innerWidth - 8) {
        menu.style.left = "auto";
        menu.style.right = "8px";
      }
      if (mr.bottom > window.innerHeight - 8) {
        menu.style.top = (Math.max(8, r.top - mr.height - 4)) + "px";
      }
    };
    const r = anchorBtn.getBoundingClientRect();
    menu.style.top = (r.bottom + 4) + "px";
    menu.style.left = r.left + "px";
    requestAnimationFrame(fitMenu);

    setTimeout(() => {
      document.addEventListener("click", closeOpenWithMenu, { once: true });
    }, 0);

    OpenWith.appRows(entry, (app) => {
      closeOpenWithMenu();
      Workspace.openWithApp(entry, app.path).catch((err) => {
        console.error("open_with failed:", err);
        Modal.toast(t("workspace.openWithFailed") + ": " + err.message, "error");
      });
    }, { base: "session-actions-menu" }).then((rows) => {
      if (!document.body.contains(menu)) return;
      rows.forEach((node) => menu.insertBefore(node, loadingRow));
      loadingRow.remove();
      // No app claims this type: keep just reveal/download, as before.
      if (!rows.length) loadingSeparator.remove();
      fitMenu();
    }).catch(() => {
      loadingRow.remove();
      loadingSeparator.remove();
    });
  }

  function closeOpenWithMenu() {
    const existing = document.querySelector(".wv-open-menu");
    if (existing) existing.remove();
  }

  async function copyPath(entry) {
    const fallback = Workspace.state.workingDir.replace(/\/+$/, "") + "/" + entry.path.replace(/^\/+/, "");
    let target = fallback;
    try {
      target = await Workspace.displayPath(entry);
    } catch (err) {
      target = fallback;
    }
    navigator.clipboard.writeText(target).then(() => {
      Modal.toast(target, "info");
    });
  }

  function copyRelPath(entry) {
    navigator.clipboard.writeText(entry.path).then(() => {
      Modal.toast(entry.path, "info");
    });
  }

  async function revealFile(entry) {
    try {
      await Workspace.revealFile(entry);
    } catch (err) {
      console.error("reveal failed:", err);
      if (typeof Modal !== "undefined") Modal.toast(t("workspace.revealFailed"), "error");
    }
  }

  function chatAttachment(entry) {
    return {
      type: "file",
      name: entry.name,
      path: Workspace.absPath(entry.path),
      size: entry.size,
    };
  }

  // Hand the file to the composer, which stages it and focuses the input. The
  // absolute path is what the agent ultimately reads, so resolve it here where
  // the session's working directory is known.
  function addToChat(entry) {
    if (typeof Sessions === "undefined" || typeof Sessions.attachWorkspaceFile !== "function") {
      console.error("add to chat failed: Sessions.attachWorkspaceFile is unavailable");
      return;
    }
    Sessions.attachWorkspaceFile(chatAttachment(entry));
  }

  async function toggleDir(entry, caret, children, iconEl, openFile) {
    const isOpen = caret.classList.contains("open");
    if (isOpen) {
      caret.classList.remove("open");
      children.style.display = "none";
      if (iconEl) iconEl.innerHTML = ICON_FOLDER;
      return;
    }
    caret.classList.add("open");
    children.style.display = "";
    if (iconEl) iconEl.innerHTML = ICON_FOLDER_OPEN;
    if (children.dataset.loaded === "1") return;

    children.innerHTML = `<div class="wt-loading">${t("workspace.loading")}</div>`;
    try {
      const entries = await Workspace.fetchEntries(entry.path);
      children.innerHTML = "";
      children.appendChild(renderEntries(entries, openFile));
      children.dataset.loaded = "1";
      highlightActiveRow();
    } catch (err) {
      console.error("workspace load failed:", err);
      children.replaceChildren();
      renderLoadError(children, err);
    }
  }

  async function downloadFile(entry) {
    try {
      const blob = await Workspace.fetchFileBlob(entry);
      const url = URL.createObjectURL(blob);
      const a = document.createElement("a");
      a.href = url;
      a.download = entry.name;
      document.body.appendChild(a);
      a.click();
      a.remove();
      URL.revokeObjectURL(url);
    } catch (err) {
      console.error("download failed:", err);
      if (typeof Modal !== "undefined") Modal.toast(t("workspace.downloadFailed"), "error");
    }
  }

  // A session outlives its working dir all the time (deleted temp clone,
  // removed workspace, renamed folder). The API flags that case with a code;
  // "Failed to load files" alone leaves the user with nothing to act on, so
  // name the cause and offer the folder picker the status bar already owns.
  function isDirGone(err) {
    const code = err && err.code;
    return code === "working_dir_missing" || code === "directory_missing";
  }

  function renderLoadError(container, err) {
    if (!isDirGone(err)) {
      container.innerHTML = `<div class="wt-error">${t("workspace.error")}</div>`;
      return;
    }
    const workingDirGone = err.code === "working_dir_missing";
    const card = el("div", "wt-error-card");
    const title = el("div", "wt-error-card-title");
    title.textContent = t(workingDirGone ? "workspace.dirMissingTitle" : "workspace.dirGoneTitle");
    const desc = el("div", "wt-error-card-desc");
    desc.textContent = t(workingDirGone ? "workspace.dirMissingDesc" : "workspace.dirGoneDesc");
    card.appendChild(title);
    card.appendChild(desc);

    if (workingDirGone) {
      const fullPath = Workspace.state.workingDir || "";
      const pathEl = el("div", "wt-error-card-path");
      // A full path in a 168px-wide pane hides the segment that differs from
      // other checkouts, which is the one worth reading.
      pathEl.textContent = fullPath.length > 44 ? `…${fullPath.slice(-43)}` : fullPath;
      pathEl.title = fullPath;
      card.appendChild(pathEl);

      const action = el("button", "btn-card-grid-action wt-error-card-action");
      action.type = "button";
      action.textContent = t("workspace.dirMissingAction");
      // Reuse the status-bar picker's click: it owns the dialog, the PATCH and
      // the "this folder no longer exists" wording for a missing bound path.
      action.addEventListener("click", () => {
        const statusBarDir = document.getElementById("sib-dir");
        if (statusBarDir) statusBarDir.click();
      });
      card.appendChild(action);
    }
    container.replaceChildren(card);
  }

  async function loadRoot(tree, openFile, opts) {
    if (!tree || !Workspace.state.hasSession()) return;
    // A different working dir (session switch) shares no history with what is
    // on screen, so drop it instead of reconciling against it.
    if (opts && opts.reset) tree.replaceChildren();
    const firstLoad = tree.children.length === 0;
    // Only the very first listing needs a placeholder: a reload that runs every
    // time the agent finishes keeps the tree on screen (and reconciled in
    // place, see reconcileEntries) so the column never blanks or jumps.
    if (firstLoad) tree.innerHTML = `<div class="wt-loading">${t("workspace.loading")}</div>`;
    let entries;
    try {
      entries = await Workspace.fetchEntries("");
    } catch (err) {
      console.error("workspace load failed:", err);
      // Rows that stay on screen after the dir disappeared claim files exist
      // where they don't; a transient failure keeps the listing it already has.
      if (firstLoad || isDirGone(err)) renderLoadError(tree, err);
      return false;
    }
    reconcileEntries(tree, entries, openFile);
    await refreshLoadedDirs(tree, openFile);
    return true;
  }

  // Update `container` to show `entries` without rebuilding what is already
  // there: a node whose path survived is moved into place and kept, so an
  // expanded folder keeps its children, its height and the scroll position.
  // Replacing the whole listing instead collapsed every folder and blanked the
  // panel for a frame — the flicker users saw on the right column.
  function reconcileEntries(container, entries, openFile) {
    const stale = new Map();
    for (const node of Array.from(container.children)) {
      const row = node.querySelector(".wt-row");
      // A "loading"/"error" placeholder or the "nothing here" row carries no
      // path, so it can never be reused — drop it before filling the container.
      if (node.dataset.type && row && row.dataset.path) stale.set(row.dataset.path, node);
      else node.remove();
    }

    let anchor = container.firstChild;
    for (const entry of entries) {
      let node = stale.get(entry.path);
      if (node && node.dataset.type !== entry.type) {
        node.remove();
        node = null;
      }
      if (node) stale.delete(entry.path);
      else node = buildNode(entry, openFile);
      updateNode(node, entry);
      if (anchor === node) anchor = node.nextSibling;
      else container.insertBefore(node, anchor);
    }
    for (const node of stale.values()) node.remove();
    // An empty directory still needs its "nothing here" row.
    if (!entries.length) container.appendChild(renderEntries([], openFile));
  }

  // A kept file row may point at a file the agent just rewrote.
  function updateNode(node, entry) {
    if (entry.type !== "file") return;
    const size = node.querySelector(".wt-size");
    if (size) size.textContent = formatSize(entry.size);
  }

  // Refresh the folders that are open and already loaded, so files the agent
  // added inside them show up without the user collapsing anything.
  async function refreshLoadedDirs(container, openFile) {
    for (const node of Array.from(container.children)) {
      const children = node.querySelector(".wt-children");
      if (!children) continue;
      const caret = node.querySelector(".wt-caret");
      const open = caret && caret.classList.contains("open");
      if (open && children.dataset.loaded === "1") {
        try {
          const entries = await Workspace.fetchEntries(node.dataset.path);
          reconcileEntries(children, entries, openFile);
        } catch (err) {
          console.error("workspace load failed:", err);
        }
      }
      await refreshLoadedDirs(children, openFile);
    }
  }

  // Reveal a path in the tree: expand every parent folder on the way down and
  // mark the file's row active, so a file opened from a chat link shows where it
  // lives instead of staying hidden inside a collapsed folder. A level's rows
  // only exist once its parent has been fetched, so the walk is sequential.
  // Returns whether the file's row ended up in the tree.
  async function revealTreePath(relPath) {
    const tree = treeState.treeEl;
    if (!tree || !relPath) return false;
    // Files outside the working dir have no row to reveal.
    if (relPath.startsWith("/") || relPath.startsWith("~") || /^[A-Za-z]:/.test(relPath)) return false;
    if (treeState.loadPromise) await treeState.loadPromise;

    const parts = relPath.split("/").filter(Boolean);
    for (let depth = 0; depth < parts.length - 1; depth++) {
      const dirPath = parts.slice(0, depth + 1).join("/");
      const row = tree.querySelector(`.wt-row[data-path="${CSS.escape(dirPath)}"]`);
      const children = row && row.parentElement ? row.parentElement.querySelector(".wt-children") : null;
      if (!children) return false;
      const caret = row.querySelector(".wt-caret");
      if (!caret || caret.classList.contains("open")) continue;
      await toggleDir(
        { name: parts[depth], path: dirPath, type: "dir" },
        caret,
        children,
        row.querySelector(".wt-icon"),
        _activeViewer && _activeViewer.openTab
      );
    }
    setActiveFilePath(relPath);
    return !!tree.querySelector(`.wt-row[data-path="${CSS.escape(relPath)}"]`);
  }

  // ── Inline tabbed viewer ────────────────────────────────────────────────

  const VIEWER_ASIDE_WIDTH = 700;

  // Open files outlive a reload: the strip is rebuilt from a per-session record
  // in localStorage, so refreshing the page (or coming back to a session) lands
  // on the same files. Paths only — every tab body is fetched from disk again.
  // The record also remembers whether the file tree was toggled away.
  const OPEN_TABS_KEY = "clacky.workspace.openTabs";
  const OPEN_TABS_MAX_SESSIONS = 12;

  function readOpenTabs() {
    try {
      const raw = localStorage.getItem(OPEN_TABS_KEY);
      const data = raw ? JSON.parse(raw) : null;
      return data && typeof data === "object" ? data : {};
    } catch (_e) {
      return {};
    }
  }

  // Least-recently-used sessions are dropped so a long-lived browser does not
  // keep a list for every session it has ever opened.
  function writeOpenTabs(data) {
    const ids = Object.keys(data);
    if (ids.length > OPEN_TABS_MAX_SESSIONS) {
      ids.sort((a, b) => ((data[b] && data[b].ts) || 0) - ((data[a] && data[a].ts) || 0));
      ids.slice(OPEN_TABS_MAX_SESSIONS).forEach((id) => { delete data[id]; });
    }
    try { localStorage.setItem(OPEN_TABS_KEY, JSON.stringify(data)); } catch (_e) { /* quota / private mode */ }
  }

  // Tabs are paths under the working dir. Once that dir changes the record
  // would reopen files from the old root, so it is dropped rather than left
  // for restoreOpenTabs to fail on one path at a time.
  function forgetOpenTabs(sessionId) {
    if (!sessionId) return;
    const data = readOpenTabs();
    if (!(sessionId in data)) return;
    delete data[sessionId];
    writeOpenTabs(data);
  }

  // Reopen what this session had on screen before the reload. A path that no
  // longer opens is skipped without a message: the record is a convenience, not
  // a promise that the file is still there.
  async function restoreOpenTabs(viewer) {
    const sessionId = Workspace.state.sessionId;
    const saved = sessionId ? readOpenTabs()[sessionId] : null;
    if (!saved || !Array.isArray(saved.tabs)) return;
    const paths = saved.tabs.filter((path) => typeof path === "string" && path);
    if (!paths.length) return;
    viewer.beginRestore(saved);
    for (const path of paths) {
      if (_activeViewer !== viewer || Workspace.state.sessionId !== sessionId) return;
      await viewer.openTab(toEntry(path), { silent: true });
    }
    if (_activeViewer !== viewer || Workspace.state.sessionId !== sessionId) return;
    viewer.finishRestore();
  }

  // Active viewer instance (one per mounted Files tab). Kept at module level
  // so openFile() — called from chat file:// link clicks — can reach the
  // viewer without waiting for a DOM query or a custom event round-trip.
  let _activeViewer = null;
  // Unsubscriber for the active mount's refresh listeners. The aside can
  // re-mount the Files tab without running the previous teardown (new-session
  // page / same-session re-render), so the next mount releases these first to
  // avoid stacking duplicate reloads.
  let _activeOff = null;

  // Binary formats the viewer cannot render are handed straight to the OS
  // default application, so clicking a .docx link opens Word instead of parking
  // the user on a "can't preview this" page with a button they still have to
  // press. Extensions the system would run or mount rather than display stay
  // behind the fallback page: clicking a link is not consent to run a program.
  const NO_AUTO_OPEN_EXTS = new Set([
    "exe", "msi", "dmg", "iso", "jar", "war", "app", "command",
    "sh", "bash", "zsh", "bat", "cmd", "ps1", "scpt", "workflow",
    "so", "dylib", "dll", "class", "pyc", "bin", "wasm",
  ]);

  // Only reached for entries CodeEditor classified as binary, so an extension
  // missing here means the OS opens it in a viewer rather than running it.
  function autoOpenWithSystem(filename) {
    const ext = (filename || "").split(".").pop().toLowerCase();
    return !!ext && !NO_AUTO_OPEN_EXTS.has(ext);
  }

  function withCacheBuster(url) {
    if (!url) return url;
    const clean = url.replace(/([?&])_v=\d+(&|$)/, (_m, p1, p2) => (p2 ? p1 : "")).replace(/[?&]$/, "");
    return clean + (clean.includes("?") ? "&" : "?") + "_v=" + Date.now();
  }

  function createViewer(onTabsChanged, onTreeHidden, onShowMobileTree) {
    const tabs = [];
    let activeId = null;
    let treeHidden = false;
    // Set while tabs are being dropped wholesale (working dir changed): the
    // strip that remains is not this session's state, so writing it back would
    // erase a record the session still owns.
    let skipPersist = false;
    // Set while saved tabs are being reopened: the panel already has its
    // open-file layout, and the partial strip must not overwrite the record.
    let restoring = false;
    let restoreActiveId = null;
    // Saved paths that failed for a reason other than the file being gone. They
    // stay in the record so the next reload tries them again.
    let unopenedPaths = [];
    let disposed = false;
    let releaseAsideWidth = null;
    const notify = () => {
      if (onTabsChanged) onTabsChanged({ hasFiles: restoring || tabs.length > 0, activeId });
      persistTabs();
    };

    // Derived from the strip rather than patched in place, so closing the last
    // tab forgets the session instead of leaving a stale list behind. Binary
    // tabs stay out: reopening one is a request to launch an external
    // application, which a page reload must not do on its own.
    function persistTabs() {
      if (skipPersist) return;
      if (restoring) return;
      const sessionId = Workspace.state.sessionId;
      if (!sessionId) return;
      const data = readOpenTabs();
      const paths = tabs.filter((x) => x.kind !== "binary").map((x) => x.entry.path).concat(unopenedPaths);
      if (!paths.length) {
        delete data[sessionId];
      } else {
        const active = tabs.find((x) => x.id === activeId);
        data[sessionId] = {
          tabs: paths,
          active: active && active.kind !== "binary" ? active.entry.path : paths[paths.length - 1],
          hidden: treeHidden,
          ts: Date.now(),
        };
      }
      writeOpenTabs(data);
    }

    function ensureAsideWidth() {
      if (releaseAsideWidth || !window.Clacky || !Clacky.Aside || !Clacky.Aside.requestWidth) return;
      releaseAsideWidth = Clacky.Aside.requestWidth(VIEWER_ASIDE_WIDTH);
    }

    function restoreAsideWidth(opts) {
      if (!releaseAsideWidth) return;
      const release = releaseAsideWidth;
      releaseAsideWidth = null;
      release(opts);
    }

    const root = el("div", "wv-viewer");

    const tabbar = el("div", "wv-tabbar");
    const tabsEl = el("div", "wv-tabs");
    tabsEl.setAttribute("role", "tablist");
    const actionsEl = el("div", "wv-actions");

    const content = el("div", "wv-content");

    // `key` is the i18n lookup so a language switch can rewrite the hint
    // after the toolbar has already been built.
    function actionBtn(icon, key, cls) {
      const btn = el("button", "wv-action" + (cls ? " " + cls : ""));
      btn.type = "button";
      btn.setAttribute("data-tooltip", t(key));
      btn.setAttribute("data-i18n-tooltip", key);
      btn.setAttribute("aria-label", t(key));
      btn.innerHTML = icon;
      return btn;
    }

    // Strip the shared tooltip from a button that is self-describing on its
    // own (visible label, or a glyph right next to one).
    function dropTooltip(btn) {
      btn.removeAttribute("data-tooltip");
      btn.removeAttribute("data-i18n-tooltip");
      return btn;
    }

    const toggleTreeBtn = actionBtn(ICON_TREE, "workspace.toggleTree");
    toggleTreeBtn.classList.add("wv-toggle-tree", "active");
    toggleTreeBtn.addEventListener("click", () => {
      setTreeHidden(!treeHidden);
    });

    // The tree is the only thing left once the last tab closes. Keeping it
    // hidden there would blank the panel with no visible control to restore it,
    // so an empty tab strip always wins over the user's earlier toggle.
    function setTreeHidden(hidden) {
      treeHidden = tabs.length === 0 && !restoring ? false : !!hidden;
      if (onTreeHidden) onTreeHidden(treeHidden);
      toggleTreeBtn.classList.toggle("active", !treeHidden);
      persistTabs();
    }

    // Lay the panel out for the saved tabs before their contents arrive.
    // Waiting for the first file painted a full-width tree that then shrank
    // while the aside grew — the flicker users saw on every page reload.
    function beginRestore(saved) {
      restoring = true;
      restoreActiveId = saved.active;
      unopenedPaths = [];
      setTreeHidden(saved.hidden);
      updateActions();
      notify();
      // The host applies the session's stored aside width right after mounting
      // the panels. A microtask runs once that is done but before the paint, so
      // the request is neither overwritten nor visible as a second step.
      Promise.resolve().then(() => { if (restoring) ensureAsideWidth(); });
    }

    // Files that are gone are dropped from the record here; when none opened,
    // the panel falls back to the plain tree. A read that merely failed (a quick
    // second reload aborts it) says nothing about the file, so the record is
    // then left exactly as it was.
    function finishRestore() {
      if (!restoring) return;
      restoring = false;
      skipPersist = unopenedPaths.length > 0;
      if (tabs.length === 0) {
        restoreAsideWidth();
        setTreeHidden(false);
      } else if (activeId === null) {
        activate(tabs[tabs.length - 1].id);
      }
      notify();
      skipPersist = false;
    }

    const mobileBackBtn = actionBtn(ICON_ARROW_LEFT, "workspace.backToFiles", "wv-mobile-back");
    mobileBackBtn.addEventListener("click", () => {
      if (onShowMobileTree) onShowMobileTree();
    });

    const previewBtn  = actionBtn(ICON_EYE, "workspace.preview");
    const splitBtn    = actionBtn(ICON_COLUMNS, "workspace.splitPreview");
    const copyBtn     = actionBtn(ICON_COPY, "workspace.copyContent");
    const saveBtn     = actionBtn(ICON_SAVE, "modal.save");

    // Split button shown for binary (non-previewable) tabs: text part opens
    // with the OS default app, the chevron opens the "open with" dropdown.
    // Both halves are self-describing, so they get no tooltip — only a
    // screen-reader label, which is updated once the default app is known.
    const openGroup = el("div", "wv-action-group");
    const openMainBtn = el("button", "wv-action wv-action--open");
    openMainBtn.type = "button";
    const setOpenLabel = (label) => {
      openMainBtn.setAttribute("aria-label", label);
    };
    setOpenLabel(t("workspace.openDefault"));
    const openIconEl = el("span", "wv-main-app-icon");
    openIconEl.innerHTML = ICON_EXTERNAL;
    const openLabel = el("span");
    openLabel.textContent = t("workspace.open");
    openMainBtn.appendChild(openIconEl);
    openMainBtn.appendChild(openLabel);
    openMainBtn.addEventListener("click", async () => {
      const tab = activeTab();
      if (!tab) return;
      await openWithSystem(tab.entry);
    });
    const openArrowBtn = actionBtn(ICON_CHEVRON_DOWN, "workspace.openWithMenu");
    dropTooltip(openArrowBtn);
    openArrowBtn.addEventListener("click", (e) => {
      e.stopPropagation();
      const tab = activeTab();
      if (!tab) return;
      showOpenWithMenu(openArrowBtn, tab.entry);
    });
    openGroup.appendChild(openMainBtn);
    openGroup.appendChild(openArrowBtn);

    actionsEl.appendChild(toggleTreeBtn);
    actionsEl.appendChild(previewBtn);
    actionsEl.appendChild(splitBtn);
    actionsEl.appendChild(copyBtn);
    actionsEl.appendChild(openGroup);
    actionsEl.appendChild(saveBtn);

    tabbar.appendChild(mobileBackBtn);
    tabbar.appendChild(tabsEl);
    tabbar.appendChild(actionsEl);

    root.appendChild(tabbar);
    root.appendChild(content);

    const activeTab = () => tabs.find((x) => x.id === activeId) || null;

    // Hand a file to the OS default application. Returns whether it worked so
    // callers can decide what to tell the user.
    async function openWithSystem(entry) {
      try {
        await Workspace.openWithDefault(entry);
        return true;
      } catch (err) {
        console.error("open failed:", err);
        Modal.toast(t("workspace.openWithFailed") + ": " + err.message, "error");
        return false;
      }
    }

    function rebuildTabbar() {
      tabsEl.replaceChildren();
      tabs.forEach((tab) => {
        const btn = el("button", "wv-tab" + (tab.id === activeId ? " active" : ""));
        btn.type = "button";
        btn.title = tab.entry.path;
        btn.setAttribute("role", "tab");

        const label = el("span", "wv-tab-label");
        label.textContent = tab.entry.name;

        const dot = el("span", "wv-tab-dot");
        dot.style.display = tab.dirty ? "" : "none";

        const close = el("span", "wv-tab-close");
        close.innerHTML = ICON_CLOSE;
        close.setAttribute("data-tooltip", t("workspace.closeTab"));
        close.setAttribute("data-i18n-tooltip", "workspace.closeTab");

        btn.appendChild(label);
        btn.appendChild(dot);
        btn.appendChild(close);

        btn.addEventListener("click", (e) => {
          if (e.target.closest(".wv-tab-close")) return;
          activate(tab.id);
          if (!tab.dirty) reloadTab(tab);
        });
        close.addEventListener("click", (e) => {
          e.stopPropagation();
          closeTab(tab.id);
        });
        btn.addEventListener("auxclick", (e) => {
          if (e.button === 1) closeTab(tab.id);
        });
        btn.addEventListener("contextmenu", (e) => {
          e.preventDefault();
          showTabContextMenu(e, tab);
        });

        tabsEl.appendChild(btn);
      });
    }

    function updateActions() {
      const tab = activeTab();
      openGroup.style.display     = tab ? "" : "none";
      previewBtn.style.display  = tab && tab.kind === "text" && tab.isMd ? "" : "none";
      splitBtn.style.display    = tab && tab.kind === "text" && tab.isMd ? "" : "none";
      copyBtn.style.display     = tab && tab.kind === "text" ? "" : "none";
      saveBtn.style.display     = tab && tab.kind === "text" ? "" : "none";
      previewBtn.classList.toggle("active", !!(tab && tab.previewMode));
      splitBtn.classList.toggle("active", !!(tab && tab.splitMode));
      saveBtn.classList.toggle("dirty", !!(tab && tab.dirty));
      refreshOpenIcon();
    }

    // Swap the main "Open" button icon to the default app's logo (asynchronous;
    // falls back to the generic external-link icon). Guarded by tab id so a
    // slow response never clobbers a newer tab.
    let _openIconTabId = null;
    function refreshOpenIcon() {
      const tab = activeTab();
      if (tab && tab.id === _openIconTabId) return;
      _openIconTabId = tab ? tab.id : null;
      openIconEl.innerHTML = ICON_EXTERNAL;
      setOpenLabel(t("workspace.openDefault"));
      if (!tab) return;
      Workspace.fetchDefaultApp(tab.entry).then((app) => {
        if (!app || _openIconTabId !== tab.id) return;
        const img = document.createElement("img");
        img.alt = "";
        img.src = "/api/app-icon?path=" + encodeURIComponent(app.path);
        img.addEventListener("error", () => {
          if (_openIconTabId === tab.id) openIconEl.innerHTML = ICON_EXTERNAL;
        });
        openIconEl.replaceChildren(img);
        setOpenLabel(t("workspace.openWith", { app: app.name }));
      }).catch(() => { /* keep generic icon */ });
    }

    function activate(id) {
      // A restored record can name a file that never opened; dropping the id
      // keeps the strip from going fully inactive.
      if (id != null && !tabs.some((x) => x.id === id)) return;
      activeId = id;
      tabs.forEach((tab) => {
        const active = tab.id === id;
        tab.el.classList.toggle("active", active);
        if (!active && tab.mediaEl) tab.mediaEl.pause();
      });
      rebuildTabbar();
      updateActions();
      notify();
      const tab = activeTab();
      if (tab && tab.editor) {
        setTimeout(() => {
          tab.editor.view.focus();
          tab.editor.view.requestMeasure();
        }, 0);
      }
    }

    function disposeTab(tab) {
      if (tab.editor) tab.editor.destroy();
      if (tab.zoomController) tab.zoomController.destroy();
      if (tab.imageUrl) URL.revokeObjectURL(tab.imageUrl);
      if (tab.mediaEl) {
        tab.mediaEl.pause();
        tab.mediaEl.removeAttribute("src");
        tab.mediaEl.load();
      }
      tab.el.remove();
    }

    async function closeTab(id) {
      const idx = tabs.findIndex((x) => x.id === id);
      if (idx < 0) return;
      const tab = tabs[idx];
      if (tab.dirty) {
        const ok = await Modal.confirm(t("workspace.dirtyCloseConfirm"));
        if (!ok) return;
      }
      disposeTab(tab);
      tabs.splice(idx, 1);
      if (tabs.length === 0) unopenedPaths = [];
      if (activeId === id) {
        const next = tabs[Math.min(idx, tabs.length - 1)];
        activate(next ? next.id : null);
      } else {
        rebuildTabbar();
      }
      if (tabs.length === 0) {
        restoreAsideWidth({ forget: true });
        setTreeHidden(false);
      }
      notify();
    }

    // Closing several tabs at once is one gesture, so ask once for the whole
    // batch instead of once per unsaved file. The active tab only moves when it
    // was part of the batch.
    async function closeTabs(doomed) {
      if (!doomed.length) return;
      const dirtyCount = doomed.filter((x) => x.dirty).length;
      if (dirtyCount > 0) {
        const ok = await Modal.confirm(t("workspace.dirtyCloseBatchConfirm", { count: dirtyCount }));
        if (!ok) return;
      }
      const doomedIds = doomed.map((x) => x.id);
      doomed.forEach(disposeTab);
      for (let i = tabs.length - 1; i >= 0; i--) {
        if (doomedIds.indexOf(tabs[i].id) >= 0) tabs.splice(i, 1);
      }
      if (tabs.length === 0) unopenedPaths = [];
      const nextId = doomedIds.indexOf(activeId) >= 0
        ? (tabs.length ? tabs[tabs.length - 1].id : null)
        : activeId;
      activate(nextId);
      if (tabs.length === 0) {
        restoreAsideWidth({ forget: true });
        setTreeHidden(false);
      }
    }

    // Every tab points at a file under the working dir, so a dir switch leaves
    // nothing that could still open. Dropped without the unsaved-edit prompt:
    // that question is about closing a file, not about the whole root moving.
    function reset() {
      skipPersist = true;
      restoring = false;
      unopenedPaths = [];
      tabs.splice(0).forEach(disposeTab);
      activate(null);
      restoreAsideWidth();
      setTreeHidden(false);
      skipPersist = false;
    }

    function closeAllTabs() {
      return closeTabs(tabs.slice());
    }

    function closeOtherTabs(tab) {
      return closeTabs(tabs.filter((x) => x.id !== tab.id));
    }

    function closeTabsToTheRight(tab) {
      return closeTabs(tabs.slice(tabs.findIndex((x) => x.id === tab.id) + 1));
    }

    // Right-click on a tab. The file actions are the ones the tree already
    // offers for the same entry; closing is the tab's own, so the menu is the
    // only place it can also act on tabs the pointer is not hovering.
    function showTabContextMenu(e, tab) {
      closeContextMenu();
      const entry = tab.entry;
      // "Close to the Right" has nothing to act on when the tab is the last one;
      // keep the entry in place so the menu does not shift, but grey it out.
      const hasTabsToTheRight = tabs.indexOf(tab) < tabs.length - 1;

      const menu = document.createElement("div");
      menu.className = "wt-context-menu session-context-menu";
      menu.innerHTML = `
        <div class="session-actions-menu-item" data-action="closetab">
          <span class="session-actions-menu-icon">${ICON_CLOSE_MD}</span>
          <span class="session-actions-menu-label">${t("workspace.closeTab")}</span>
        </div>
        <div class="session-actions-menu-item" data-action="closeothers">
          <span class="session-actions-menu-icon">${ICON_CLOSE_OTHERS}</span>
          <span class="session-actions-menu-label">${t("workspace.closeOthers")}</span>
        </div>
        <div class="session-actions-menu-item${hasTabsToTheRight ? "" : " session-actions-menu-item--disabled"}" data-action="closeright">
          <span class="session-actions-menu-icon">${ICON_CLOSE_RIGHT}</span>
          <span class="session-actions-menu-label">${t("workspace.closeToTheRight")}</span>
        </div>
        <div class="session-actions-menu-item" data-action="closealltabs">
          <span class="session-actions-menu-icon">${ICON_CLOSE_ALL}</span>
          <span class="session-actions-menu-label">${t("workspace.closeAllTabs")}</span>
        </div>
        <div class="wv-menu-separator"></div>
        <div class="session-actions-menu-item" data-action="addtochat">
          <span class="session-actions-menu-icon">${ICON_ADD_TO_CHAT}</span>
          <span class="session-actions-menu-label">${t("workspace.addToChat")}</span>
        </div>
        <div class="session-actions-menu-item" data-action="reveal">
          <span class="session-actions-menu-icon">${ICON_FOLDER}</span>
          <span class="session-actions-menu-label">${t("workspace.revealInFinder")}</span>
        </div>
        <div class="session-actions-menu-item" data-action="copypath">
          <span class="session-actions-menu-icon">${ICON_COPY}</span>
          <span class="session-actions-menu-label">${t("workspace.copyPath")}</span>
        </div>
        <div class="session-actions-menu-item" data-action="copyrelpath">
          <span class="session-actions-menu-icon">${ICON_COPY_REL_PATH}</span>
          <span class="session-actions-menu-label">${t("workspace.copyRelPath")}</span>
        </div>
        <div class="session-actions-menu-item" data-action="download">
          <span class="session-actions-menu-icon">${ICON_DOWNLOAD}</span>
          <span class="session-actions-menu-label">${t("workspace.download")}</span>
        </div>
      `;

      document.body.appendChild(menu);
      menu.addEventListener("contextmenu", (ev) => ev.preventDefault());
      menu.style.position = "fixed";
      menu.style.top = e.clientY + "px";
      menu.style.left = e.clientX + "px";
      requestAnimationFrame(() => {
        const r = menu.getBoundingClientRect();
        if (r.right > window.innerWidth)   menu.style.left = (window.innerWidth - r.width - 8) + "px";
        if (r.bottom > window.innerHeight) menu.style.top  = (window.innerHeight - r.height - 8) + "px";
      });

      menu.addEventListener("click", async (ev) => {
        const item = ev.target.closest(".session-actions-menu-item");
        if (!item) return;
        closeContextMenu();
        if (item.classList.contains("session-actions-menu-item--disabled")) return;
        const action = item.dataset.action;
        if (action === "closetab")     await closeTab(tab.id);
        if (action === "closeothers")  await closeOtherTabs(tab);
        if (action === "closeright")   await closeTabsToTheRight(tab);
        if (action === "closealltabs") await closeAllTabs();
        if (action === "reveal")       await revealFile(entry);
        if (action === "download")     await downloadFile(entry);
        if (action === "copypath")     copyPath(entry);
        if (action === "copyrelpath")  copyRelPath(entry);
        if (action === "addtochat")    addToChat(entry);
      });

      setTimeout(() => {
        document.addEventListener("click", closeContextMenu, { once: true });
      }, 0);
    }

    function syncDirty(tab) {
      rebuildTabbar();
      updateActions();
    }

    async function reloadTab(tab) {
      if (!tab || tab.dirty) return;
      try {
        if (tab.kind === "text") {
          const text = await Workspace.fetchFileText(tab.entry);
          if (tab.dirty || CodeEditor.looksBinary(text)) return;
          if (tab.editor && typeof tab.editor.setContent === "function") {
            tab.editor.setContent(text);
          } else if (tab.editor && tab.editor.view) {
            tab.editor.view.dispatch({
              changes: { from: 0, to: tab.editor.view.state.doc.length, insert: text },
            });
          }
          if (tab.isMd && tab.previewEl) {
            renderPreview(tab);
          }
        } else if (tab.kind === "image") {
          const blob = await Workspace.fetchFileBlob(tab.entry);
          if (tab.imageUrl) URL.revokeObjectURL(tab.imageUrl);
          tab.imageUrl = URL.createObjectURL(blob);
          const img = tab.el.querySelector("img");
          if (img) img.src = tab.imageUrl;
          if (tab.zoomController && typeof tab.zoomController.reset === "function") {
            tab.zoomController.reset();
          }
        } else if (tab.kind === "table") {
          const text = await Workspace.fetchFileText(tab.entry);
          const result = CodeEditor.renderTable(text, tab.entry.name);
          const scroller = tab.el.querySelector(".wv-table-scroll");
          if (scroller) scroller.replaceChildren(result.table);
          let note = tab.el.querySelector(".wv-table-note");
          if (result.truncated) {
            if (!note) {
              note = el("div", "wv-table-note");
              tab.el.appendChild(note);
            }
            note.textContent = t("workspace.tableTruncated").replace("%{rows}", result.rows);
          } else if (note) {
            note.remove();
          }
        } else if (tab.kind === "pdf") {
          const frame = tab.el.querySelector("iframe");
          if (frame && frame.src) {
            frame.src = withCacheBuster(frame.src);
          }
        } else if (tab.kind === "video" || tab.kind === "audio") {
          if (tab.mediaEl && tab.mediaEl.src) {
            tab.mediaEl.src = withCacheBuster(tab.mediaEl.src);
            if (typeof tab.mediaEl.load === "function") tab.mediaEl.load();
          }
        }
      } catch (_err) {
        // Tab reload is best-effort (e.g. file was deleted or unreadable)
      }
    }

    async function reloadOpenTabs() {
      const active = activeTab();
      if (active && !active.dirty) {
        await reloadTab(active);
      }
      for (const tab of tabs) {
        if (tab !== active && !tab.dirty) {
          await reloadTab(tab);
        }
      }
    }

    async function doSave(tab) {
      if (!tab.editor) return;
      try {
        await Workspace.saveFileText(tab.entry, tab.editor.getContent());
        tab.dirty = false;
        syncDirty(tab);
        Modal.toast(t("workspace.saved"), "info");
      } catch (err) {
        console.error("save failed:", err);
        Modal.toast(t("workspace.saveFailed"), "error");
      }
    }

    function applyMode(tab) {
      tab.el.dataset.mode = tab.splitMode ? "split" : (tab.previewMode ? "preview" : "edit");
      if ((tab.previewMode || tab.splitMode) && tab.editor) {
        renderPreview(tab);
        if (tab.splitMode && tab.scrollSync) {
          tab.scrollSync.syncFrom(tab.editor.view.scrollDOM);
        }
      }
    }

    // innerHTML wipes the preview's scroll position, which would also drag the
    // editor back through the scroll sync on every keystroke.
    function renderPreview(tab) {
      if (!tab.previewEl) return;
      const top = tab.previewEl.scrollTop;
      tab.previewEl.innerHTML = CodeEditor.renderMarkdown(tab.editor.getContent());
      tab.previewEl.scrollTop = top;
    }

    function togglePreview(tab) {
      tab.previewMode = !tab.previewMode;
      tab.splitMode = false;
      applyMode(tab);
      updateActions();
    }

    function toggleSplit(tab) {
      tab.splitMode = !tab.splitMode;
      tab.previewMode = false;
      applyMode(tab);
      updateActions();
    }

    async function buildTextTab(entry, text) {
      const pane = el("div", "wv-pane wv-pane--text");
      pane.dataset.mode = "edit";

      const lang = CodeEditor.detectLanguage(entry.name);
      const isMd = lang === "markdown";

      const code = el("div", "wv-code");
      pane.appendChild(code);

      const tab = {
        id: entry.path,
        entry,
        kind: "text",
        el: pane,
        dirty: false,
        isMd,
        previewMode: false,
        splitMode: false,
        previewEl: null,
        scrollSync: null,
        editor: null,
        imageUrl: null,
      };

      if (isMd) {
        const preview = el("div", "wv-md-preview code-editor-markdown-preview");
        pane.appendChild(preview);
        tab.previewEl = preview;
      }

      await CodeEditor.ensureLoaded();

      tab.editor = CodeEditor.createInline(code, {
        content: text,
        language: lang,
        onChange: () => {
          if (!tab.dirty) {
            tab.dirty = true;
            syncDirty(tab);
          }
          if (tab.splitMode && tab.previewEl) renderPreview(tab);
        },
        onSave: () => doSave(tab),
      });

      if (isMd) {
        tab.scrollSync = CodeEditor.linkScrollSync(tab.editor.view.scrollDOM, tab.previewEl);
      }

      return tab;
    }

    function buildImageTab(entry, url) {
      const pane = el("div", "wv-pane wv-pane--image");
      const viewport = el("div", "wv-zoom");
      const img = document.createElement("img");
      img.alt = entry.name;
      img.src = url;
      img.draggable = false;
      viewport.appendChild(img);

      const bar = el("div", "wv-zoom-bar");
      const outBtn = actionBtn(ICON_ZOOM_OUT, "workspace.zoomOut", "wv-zoom-btn");
      const level = el("span", "wv-zoom-level");
      const inBtn = actionBtn(ICON_ZOOM_IN, "workspace.zoomIn", "wv-zoom-btn");
      const fitBtn = actionBtn(ICON_ZOOM_FIT, "workspace.zoomFit", "wv-zoom-btn");
      bar.append(outBtn, level, inBtn, fitBtn);

      // A zero-byte or truncated file still fetches fine and then fails to
      // decode, leaving the browser's own broken-image glyph in the pane. Say
      // what happened instead.
      const broken = el("div", "wv-image-broken");
      const brokenIcon = el("div", "wv-fallback-icon");
      brokenIcon.innerHTML = fileIconSvg(entry.name);
      const brokenName = el("div", "wv-fallback-name");
      brokenName.textContent = entry.name;
      const brokenHint = el("div", "wv-fallback-hint");
      brokenHint.textContent = t("workspace.imageBroken");
      broken.append(brokenIcon, brokenName, brokenHint);

      const setBroken = (isBroken) => pane.classList.toggle("is-broken", isBroken);
      img.addEventListener("load", () => setBroken(false));
      img.addEventListener("error", () => setBroken(true));

      pane.append(viewport, bar, broken);

      const zoomController = ImageZoom.create({
        viewport,
        image: img,
        onChange(state) {
          level.textContent = Math.round(state.scale * 100) + "%";
          outBtn.disabled = !state.canZoomOut;
          inBtn.disabled = !state.canZoomIn;
        },
      });
      inBtn.addEventListener("click", zoomController.zoomIn);
      outBtn.addEventListener("click", zoomController.zoomOut);
      fitBtn.addEventListener("click", zoomController.reset);

      return {
        id: entry.path,
        entry,
        kind: "image",
        el: pane,
        dirty: false,
        isMd: false,
        previewMode: false,
        previewEl: null,
        editor: null,
        imageUrl: url,
        zoomController,
      };
    }

    function buildPdfTab(entry, url) {
      const pane = el("div", "wv-pane wv-pane--pdf");
      const frame = document.createElement("iframe");
      frame.title = entry.name;
      frame.src = url;
      pane.appendChild(frame);
      return {
        id: entry.path,
        entry,
        kind: "pdf",
        el: pane,
        dirty: false,
        isMd: false,
        previewMode: false,
        previewEl: null,
        editor: null,
        imageUrl: null,
      };
    }

    function buildMediaTab(entry, kind, url) {
      const pane = el("div", "wv-pane wv-pane--media wv-pane--" + kind);
      const media = document.createElement(kind);
      media.className = "wv-media-player wv-media-player--" + kind;
      media.controls = true;
      media.preload = "metadata";
      media.src = url;
      media.setAttribute("aria-label", entry.name);
      if (kind === "video") media.playsInline = true;

      const error = el("div", "wv-media-error");
      error.textContent = t("workspace.previewUnsupported");
      media.addEventListener("error", () => pane.classList.add("is-error"));
      pane.append(media, error);

      return {
        id: entry.path,
        entry,
        kind,
        el: pane,
        dirty: false,
        isMd: false,
        previewMode: false,
        previewEl: null,
        editor: null,
        imageUrl: null,
        mediaEl: media,
      };
    }

    async function buildFallbackTab(entry) {
      const pane = el("div", "wv-pane wv-pane--fallback");

      const icon = el("div", "wv-fallback-icon");
      icon.innerHTML = fileIconSvg(entry.name);

      const name = el("div", "wv-fallback-name");
      name.textContent = entry.name;

      const hint = el("div", "wv-fallback-hint");
      hint.textContent = t("workspace.fallbackHint");

      const subhint = el("div", "wv-fallback-subhint");
      subhint.textContent = t("workspace.fallbackSubHint");

      pane.appendChild(icon);
      pane.appendChild(name);
      pane.appendChild(hint);
      pane.appendChild(subhint);

      return {
        id: entry.path,
        entry,
        kind: "binary",
        el: pane,
        subhintEl: subhint,
        dirty: false,
        isMd: false,
        previewMode: false,
        previewEl: null,
        editor: null,
        imageUrl: null,
      };
    }

    function buildTableTab(entry, text) {
      const pane = el("div", "wv-pane wv-pane--table");
      const scroller = el("div", "wv-table-scroll");

      const result = CodeEditor.renderTable(text, entry.name);
      scroller.appendChild(result.table);
      pane.appendChild(scroller);

      if (result.truncated) {
        const note = el("div", "wv-table-note");
        note.textContent = t("workspace.tableTruncated").replace("%{rows}", result.rows);
        pane.appendChild(note);
      }

      return {
        id: entry.path,
        entry,
        kind: "table",
        el: pane,
        dirty: false,
        isMd: false,
        previewMode: false,
        splitMode: false,
        previewEl: null,
        editor: null,
        imageUrl: null,
      };
    }

    async function openTab(entry, opts) {
      if (disposed) return;
      const silent = !!(opts && opts.silent);
      const existing = tabs.find((x) => x.id === entry.path);
      if (existing) {
        if (silent) return;
        activate(existing.id);
        if (!existing.dirty) {
          await reloadTab(existing);
        }
        if (disposed) return;
        // A fallback pane renders nothing of its own — the handoff to the OS is
        // its entire effect, and it is not repeatable by redrawing. Re-selecting
        // the tab has to redo it, or a second click after the user closes the
        // document does nothing until the page is reloaded.
        if (existing.kind === "binary" && autoOpenWithSystem(entry.name)) {
          const opened = await openWithSystem(entry);
          if (opened && existing.subhintEl) existing.subhintEl.textContent = t("workspace.openedInSystem");
        }
        return;
      }
      const kind = CodeEditor.fileKind(entry.name);
      let tab = null;
      let handOff = false;
      try {
        if (kind === "image") {
          const blob = await Workspace.fetchFileBlob(entry);
          tab = buildImageTab(entry, URL.createObjectURL(blob));
        } else if (kind === "pdf") {
          tab = buildPdfTab(entry, "/api/local-image?path=" + encodeURIComponent(Workspace.absPath(entry.path)));
        } else if (kind === "video" || kind === "audio") {
          tab = buildMediaTab(entry, kind, "/api/local-image?path=" + encodeURIComponent(Workspace.absPath(entry.path)));
        } else if (kind === "binary") {
          // The extension already says the browser cannot render this, so the
          // OS application the user was going to pick is launched below without
          // making them click a second time. Files that only look binary once
          // their bytes are sniffed are left alone: that is a damaged or
          // mislabelled file, not a format the system has a viewer for.
          handOff = autoOpenWithSystem(entry.name);
          tab = await buildFallbackTab(entry);
        } else if (kind === "table") {
          const text = await Workspace.fetchFileText(entry);
          tab = CodeEditor.looksBinary(text) ? await buildFallbackTab(entry) : buildTableTab(entry, text);
        } else {
          const text = await Workspace.fetchFileText(entry);
          tab = CodeEditor.looksBinary(text) ? await buildFallbackTab(entry) : await buildTextTab(entry, text);
        }
      } catch (err) {
        if (disposed) return;
        console.error("preview failed:", err);
        // Only a restore asks for silence. The server answers 404 when the file
        // is gone; anything else is worth another try on the next reload.
        if (!silent) Modal.toast(t("workspace.previewFailed") + ": " + err.message, "error");
        else if (restoring && err.status !== 404) unopenedPaths.push(entry.path);
        return;
      }
      // A reset while the file was loading ends the restore it belonged to.
      if (disposed || (silent && !restoring)) {
        if (tab) disposeTab(tab);
        return;
      }
      if (tabs.length === 0) ensureAsideWidth();
      tabs.push(tab);
      unopenedPaths = unopenedPaths.filter((path) => path !== tab.id);
      content.appendChild(tab.el);
      // Restored tabs join the strip in the background: only the one that was
      // active comes to the front, unless the user already picked another.
      if (silent && (tab.id !== restoreActiveId || activeId !== null)) {
        rebuildTabbar();
        return;
      }
      activate(tab.id);
      notify();

      // Nothing to show in the pane, so skip the extra click and launch the
      // application the user was going to pick anyway.
      if (handOff) {
        const opened = await openWithSystem(tab.entry);
        if (opened && tab.subhintEl) tab.subhintEl.textContent = t("workspace.openedInSystem");
      }
    }

    previewBtn.addEventListener("click", () => {
      const tab = activeTab();
      if (tab && tab.isMd) togglePreview(tab);
    });
    splitBtn.addEventListener("click", () => {
      const tab = activeTab();
      if (tab && tab.isMd) toggleSplit(tab);
    });
    copyBtn.addEventListener("click", async () => {
      const tab = activeTab();
      if (!tab || !tab.editor) return;
      try {
        await navigator.clipboard.writeText(tab.editor.getContent());
        Modal.toast(t("workspace.copied"), "info");
      } catch (err) {
        Modal.toast(t("workspace.copyFailed"), "error");
      }
    });
    saveBtn.addEventListener("click", () => {
      const tab = activeTab();
      if (tab) doSave(tab);
    });

    function destroy() {
      restoreAsideWidth();
      disposed = true;
      restoring = false;
      tabs.forEach(disposeTab);
      tabs.length = 0;
      activeId = null;
    }

    return { root, openTab, activate, reloadOpenTabs, beginRestore, finishRestore, reset, destroy };
  }

  // Draggable split between the file tree and the viewer. The tree width is a
  // CSS variable so a drag just rewrites it; the handle only shows once a file
  // is open (mirrors the has-open-files class on .wv-root). Width persists.
  const TREE_MIN_W = 168;
  const TREE_MAX_W = 460;
  const TREE_WIDTH_KEY = "clacky.workspace.treeWidth";

  function initTreeResize(treePane, handle) {
    try {
      const saved = parseFloat(localStorage.getItem(TREE_WIDTH_KEY));
      if (saved >= TREE_MIN_W && saved <= TREE_MAX_W) {
        treePane.style.setProperty("--wv-tree-width", saved + "px");
      }
    } catch (_e) { /* ignore */ }

    let dragging = false;
    let startX = 0;
    let startW = 0;

    const onMove = (e) => {
      if (!dragging) return;
      const w = Math.min(TREE_MAX_W, Math.max(TREE_MIN_W, startW + (e.clientX - startX)));
      treePane.style.setProperty("--wv-tree-width", w + "px");
    };
    const onUp = () => {
      if (!dragging) return;
      dragging = false;
      handle.classList.remove("active");
      document.body.style.cursor = "";
      document.body.style.userSelect = "";
      document.removeEventListener("mousemove", onMove);
      document.removeEventListener("mouseup", onUp);
      const w = treePane.getBoundingClientRect().width;
      try { localStorage.setItem(TREE_WIDTH_KEY, String(Math.round(w))); } catch (_e) { /* ignore */ }
    };

    handle.addEventListener("mousedown", (e) => {
      e.preventDefault();
      dragging = true;
      startX = e.clientX;
      startW = treePane.getBoundingClientRect().width;
      handle.classList.add("active");
      document.body.style.cursor = "col-resize";
      document.body.style.userSelect = "none";
      document.addEventListener("mousemove", onMove);
      document.addEventListener("mouseup", onUp);
    });
  }

  // Build the Files tab body for the current session: file tree on the left,
  // tabbed viewer on the right. Mutates `container` and returns a destroy()
  // that frees CodeMirror instances and blob URLs when the tab is re-rendered
  // or the session switches.
  function mount(container, _ctx) {
    const root = el("div", "wv-root");

    const treePane = el("div", "wv-tree-pane");

    const bar = el("div", "wt-bar");

    const searchWrap = el("div", "wt-search");
    const searchIcon = el("span", "wt-search-icon");
    searchIcon.innerHTML = '<svg viewBox="0 0 24 24" width="13" height="13" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="11" cy="11" r="7"/><path d="m21 21-4.3-4.3"/></svg>';
    const searchInput = el("input", "wt-search-input");
    searchInput.type = "text";
    searchInput.placeholder = t("workspace.search");
    searchInput.setAttribute("aria-label", t("workspace.search"));
    const searchClear = el("button", "wt-search-clear");
    searchClear.type = "button";
    searchClear.setAttribute("data-tooltip", t("workspace.closeTab"));
    searchClear.setAttribute("data-i18n-tooltip", "workspace.closeTab");
    searchClear.innerHTML = ICON_CLOSE;
    searchWrap.appendChild(searchIcon);
    searchWrap.appendChild(searchInput);
    searchWrap.appendChild(searchClear);

    const locate = el("button", "wt-bar-btn");
    locate.type = "button";
    locate.setAttribute("data-tooltip", t("workspace.locateFile"));
    locate.setAttribute("data-i18n-tooltip", "workspace.locateFile");
    locate.innerHTML = '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="8"/><circle cx="12" cy="12" r="2.5"/><path d="M12 2v3.5"/><path d="M12 18.5V22"/><path d="M2 12h3.5"/><path d="M18.5 12H22"/></svg>';

    const refresh = el("button", "wt-bar-btn");
    refresh.type = "button";
    refresh.setAttribute("data-tooltip", t("workspace.refresh"));
    refresh.setAttribute("data-i18n-tooltip", "workspace.refresh");
    refresh.innerHTML = '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M21 12a9 9 0 1 1-2.64-6.36"/><polyline points="21 3 21 9 15 9"/></svg>';
    bar.appendChild(searchWrap);
    bar.appendChild(locate);
    bar.appendChild(refresh);

    const tree = el("div", "wt-tree");
    tree.setAttribute("role", "tree");
    treeState.treeEl = tree;

    const searchList = el("div", "wt-search-list");
    searchList.style.display = "none";

    tree.addEventListener("mouseover", (e) => {
      const row = e.target.closest(".wt-row");
      if (row) updateIndentGuides(row);
    });
    tree.addEventListener("mouseleave", () => updateIndentGuides(null));

    const viewer = createViewer(
      ({ hasFiles, activeId }) => {
        root.classList.toggle("has-open-files", hasFiles);
        if (activeId) root.classList.remove("mobile-tree-visible");
        if (!hasFiles) root.classList.remove("mobile-tree-visible");
        setActiveFilePath(activeId);
      },
      (hidden) => {
        root.classList.toggle("tree-hidden", hidden);
      },
      () => {
        root.classList.add("mobile-tree-visible");
      }
    );
    _activeViewer = viewer;

    // ── File search ─────────────────────────────────────────────────────

    // node_modules/.git hold thousands of vendored files nobody searches for.
    const SKIP_DIRS = { node_modules: true, ".git": true };

    async function buildIndex() {
      if (treeState.indexPromise) return treeState.indexPromise;
      treeState.indexPromise = (async () => {
        const files = [];
        const walk = async (dirPath) => {
          let entries;
          try { entries = await Workspace.fetchEntries(dirPath); } catch (_e) { return; }
          await Promise.all(entries.map(async (entry) => {
            if (entry.type === "dir") {
              if (!SKIP_DIRS[entry.name]) await walk(entry.path);
            } else {
              files.push(entry);
            }
          }));
        };
        await walk("");
        return files;
      })();
      return treeState.indexPromise;
    }

    function escapeHtml(s) {
      return s.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
    }

    function highlightMatch(text, q) {
      const idx = text.toLowerCase().indexOf(q.toLowerCase());
      if (idx < 0) return escapeHtml(text);
      return escapeHtml(text.slice(0, idx)) +
        '<mark class="wt-mark">' + escapeHtml(text.slice(idx, idx + q.length)) + "</mark>" +
        escapeHtml(text.slice(idx + q.length));
    }

    function showTree() {
      tree.style.display = "";
      searchList.style.display = "none";
      searchList.replaceChildren();
      searchClear.style.display = "none";
    }

    function renderSearchResults(files, q) {
      tree.style.display = "none";
      searchList.style.display = "";
      searchList.replaceChildren();
      if (!files.length) {
        const no = el("div", "wt-empty");
        no.textContent = t("workspace.noResults");
        searchList.appendChild(no);
        return;
      }
      const frag = document.createDocumentFragment();
      for (const f of files) {
        const row = el("div", "wt-row wt-search-row");
        row.title = f.path;
        const icon = el("span", "wt-icon");
        icon.innerHTML = fileIconSvg(f.name);
        const name = el("span", "wt-name");
        name.innerHTML = highlightMatch(f.name, q);
        const dir = el("span", "wt-search-dir");
        dir.textContent = f.path.includes("/") ? f.path.slice(0, f.path.lastIndexOf("/")) : "";
        row.appendChild(icon);
        row.appendChild(name);
        row.appendChild(dir);
        row.addEventListener("click", () => viewer.openTab(f));
        frag.appendChild(row);
      }
      searchList.appendChild(frag);
    }

    async function runSearch(q) {
      searchClear.style.display = q ? "inline-flex" : "none";
      if (!q) { showTree(); return; }
      const files = await buildIndex();
      if (searchInput.value.trim() !== q) return;
      const ql = q.toLowerCase();
      const scored = [];
      for (const f of files) {
        const nameL = f.name.toLowerCase();
        const pathL = f.path.toLowerCase();
        let score;
        if (nameL.startsWith(ql)) score = 0;
        else if (nameL.includes(ql)) score = 1;
        else if (pathL.includes(ql)) score = 2;
        else continue;
        scored.push({ f, score, depth: f.path.split("/").length });
      }
      scored.sort((a, b) => a.score - b.score || a.depth - b.depth || a.f.path.localeCompare(b.f.path));
      renderSearchResults(scored.map((s) => s.f).slice(0, 200), q);
    }

    let searchTimer = null;
    searchInput.addEventListener("input", () => {
      clearTimeout(searchTimer);
      searchTimer = setTimeout(() => { runSearch(searchInput.value.trim()); }, 200);
    });
    searchInput.addEventListener("keydown", (e) => {
      if (e.key === "Escape" && searchInput.value) {
        searchInput.value = "";
        showTree();
      }
    });
    searchClear.addEventListener("click", () => {
      searchInput.value = "";
      searchInput.focus();
      showTree();
    });

    locate.addEventListener("click", async () => {
      const target = treeState.activePath;
      if (!target) {
        Modal.toast(t("workspace.locateNoFile"), "info");
        return;
      }
      if (searchInput.value) {
        clearTimeout(searchTimer);
        searchInput.value = "";
        showTree();
      }
      const found = await revealTreePath(target);
      if (!found) Modal.toast(t("workspace.locateFailed"), "info");
    });

    refresh.addEventListener("click", async () => {
      searchInput.value = "";
      showTree();
      // The listing only changes when the agent touched files, so a refresh
      // that leaves the tree identical still needs to answer the click.
      const ok = await reloadTree();
      Modal.toast(ok ? t("workspace.refreshed") : t("workspace.refreshFailed"), ok ? "success" : "error");
    });

    treePane.appendChild(bar);
    treePane.appendChild(tree);
    treePane.appendChild(searchList);

    const resizeHandle = el("div", "wv-tree-resize");
    initTreeResize(treePane, resizeHandle);

    root.appendChild(treePane);
    root.appendChild(resizeHandle);
    root.appendChild(viewer.root);
    container.appendChild(root);

    // One entry point for (re)loading the root listing. openFile() waits on the
    // same promise before revealing a path, so a link clicked while the tree is
    // still loading does not miss its row.
    function reloadTree(opts) {
      treeState.indexPromise = null;
      treeState.loadPromise = loadRoot(tree, viewer.openTab, opts);
      return treeState.loadPromise;
    }

    reloadTree({ reset: true });
    restoreOpenTabs(viewer);

    // The tree is otherwise loaded only once per mount. Reload it when the
    // working directory changes (status-bar dir switch) and when the agent
    // finishes a task (it may have created/edited files under the dir).
    if (_activeOff) _activeOff();
    const offSessionChanged = Workspace.on("workspace:sessionChanged", (payload) => {
      // Another working dir or another session: neither the rows, the search
      // results nor the open tabs on screen belong to it. The search is dropped
      // rather than re-run, because a stale query would silently match files of
      // the old root. Only a same-session dir change forgets that session's
      // saved tabs; switching away leaves its record for the next mount to
      // restore, and reset() skips persistence so it cannot overwrite the new
      // session's record with the strip being cleared.
      const dirChanged = !!payload && payload.prevSessionId === payload.sessionId;
      clearTimeout(searchTimer);
      searchTimer = null;
      searchInput.value = "";
      showTree();
      treeState.activePath = null;
      if (dirChanged) forgetOpenTabs(payload.sessionId);
      viewer.reset();
      reloadTree({ reset: true });
    });
    const offTaskComplete = Workspace.on("workspace:taskCompleted", (payload) => {
      if (payload && payload.sessionId === Workspace.state.sessionId) {
        reloadTree();
        viewer.reloadOpenTabs();
      }
    });
    const offAll = () => { offSessionChanged(); offTaskComplete(); };
    _activeOff = offAll;

    return {
      destroy() {
        if (_activeOff === offAll) {
          offAll();
          _activeOff = null;
        }
        clearTimeout(searchTimer);
        treeState.treeEl = null;
        treeState.activePath = null;
        treeState.indexPromise = null;
        treeState.loadPromise = null;
        lastGuidedRow = null;
        if (_activeViewer === viewer) _activeViewer = null;
        viewer.destroy();
      },
    };
  }

  // Convert an absolute path (from a file:// link in chat) into a tree-style
  // entry. Paths inside the working directory become relative so tab
  // de-duplication matches tabs opened from the tree; paths outside stay
  // absolute (the store treats absolute paths as-is).
  function toEntry(absPath) {
    const wd = (Workspace.state.workingDir || "").replace(/\/+$/, "");
    const name = absPath.split("/").pop() || absPath;
    if (wd && absPath.startsWith(wd + "/")) {
      return { name, path: absPath.slice(wd.length + 1), type: "file", size: 0 };
    }
    return { name, path: absPath, type: "file", size: 0 };
  }

  // The preview panel resolves a file:// URL against its /preview/f proxy, so
  // handing it the original path keeps the address bar showing the file's real
  // location instead of the session-relative /preview/s form.
  function fileUrl(absPath) {
    if (/^file:\/\//i.test(absPath)) return absPath;
    return absPath.startsWith("/") ? "file://" + absPath : "file:///" + absPath;
  }

  // Open a file:// link target in the Files tab of the session aside.
  // Returns true when the viewer handled it; false lets the caller fall back
  // to the system open action. HTML files open in the preview panel instead
  // (rendered as a page, not shown as source).
  function openFile(absPath) {
    if (!absPath || !Workspace.state.hasSession()) return false;
    const entry = toEntry(absPath);
    if (/\.html?$/i.test(entry.name) && window.Clacky && Clacky.Preview) {
      return Clacky.Preview.open(fileUrl(absPath));
    }
    if (window.Clacky && Clacky.Aside) Clacky.Aside.open();
    // Tabs open on demand, so the Files tab may not be on screen yet — ask the
    // slot to activate it rather than clicking a button that isn't there.
    if (window.Clacky && Clacky.ext && Clacky.ext.activateTab) {
      Clacky.ext.activateTab("session.aside", "files");
    }
    if (!_activeViewer) return false;
    _activeViewer.openTab(entry);
    revealTreePath(entry.path);
    return true;
  }

  // autoOpenWithSystem is exported for the regression harness; the icon
  // helpers are reused by the git panel so both trees show the same file
  // glyphs.
  return {
    mount, openFile, autoOpenWithSystem,
    fileIcon: fileIconSvg,
    iconFolder: ICON_FOLDER,
    iconFolderOpen: ICON_FOLDER_OPEN,
  };
})();

if (window.Clacky) Clacky.WorkspaceView = WorkspaceView;

// Files is a built-in tab: visible for every session, after ext-studio
// publish (20) and before git (30) / time-machine (40).
if (window.Clacky && Clacky.ext) {
  Clacky.ext.ui.mountBuiltin("session.aside", (container, ctx) => {
    const viewer = WorkspaceView.mount(container, ctx);
    return () => viewer.destroy();
  }, {
    order: 25,
    tab: { id: "files", label: () => (typeof I18n !== "undefined" ? I18n.t("workspace.title") : "Files") },
  });
}

// Keep the store's session context in sync (sessions.js still calls
// Workspace.onSession on every session switch). Rendering is driven by the
// slot re-render, so this only updates state.
Workspace.onSession = (session) => { Workspace.setSession(session); };
