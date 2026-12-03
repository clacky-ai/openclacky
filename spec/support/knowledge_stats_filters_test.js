"use strict";

// The session / topic dropdowns are built from the /stats payload they filter.
// That list depends on the range window (and on conversations started since),
// not on the current selection, so widening the range has to rebuild the
// dialog - redrawing only the body left the old options in place.

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const view = fs.readFileSync(
  path.resolve(__dirname,
    "../../lib/clacky/default_extensions/knowledge/panels/kb/view.js"), "utf8");

const start = view.indexOf("async function loadStats()");
assert.ok(start >= 0, "missing loadStats");
const loadStatsSource = view.slice(start, view.indexOf("\n  }\n", start) + 4);

const todayFilters = {
  sessions: [{ key: "s1", name: "导游小王", count: 3 }],
  themes: [{ key: "门票·开放", name: "门票·开放", count: 3 }],
};
const weekFilters = {
  sessions: [{ key: "s1", name: "导游小王", count: 9 }, { key: "s2", name: "导游小李", count: 4 }],
  themes: [{ key: "门票·开放", name: "门票·开放", count: 6 }, { key: "\u0000", name: null, count: 2 }],
};

function harness() {
  const renders = [];
  const pending = [];
  const state = {
    range: "today", statsSession: "", statsTheme: "",
    stats: null, statsKey: "", statsError: "", statsLoading: false,
    statsFiltersSig: "", statsSeq: 0,
  };
  const loadStats = vm.runInNewContext(
    "(" + loadStatsSource + ")",
    {
      state,
      t: (key) => key,
      encodeURIComponent,
      drawStatsModal: () => renders.push("modal"),
      drawStatsBody: () => renders.push("body"),
      call: () => new Promise((resolve, reject) => pending.push({ resolve, reject })),
    });
  return { state, renders, pending, loadStats };
}

function answer(h, index, payload) {
  h.pending[index].resolve(payload);
}

(async () => {
  // First answer has to build the dropdowns: the body alone cannot.
  {
    const h = harness();
    const done = h.loadStats();
    answer(h, 0, { kpi: { total: 3 }, filters: todayFilters });
    await done;
    assert.ok(h.renders.includes("modal"),
      "first answer must rebuild the dialog");
  }

  // Switching the range keeps the old payload on screen until the new one
  // lands; the dropdowns must then be rebuilt from the new filter set.
  {
    const h = harness();
    const first = h.loadStats();
    answer(h, 0, { kpi: { total: 3 }, filters: todayFilters });
    await first;

    h.state.range = "week";
    h.state.statsSession = "";
    h.state.statsTheme = "";
    h.state.statsKey = "";
    h.renders.length = 0;
    const second = h.loadStats();
    answer(h, 1, { kpi: { total: 15 }, filters: weekFilters });
    await second;

    assert.deepEqual(h.renders, ["body", "modal"],
      "a wider range with different conversations must rebuild the dropdowns");
    assert.equal(h.state.statsFiltersSig, JSON.stringify(weekFilters));
    assert.equal(h.state.stats.filters.sessions.length, 2);
  }

  // Same filter set: nothing to rebuild, so no dialog churn on re-selection.
  {
    const h = harness();
    h.state.stats = { kpi: { total: 3 }, filters: todayFilters };
    h.state.statsKey = "today||";
    h.state.statsFiltersSig = JSON.stringify(todayFilters);
    h.state.range = "today";
    h.state.statsKey = "";
    const done = h.loadStats();
    answer(h, 0, { kpi: { total: 4 }, filters: todayFilters });
    await done;
    assert.deepEqual(h.renders, ["body", "body"],
      "unchanged filters must not rebuild the dialog");
  }

  // A slow answer for a filter the user already left must not win.
  {
    const h = harness();
    const slow = h.loadStats();
    h.state.range = "week";
    h.state.statsKey = "";
    const fast = h.loadStats();
    answer(h, 1, { kpi: { total: 15 }, filters: weekFilters });
    await fast;
    answer(h, 0, { kpi: { total: 3 }, filters: todayFilters });
    await slow;

    assert.equal(h.state.stats.kpi.total, 15,
      "the superseded answer must be dropped");
    assert.equal(h.state.statsFiltersSig, JSON.stringify(weekFilters));
  }

  console.log("knowledge stats filters: ok");
})().catch((e) => {
  console.error(e);
  process.exit(1);
});
