// ── Billing · view — dashboard rendering, charts, tooltips, DOM wiring ─────
//
// Owns every render function (stats, heatmap, trend, breakdowns, sessions),
// tooltip binding. Reads through BillingStore.state
// and currency helpers; period / model / share go through store actions.
//
// Augments the `Billing` facade with onPanelShow.
//
// Depends on: BillingStore, I18n, Share (optional).
// ───────────────────────────────────────────────────────────────────────────

const BillingView = (() => {

  // ── Loading / error ───────────────────────────────────────────────────────

  function _onLoading(payload) {
    const container = document.getElementById("billing-content");
    if (!container) return;

    if (payload.isFirstLoad) {
      container.innerHTML = _renderSkeleton();
      return;
    }
    const existing = container.querySelector(".billing-dashboard");
    if (existing && !existing.querySelector(".billing-skel-overlay")) {
      const topBar = existing.querySelector(".billing-top-bar");
      const topBarH = topBar ? topBar.offsetHeight + 20 : 0;
      existing.insertAdjacentHTML("beforeend", `<div class="billing-skel-overlay" style="top:${topBarH}px">${_renderSkeletonBody()}</div>`);
    }
  }

  function _onError(payload) {
    const container = document.getElementById("billing-content");
    if (container) container.innerHTML = `<div class="billing-error">${I18n.t("billing.error") || "Failed to load billing data"}: ${payload.message}</div>`;
  }

  function _onActionError(payload) {
    alert(payload.message);
  }

  // ── Skeletons ─────────────────────────────────────────────────────────────

  function _renderSkeletonBody() {
    return `
      <div class="billing-stats-row">
        ${[0,1,2,3].map(() => `
          <div class="billing-stat-card">
            <div class="skel skel-icon"></div>
            <div class="billing-stat-content">
              <div class="skel skel-value"></div>
              <div class="skel skel-label"></div>
            </div>
          </div>
        `).join("")}
      </div>
      <div class="billing-heatmap-row">
        <div class="billing-chart-card billing-heatmap-card">
          <div class="skel skel-heatmap"></div>
        </div>
      </div>
      <div class="billing-chart-row">
        <div class="billing-chart-card billing-trend-card billing-chart-wide">
          <div class="skel skel-block-sm"></div>
        </div>
      </div>
      <div class="billing-bottom-grid">
        <div class="billing-section"><div class="skel skel-block"></div></div>
        <div class="billing-section"><div class="skel skel-block"></div></div>
      </div>
    `;
  }

  function _renderSkeleton() {
    return `
      <div class="billing-dashboard billing-skeleton">
        <div class="billing-top-bar">
          <div class="billing-title-row">
            <div class="skel skel-title"></div>
            <div class="skel skel-btn"></div>
          </div>
          <div class="billing-controls">
            <div class="skel skel-tabs"></div>
            <div class="skel skel-select"></div>
          </div>
        </div>
        <div class="billing-stats-row">
          ${[0,1,2,3].map(() => `
            <div class="billing-stat-card">
              <div class="skel skel-icon"></div>
              <div class="billing-stat-content">
                <div class="skel skel-value"></div>
                <div class="skel skel-label"></div>
              </div>
            </div>
          `).join("")}
        </div>
        <div class="billing-heatmap-row">
          <div class="billing-chart-card billing-heatmap-card">
            <div class="skel skel-heatmap"></div>
          </div>
        </div>
        <div class="billing-chart-row">
          <div class="billing-chart-card billing-trend-card billing-chart-wide">
            <div class="skel skel-block-sm"></div>
          </div>
        </div>
        <div class="billing-bottom-grid">
          <div class="billing-section"><div class="skel skel-block"></div></div>
          <div class="billing-section"><div class="skel skel-block"></div></div>
        </div>
      </div>
    `;
  }

  // ── Main render ─────────────────────────────────────────────────────────────

  function _render() {
    const container = document.getElementById("billing-content");
    const summary = BillingStore.state.summary;
    if (!container || !summary) return;

    const periods = ["day", "week", "month", "year", "all"];
    const periodBtns = periods.map(p =>
      `<button class="segmented-control__btn ${p === BillingStore.state.currentPeriod ? 'active' : ''}" data-period="${p}">${_periodLabel(p)}</button>`
    ).join("");

    const allModels = BillingStore.state.allModels;
    const models = allModels.length > 0 ? allModels : (summary.by_model ? Object.keys(summary.by_model) : []);
    const modelOptions = [`<div class="custom-select-option" data-value="all">${I18n.t("billing.allModels") || "All Models"}</div>`]
      .concat(models.filter(m => m).map(m => `<div class="custom-select-option" data-value="${_esc(m)}">${_esc(m)}</div>`))
      .join("");

    container.innerHTML = `
      <div class="billing-dashboard">
        <div class="billing-top-bar">
          <div class="billing-title-row">
            <h2 class="page-title">${I18n.t("billing.title") || "Usage"}</h2>
            ${_renderBalance()}
            <button id="billing-share-btn" class="billing-share-btn" title="${I18n.t('billing.share.tooltip') || 'Print receipt'}">
              <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" xmlns="http://www.w3.org/2000/svg"><path d="M6 9V4a2 2 0 0 1 2-2h8a2 2 0 0 1 2 2v5"/><path d="M6 18H5a3 3 0 0 1-3-3v-3a3 3 0 0 1 3-3h14a3 3 0 0 1 3 3v3a3 3 0 0 1-3 3h-1"/><rect x="6" y="14" width="12" height="8" rx="2"/></svg>
              ${I18n.t('billing.share.btn') || 'Print receipt'}
            </button>
          </div>
          <div class="billing-controls">
            <div class="segmented-control">${periodBtns}</div>
            <div class="custom-select-wrapper billing-model-filter" id="billing-model-filter">
              <div class="custom-select-trigger" tabindex="0">
                <span class="custom-select-value">${I18n.t("billing.allModels") || "All Models"}</span>
                <svg class="custom-select-arrow" fill="none" stroke="currentColor" viewBox="0 0 24 24">
                  <path stroke-linecap="round" stroke-linejoin="round" stroke-width="2" d="M19 9l-7 7-7-7"></path>
                </svg>
              </div>
              <div class="custom-select-dropdown">${modelOptions}</div>
            </div>
          </div>
        </div>

        <div class="billing-disclaimer">
          <svg width="13" height="13" viewBox="0 0 16 16" fill="none" xmlns="http://www.w3.org/2000/svg"><circle cx="8" cy="8" r="7" stroke="currentColor" stroke-width="1.4"/><path d="M8 7v4" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"/><circle cx="8" cy="5" r="0.7" fill="currentColor"/></svg>
          ${I18n.t("billing.disclaimer")}
        </div>

        <div class="billing-stats-row">
          <div class="billing-stat-card">
            <div class="billing-stat-icon billing-stat-icon-cost">
              <svg viewBox="0 0 20 20" fill="none" xmlns="http://www.w3.org/2000/svg"><circle cx="10" cy="10" r="8" stroke="currentColor" stroke-width="1.5"/><path d="M10 6v1m0 6v1M7.5 10a2.5 2.5 0 0 0 2.5 2.5c1.38 0 2.5-.56 2.5-1.25S11.38 10 10 10c-1.38 0-2.5-.56-2.5-1.25S8.62 7.5 10 7.5A2.5 2.5 0 0 1 12.5 10" stroke="currentColor" stroke-width="1.5" stroke-linecap="round"/></svg>
            </div>
            <div class="billing-stat-content">
              <div class="billing-stat-value">${Billing.getCurrencySymbol()}${_formatCost(Billing.convertCost(summary.total_cost))}</div>
              <div class="billing-stat-label">${I18n.t("billing.totalCost") || "Total Cost"}</div>
            </div>
          </div>
          <div class="billing-stat-card">
            <div class="billing-stat-icon billing-stat-icon-tokens">
              <svg viewBox="0 0 20 20" fill="none" xmlns="http://www.w3.org/2000/svg"><rect x="3" y="11" width="3" height="6" rx="1" fill="currentColor" opacity=".4"/><rect x="8.5" y="7" width="3" height="10" rx="1" fill="currentColor" opacity=".7"/><rect x="14" y="3" width="3" height="14" rx="1" fill="currentColor"/></svg>
            </div>
            <div class="billing-stat-content">
              <div class="billing-stat-value">${_formatCompact(summary.total_tokens)}</div>
              <div class="billing-stat-label">${I18n.t("billing.totalTokens") || "Total Tokens"}</div>
            </div>
          </div>
          <div class="billing-stat-card">
            <div class="billing-stat-icon billing-stat-icon-requests">
              <svg viewBox="0 0 20 20" fill="none" xmlns="http://www.w3.org/2000/svg"><path d="M10 3a7 7 0 1 1 0 14A7 7 0 0 1 10 3Z" stroke="currentColor" stroke-width="1.5"/><path d="M10 7v3l2 2" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"/></svg>
            </div>
            <div class="billing-stat-content">
              <div class="billing-stat-value">${_formatNumber(summary.record_count)}</div>
              <div class="billing-stat-label">${I18n.t("billing.requests") || "Requests"}</div>
            </div>
          </div>
          <div class="billing-stat-card">
            <div class="billing-stat-icon billing-stat-icon-cache">
              <svg viewBox="0 0 20 20" fill="none" xmlns="http://www.w3.org/2000/svg"><path d="M10 2L3 11h6l-1 7 8-10h-6l1-6z" stroke="currentColor" stroke-width="1.5" stroke-linejoin="round"/></svg>
            </div>
            <div class="billing-stat-content">
              <div class="billing-stat-value">${_getCacheHitRate()}%</div>
              <div class="billing-stat-label">${I18n.t("billing.cacheHit") || "Cache Hit"}</div>
            </div>
          </div>
        </div>

        <div class="billing-heatmap-row">
          ${_renderHeatmap()}
        </div>

        <div class="billing-chart-row">
          ${_renderCostTrend()}
        </div>

        <div class="billing-bottom-grid">
          ${_renderTokenBreakdown()}
          ${_renderModelBreakdown()}
        </div>

        <div class="billing-chart-row">
          ${_renderCombinedChart()}
        </div>
      </div>
    `;

    container.querySelectorAll(".segmented-control__btn").forEach(btn => {
      btn.addEventListener("click", () => Billing.setPeriod(btn.dataset.period));
    });

    const billingModelWrap = document.getElementById("billing-model-filter");
    if (billingModelWrap && window.CustomSelect) {
      const sel = window.CustomSelect.init({
        trigger: billingModelWrap.querySelector(".custom-select-trigger"),
        dropdown: billingModelWrap.querySelector(".custom-select-dropdown"),
        onSelect: (value) => Billing.setModel(value)
      });
      sel.setValue(BillingStore.state.currentModel || "all");
    }

    document.getElementById("billing-share-btn")?.addEventListener("click", _openScorecardShare);

    _bindChartTooltip();
    _bindHeatmapTooltip();
    _bindTrendTooltip();
    _scrollHeatmapToLatest();
  }

  // ── Scorecard ───────────────────────────────────────────────────────────────

  const SCORECARD_TOP_MODELS = 3;

  function _scorecardStatsFor(summary, periodKey) {
    return {
      key:             periodKey,
      period:          _periodLabel(periodKey),
      cacheHitRate:    _cacheHitRateOf(summary),
      costStr:         `${Billing.getCurrencySymbol()}${_formatCost(Billing.convertCost(summary.total_cost || 0))}`,
      tokensStr:       _formatCompact(summary.total_tokens || 0),
      requests:        _formatNumber(summary.record_count || 0),
      inputTokensStr:  _formatCompact(summary.prompt_tokens || 0),
      outputTokensStr: _formatCompact(summary.completion_tokens || 0),
      dateStr:         _todayLabel(),
      issuedAt:        _clockLabel(),
      models:          _scorecardModels(summary)
    };
  }

  function _scorecardModels(summary) {
    const byModel = summary.by_model || {};
    return Object.keys(byModel)
      .map((name) => ({ name, cost: Billing.convertCost((byModel[name] || {}).cost || 0) }))
      .sort((a, b) => b.cost - a.cost)
      .slice(0, SCORECARD_TOP_MODELS)
      .map((m) => ({
        name: m.name,
        cost: `${Billing.getCurrencySymbol()}${_formatCost(m.cost)}`
      }));
  }

  function _todayLabel() {
    return new Date().toLocaleDateString(undefined, { year: "numeric", month: "long", day: "numeric" });
  }

  function _clockLabel() {
    const d = new Date();
    const pad = (n) => String(n).padStart(2, "0");
    return `${pad(d.getHours())}:${pad(d.getMinutes())}`;
  }

  function _cacheHitRateOf(summary) {
    const prompt = summary.prompt_tokens || 0;
    const cacheRead = summary.cache_read_tokens || 0;
    return prompt === 0 ? "0" : Math.min((cacheRead / prompt) * 100, 100).toFixed(1);
  }

  function _heatmapDays() {
    return (BillingStore.state.daily || []).map((d) => ({
      date:   d.date,
      tokens: (d.prompt_tokens || 0) + (d.completion_tokens || 0),
      cost:   d.cost || 0
    }));
  }

  async function _openScorecardShare() {
    if (typeof Share === "undefined" || !Share.openScorecard) return;
    const currentPeriod = BillingStore.state.currentPeriod;
    let summary = BillingStore.state.summary;
    let pending = false;
    if (!summary) {
      pending = true;
      Share.openScorecardPending();
      try {
        summary = await Billing.fetchSummary(currentPeriod);
      } catch (_) {
        Share.cancelScorecardPending();
        return;
      }
    }

    const periods = {};
    periods[currentPeriod] = _scorecardStatsFor(summary, currentPeriod);

    const stats = {
      periods:       periods,
      defaultPeriod: currentPeriod,
      period:        periods[currentPeriod].period,
      cacheHitRate:  periods[currentPeriod].cacheHitRate,
      costStr:       periods[currentPeriod].costStr,
      tokensStr:     periods[currentPeriod].tokensStr,
      requests:      periods[currentPeriod].requests
    };
    if (pending) {
      if (!Share.resolveScorecardPending(stats)) return;
    } else {
      Share.openScorecard(stats);
    }

    const others = ["day", "week", "month"].filter((p) => p !== currentPeriod);
    others.forEach((p) => {
      Billing.fetchSummary(p)
        .then((summary) => {
          if (Share.addScorecardPeriod) Share.addScorecardPeriod(p, _scorecardStatsFor(summary, p));
        })
        .catch(() => {});
    });
  }

  // ── Tooltips ─────────────────────────────────────────────────────────────────

  // Measured while hidden so the real size is known before choosing a side.
  // The clamp matters on narrow viewports: flipping a 200px-wide tooltip left of
  // a cursor near the left edge would otherwise push it off-screen.
  //
  // Below MOBILE_TOOLTIP_MAX_WIDTH the tooltip is as wide as 58%-73% of the chart,
  // so following the pointer covers the data no matter which side it flips to.
  // There it docks just outside `chart` instead, keeping the plot fully visible.
  const MOBILE_TOOLTIP_MAX_WIDTH = 768;
  const MOBILE_CHART_MEDIA_QUERY = `(max-width: ${MOBILE_TOOLTIP_MAX_WIDTH}px)`;

  function _isMobileChartLayout() {
    if (typeof window.matchMedia === "function") {
      return window.matchMedia(MOBILE_CHART_MEDIA_QUERY).matches;
    }
    return window.innerWidth <= MOBILE_TOOLTIP_MAX_WIDTH;
  }

  function _placeTooltip(tooltip, e, chart) {
    tooltip.style.display = "block";
    tooltip.style.visibility = "hidden";
    const rect = tooltip.getBoundingClientRect();

    if (chart && window.innerWidth <= MOBILE_TOOLTIP_MAX_WIDTH) {
      const chartRect = chart.getBoundingClientRect();
      const below = chartRect.bottom + 8;
      const top = below + rect.height > window.innerHeight ? chartRect.top - 8 - rect.height : below;
      tooltip.style.left = `${Math.max(8, Math.min(chartRect.left, window.innerWidth - 8 - rect.width))}px`;
      tooltip.style.top = `${Math.max(8, top)}px`;
      tooltip.style.visibility = "visible";
      return;
    }

    const ovfX = e.clientX + 15 + rect.width - window.innerWidth;
    const ovfY = e.clientY - 10 + rect.height - window.innerHeight;
    tooltip.style.left = ovfX > 0 ? `${Math.max(8, e.clientX - 15 - rect.width)}px` : `${e.clientX + 15}px`;
    tooltip.style.top = ovfY > 0 ? `${Math.max(8, e.clientY - 10 - rect.height)}px` : `${e.clientY - 10}px`;
    tooltip.style.visibility = "visible";
  }

  function _bindChartTooltip() {
    const container = document.getElementById("billing-chart-container");
    const tooltip = document.getElementById("billing-tooltip");
    if (!container || !tooltip) return;

    container.addEventListener("mousemove", (e) => {
      const group = e.target.closest(".billing-bar-group");
      if (!group) {
        tooltip.style.display = "none";
        return;
      }

      const date = group.dataset.date;
      const total = group.dataset.total;
      const cacheHit = group.dataset.cacheHit;
      const cacheMiss = group.dataset.cacheMiss;
      const output = group.dataset.output;

      tooltip.innerHTML = `
        <div class="tooltip-header">
          <span class="tooltip-date">${date}</span>
          <span class="tooltip-total-value">${total} tokens</span>
        </div>
        <div class="tooltip-row">
          <span class="tooltip-dot tooltip-total"></span>
          <span class="tooltip-label">${I18n.t("billing.totalTokens") || "Total Tokens"}</span>
          <span class="tooltip-value">${total}</span>
        </div>
        <div class="tooltip-row">
          <span class="tooltip-dot tooltip-cache-hit"></span>
          <span class="tooltip-label">${I18n.t("billing.inputCacheHit") || "Input (Hit)"}</span>
          <span class="tooltip-value">${cacheHit}</span>
        </div>
        <div class="tooltip-row">
          <span class="tooltip-dot tooltip-cache-miss"></span>
          <span class="tooltip-label">${I18n.t("billing.inputCacheMiss") || "Input (Miss)"}</span>
          <span class="tooltip-value">${cacheMiss}</span>
        </div>
        <div class="tooltip-row">
          <span class="tooltip-dot tooltip-output"></span>
          <span class="tooltip-label">${I18n.t("billing.output") || "Output"}</span>
          <span class="tooltip-value">${output}</span>
        </div>
      `;
      _placeTooltip(tooltip, e, container);
    });

    container.addEventListener("mouseleave", () => {
      tooltip.style.display = "none";
      tooltip.style.visibility = "";
    });
  }

  function _bindHeatmapTooltip() {
    const grid = document.getElementById("billing-heat-grid");
    const tooltip = document.getElementById("billing-tooltip");
    if (!grid || !tooltip) return;

    const showTooltip = (cell, e) => {
      if (!cell || cell.classList.contains("is-empty") || !cell.dataset.date) {
        tooltip.style.display = "none";
        return;
      }

      tooltip.innerHTML = `
        <div class="tooltip-header">
          <span class="tooltip-date">${cell.dataset.date}</span>
        </div>
        <div class="tooltip-row">
          <span class="tooltip-dot tooltip-total"></span>
          <span class="tooltip-label">${I18n.t("billing.totalTokens") || "Total Tokens"}</span>
          <span class="tooltip-value">${cell.dataset.tokens}</span>
        </div>
        <div class="tooltip-row">
          <span class="tooltip-label">${I18n.t("billing.cost") || "Cost"}</span>
          <span class="tooltip-value">${cell.dataset.cost}</span>
        </div>
      `;
      _placeTooltip(tooltip, e, grid);
    };

    grid.addEventListener("mousemove", (e) => {
      showTooltip(e.target.closest(".billing-heat-cell"), e);
    });

    grid.addEventListener("click", (e) => {
      if (!_isMobileChartLayout()) return;

      grid.querySelectorAll(".billing-heat-cell.is-active").forEach(cell => cell.classList.remove("is-active"));
      const cell = _nearestHeatmapCell(grid, e.clientX, e.clientY);
      if (cell && !cell.classList.contains("is-empty") && cell.dataset.date) {
        cell.classList.add("is-active");
      }
      showTooltip(cell, e);
    });

    grid.addEventListener("mouseleave", () => {
      tooltip.style.display = "none";
      tooltip.style.visibility = "";
    });
  }

  // Mobile heatmap cells are intentionally compact, so include the surrounding
  // gap in their logical hit area by snapping taps to the nearest week and day.
  function _nearestHeatmapCell(grid, clientX, clientY) {
    const nearestByRect = (elements, coordinate, startKey, endKey) => {
      let nearest = null;
      let nearestDistance = Infinity;
      elements.forEach(element => {
        const rect = element.getBoundingClientRect();
        const distance = coordinate < rect[startKey]
          ? rect[startKey] - coordinate
          : coordinate > rect[endKey] ? coordinate - rect[endKey] : 0;
        if (distance < nearestDistance) {
          nearest = element;
          nearestDistance = distance;
        }
      });
      return nearest;
    };

    const week = nearestByRect(
      Array.from(grid.querySelectorAll(".billing-heat-week")),
      clientX,
      "left",
      "right"
    );
    if (!week) return null;

    return nearestByRect(
      Array.from(week.querySelectorAll(".billing-heat-cell")),
      clientY,
      "top",
      "bottom"
    );
  }

  function _scrollHeatmapToLatest() {
    if (!_isMobileChartLayout()) return;
    const scroller = document.querySelector(".billing-heatmap-year .billing-heat-year-wrap");
    if (scroller) scroller.scrollLeft = scroller.scrollWidth;
  }

  // Even with larger mobile dots, a single point is too small to target reliably.
  // Snap to the nearest point on the x axis so the whole column is clickable.
  function _nearestTrendDot(svg, clientX, clientY) {
    const count = parseInt(svg.dataset.count, 10);
    const xStep = parseFloat(svg.dataset.xStep);
    const plotLeft = parseFloat(svg.dataset.plotLeft);
    if (!count || !xStep) return null;
    const ctm = svg.getScreenCTM();
    if (!ctm) return null;
    const point = svg.createSVGPoint();
    point.x = clientX;
    point.y = clientY;
    const x = point.matrixTransform(ctm.inverse()).x;
    const index = Math.max(0, Math.min(count - 1, Math.round((x - plotLeft) / xStep)));
    return svg.querySelector(`.billing-trend-dot[data-index="${index}"]`);
  }

  function _bindTrendTooltip() {
    const svg = document.querySelector(".billing-trend-svg");
    const tooltip = document.getElementById("billing-tooltip");
    if (!svg || !tooltip) return;

    const crosshairX = svg.querySelector(".billing-trend-crosshair-x");
    const crosshairY = svg.querySelector(".billing-trend-crosshair-y");

    const showTooltip = (e) => {
      const dot = _nearestTrendDot(svg, e.clientX, e.clientY);
      if (!dot) {
        tooltip.style.display = "none";
        return;
      }
      svg.querySelectorAll(".billing-trend-dot.is-active").forEach(d => d.classList.remove("is-active"));
      dot.classList.add("is-active");
      if (crosshairX && crosshairY) {
        const cx = dot.getAttribute("cx");
        const cy = dot.getAttribute("cy");
        crosshairX.setAttribute("x1", cx);
        crosshairX.setAttribute("x2", cx);
        crosshairY.setAttribute("y1", cy);
        crosshairY.setAttribute("y2", cy);
        crosshairX.classList.add("is-visible");
        crosshairY.classList.add("is-visible");
      }
      tooltip.innerHTML = `
        <div class="tooltip-header">
          <span class="tooltip-date">${dot.dataset.date}</span>
        </div>
        <div class="tooltip-row">
          <span class="tooltip-label">${I18n.t("billing.cost") || "Cost"}</span>
          <span class="tooltip-value">${dot.dataset.cost}</span>
        </div>
      `;
      _placeTooltip(tooltip, e, svg);
    };

    svg.addEventListener("mousemove", showTooltip);
    svg.addEventListener("pointerdown", (e) => {
      if (e.pointerType !== "mouse") showTooltip(e);
    });

    svg.addEventListener("mouseleave", () => {
      tooltip.style.display = "none";
      tooltip.style.visibility = "";
      svg.querySelectorAll(".billing-trend-dot.is-active").forEach(d => d.classList.remove("is-active"));
      svg.querySelectorAll(".billing-trend-crosshair").forEach(l => l.classList.remove("is-visible"));
    });
  }

  // ── Section renderers ────────────────────────────────────────────────────────

  function _getCacheHitRate() {
    return _cacheHitRateOf(BillingStore.state.summary);
  }

  // Only rendered for users whose models run on openclacky keys — a balance
  // sourced from another provider's key would be meaningless.
  function _renderBalance() {
    const balance = BillingStore.state.balance;
    if (!balance || !balance.available) return "";

    // `sufficient` comes from the platform (is_available). Older platform builds
    // omit it, so fall back to the gateway minimum of $0.10 (llm_proxy
    // minimumCreditBalance, mirrored by User::MINIMUM_CREDIT_BALANCE).
    const low = balance.sufficient === false ||
      (balance.sufficient == null && balance.balance <= 0.1);
    const title = low
      ? (I18n.t("billing.balance.low") || "Below the gateway minimum: requests will be rejected")
      : (I18n.t("billing.balance.tooltip") || "OpenClacky account balance");

    return `<span class="billing-balance${low ? " is-low" : ""}" title="${_esc(title)}"><span class="billing-balance-label">${I18n.t("billing.balance") || "OpenClacky balance"}</span><strong>${Billing.getCurrencySymbol()}${_formatBalance(Billing.convertCost(balance.balance))}</strong><a class="billing-balance-topup" href="https://www.openclacky.com/recharges/new" target="_blank" rel="noopener">${I18n.t("billing.balance.topup") || "Top up"}</a></span>`;
  }

  function _formatBalance(amount) {
    if (amount == null) return "0.00";
    return amount.toFixed(2);
  }

  function _formatCompact(num) {
    if (num == null || num === 0) return "0";
    if (num >= 1000000) return (num / 1000000).toFixed(1) + "M";
    if (num >= 1000) return (num / 1000).toFixed(1) + "K";
    return num.toLocaleString();
  }

  function _renderTokenBreakdown() {
    const summary = BillingStore.state.summary;
    const totalTokens = summary.total_tokens || 0;
    const promptTokens = summary.prompt_tokens || 0;
    const completionTokens = summary.completion_tokens || 0;
    const cacheReadTokens = summary.cache_read_tokens || 0;
    const cacheMissTokens = Math.max(promptTokens - cacheReadTokens, 0);

    return `
      <div class="billing-section billing-token-section">
        <h3>${I18n.t("billing.tokenBreakdown") || "Token Breakdown"}</h3>
        <div class="billing-token-bars">
          <div class="billing-token-bar-item">
            <div class="billing-token-bar-header">
              <span class="billing-token-bar-label">${I18n.t("billing.totalTokens") || "Total Tokens"}</span>
              <span class="billing-token-bar-value">${_formatCompact(totalTokens)}</span>
            </div>
            <div class="billing-token-bar-track">
              <div class="billing-token-bar-fill billing-bar-total" style="width: 100%"></div>
            </div>
          </div>
          <div class="billing-token-bar-item">
            <div class="billing-token-bar-header">
              <span class="billing-token-bar-label">${I18n.t("billing.inputCacheHit") || "Input (Hit)"}</span>
              <span class="billing-token-bar-value">${_formatCompact(cacheReadTokens)}</span>
            </div>
            <div class="billing-token-bar-track">
              <div class="billing-token-bar-fill billing-bar-cache-read" style="width: ${_getTokenPercent(cacheReadTokens, totalTokens)}%"></div>
            </div>
          </div>
          <div class="billing-token-bar-item">
            <div class="billing-token-bar-header">
              <span class="billing-token-bar-label">${I18n.t("billing.inputCacheMiss") || "Input (Miss)"}</span>
              <span class="billing-token-bar-value">${_formatCompact(cacheMissTokens)}</span>
            </div>
            <div class="billing-token-bar-track">
              <div class="billing-token-bar-fill billing-bar-cache-miss" style="width: ${_getTokenPercent(cacheMissTokens, totalTokens)}%"></div>
            </div>
          </div>
          <div class="billing-token-bar-item">
            <div class="billing-token-bar-header">
              <span class="billing-token-bar-label">${I18n.t("billing.output") || "Output"}</span>
              <span class="billing-token-bar-value">${_formatCompact(completionTokens)}</span>
            </div>
            <div class="billing-token-bar-track">
              <div class="billing-token-bar-fill billing-bar-completion" style="width: ${_getTokenPercent(completionTokens, totalTokens)}%"></div>
            </div>
          </div>
        </div>
      </div>
    `;
  }

  function _getTokenPercent(value, total) {
    if (!total || total === 0) return 0;
    return Math.min((value / total) * 100, 100).toFixed(1);
  }

  function _renderModelBreakdown() {
    const summary = BillingStore.state.summary;
    const hasData = summary.by_model && Object.keys(summary.by_model).length > 0;

    if (!hasData) {
      return `
        <div class="billing-section billing-model-section">
          <h3>${I18n.t("billing.byModel") || "Model Cost"}</h3>
          <div class="billing-model-empty">${I18n.t("billing.noData") || "No data"}</div>
        </div>
      `;
    }

    const entries = Object.entries(summary.by_model)
      .filter(([_, data]) => (typeof data === "object" ? data.cost : data) > 0)
      .sort((a, b) => (b[1].cost || b[1]) - (a[1].cost || a[1]));

    const totalCost = entries.reduce((sum, [, data]) => sum + (typeof data === "object" ? data.cost : data), 0) || 1;

    const rows = entries.map(([model, data]) => {
      const cost = typeof data === "object" ? data.cost : data;
      const requests = typeof data === "object" ? data.requests : 0;
      const percent = ((cost / totalCost) * 100).toFixed(1);
      return `
        <div class="billing-model-row">
          <div class="billing-model-info">
            <span class="billing-model-name">${_esc(model)}</span>
            <span class="billing-model-meta">${requests} ${I18n.t("billing.requests") || "requests"}</span>
          </div>
          <div class="billing-model-bar-track">
            <div class="billing-model-bar-fill" style="width: ${percent}%"></div>
          </div>
          <div class="billing-model-cost">${Billing.getCurrencySymbol()}${_formatCost(Billing.convertCost(cost))}</div>
        </div>
      `;
    }).join("");

    return `
      <div class="billing-section billing-model-section">
        <h3>${I18n.t("billing.byModel") || "Model Cost"}</h3>
        <div class="billing-model-list">
          ${rows}
        </div>
      </div>
    `;
  }

  function _renderHeatmap() {
    const days = _heatmapDays();
    if (!days || days.length === 0) {
      return `<div class="billing-chart-card billing-chart-wide"><div class="billing-chart-empty">${I18n.t("billing.noData") || "No data available"}</div></div>`;
    }

    const maxTok = Math.max(...days.map(d => d.tokens), 1);
    
    // Build GitHub-style grid: weeks as columns, days as rows
    const firstDate = new Date(days[0].date + "T00:00:00");
    const lastDate = new Date(days[days.length - 1].date + "T00:00:00");
    const firstDow = firstDate.getDay(); // 0=Sunday
    
    // Calculate total weeks needed
    const totalDays = days.length;
    const weeksCount = Math.ceil((totalDays + firstDow) / 7);
    
    // Build weeks array (each week has 7 days)
    const weeks = [];
    for (let w = 0; w < weeksCount; w++) {
      const week = [];
      for (let d = 0; d < 7; d++) {
        const dayIndex = w * 7 + d - firstDow;
        if (dayIndex < 0 || dayIndex >= totalDays) {
          week.push(null); // empty cell
        } else {
          week.push(days[dayIndex]);
        }
      }
      weeks.push(week);
    }
    
    // Build month labels
    const monthLabels = [];
    let currentMonth = -1;
    let monthStartCol = 0;
    weeks.forEach((week, colIndex) => {
      const firstDay = week.find(d => d !== null);
      if (firstDay) {
        const date = new Date(firstDay.date + "T00:00:00");
        const month = date.getMonth();
        if (month !== currentMonth) {
          if (colIndex > 0) {
            monthLabels.push({ month: currentMonth, start: monthStartCol, end: colIndex });
          }
          currentMonth = month;
          monthStartCol = colIndex;
        }
      }
    });
    if (currentMonth >= 0) {
      monthLabels.push({ month: currentMonth, start: monthStartCol, end: weeks.length });
    }
    
    const monthNames = I18n.lang() === "zh" 
      ? ["一月", "二月", "三月", "四月", "五月", "六月", "七月", "八月", "九月", "十月", "十一月", "十二月"]
      : ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
    
    const monthHeader = monthLabels.map(m => {
      const span = m.end - m.start;
      if (span < 2) return ''; // skip months too narrow to hold a label
      const left = (m.start / weeks.length) * 100;
      const width = (span / weeks.length) * 100;
      return `<span class="billing-heat-month" style="left: ${left}%; width: calc(${width}% - 3px)">${monthNames[m.month]}</span>`;
    }).join('');
    
    // Build grid cells by weeks
    const grid = weeks.map(week => {
      const col = week.map(day => {
        if (!day) {
          return '<div class="billing-heat-cell is-empty"></div>';
        }
        const ratio = day.tokens / maxTok;
        const lvl = day.tokens === 0 ? 0 : ratio >= 0.75 ? 5 : ratio >= 0.5 ? 4 : ratio >= 0.25 ? 3 : ratio >= 0.08 ? 2 : 1;
        const costStr = `${Billing.getCurrencySymbol()}${_formatCost(Billing.convertCost(day.cost))}`;
        return `<div class="billing-heat-cell" data-level="${lvl}" data-date="${day.date}" data-tokens="${_formatCompact(day.tokens)}" data-cost="${costStr}"></div>`;
      }).join('');
      return `<div class="billing-heat-week">${col}</div>`;
    }).join('');

    const dowLabels = (I18n.t("billing.heatmap.dow") || "S,M,T,W,T,F,S").split(",");
    const dowHeader = [0, 1, 2, 3, 4, 5, 6].map(i =>
      `<span class="billing-heat-dow">${i % 2 === 1 ? _esc((dowLabels[i] || "").trim()) : ""}</span>`
    ).join("");

    return `
      <div class="billing-chart-card billing-heatmap-card billing-heatmap-year">
        <div class="billing-chart-header">
          <h4>${I18n.t("billing.heatmap.title") || "Activity"}</h4>
          <div class="billing-heat-legend">
            <span>${I18n.t("billing.heatmap.less") || "Less"}</span>
            <span class="billing-heat-cell" data-level="1"></span>
            <span class="billing-heat-cell" data-level="2"></span>
            <span class="billing-heat-cell" data-level="3"></span>
            <span class="billing-heat-cell" data-level="4"></span>
            <span class="billing-heat-cell" data-level="5"></span>
            <span>${I18n.t("billing.heatmap.more") || "More"}</span>
          </div>
        </div>
        <div class="billing-heat-year-wrap">
          <div class="billing-heat-dow-year">${dowHeader}</div>
          <div class="billing-heat-content">
            <div class="billing-heat-months">${monthHeader}</div>
            <div class="billing-heat-grid-year" id="billing-heat-grid">${grid}</div>
          </div>
        </div>
      </div>
    `;
  }

  function _smoothPath(pts, tension) {
    if (pts.length < 2) return "";
    let d = `M ${pts[0].x} ${pts[0].y}`;
    for (let i = 0; i < pts.length - 1; i++) {
      const p0 = pts[i - 1] || pts[i];
      const p1 = pts[i];
      const p2 = pts[i + 1];
      const p3 = pts[i + 2] || p2;
      const c1x = p1.x + (p2.x - p0.x) * tension;
      const c1y = p1.y + (p2.y - p0.y) * tension;
      const c2x = p2.x - (p3.x - p1.x) * tension;
      const c2y = p2.y - (p3.y - p1.y) * tension;
      d += ` C ${c1x.toFixed(2)} ${c1y.toFixed(2)}, ${c2x.toFixed(2)} ${c2y.toFixed(2)}, ${p2.x.toFixed(2)} ${p2.y.toFixed(2)}`;
    }
    return d;
  }

  function _renderCostTrend() {
    const daily = BillingStore.state.daily;
    if (!daily || daily.length < 2) {
      return `<div class="billing-chart-card billing-trend-card"><div class="billing-chart-empty">${I18n.t("billing.noData") || "No data available"}</div></div>`;
    }

    const days = daily.slice(-30);
    const costs = days.map(d => Billing.convertCost(d.cost || 0));
    const maxCost = Math.max(...costs, 0.0001);
    const minCost = Math.min(...costs);

    const mobileLayout = _isMobileChartLayout();
    const contentWidth = document.getElementById("billing-content")?.clientWidth || window.innerWidth;
    const pad = mobileLayout
      ? { top: 14, right: 12, bottom: 26, left: 58 }
      : { top: 12, right: 16, bottom: 20, left: 48 };
    const w = mobileLayout ? Math.max(240, contentWidth - 30) : 400;
    const h = mobileLayout ? 160 : 100;
    const dotRadius = mobileLayout ? 4 : 3;
    const plotW = w - pad.left - pad.right;
    const plotH = h - pad.top - pad.bottom;

    const range = maxCost - minCost || 1;
    const xStep = days.length > 1 ? plotW / (days.length - 1) : plotW;
    const pts = costs.map((c, i) => ({
      x: pad.left + i * xStep,
      y: pad.top + plotH - ((c - minCost) / range) * plotH
    }));

    const linePath = _smoothPath(pts, 0.18);
    const areaPath = pts.length > 0
      ? `${linePath} L ${pts[pts.length - 1].x.toFixed(2)} ${pad.top + plotH} L ${pts[0].x.toFixed(2)} ${pad.top + plotH} Z`
      : "";

    const yTicks = 3;
    const yLabels = Array.from({ length: yTicks + 1 }, (_, i) => {
      const val = minCost + (range / yTicks) * i;
      const y = pad.top + plotH - ((val - minCost) / range) * plotH;
      return { val, y };
    });

    const showEvery = days.length > 20 ? 10 : days.length > 10 ? 5 : days.length > 5 ? 3 : 1;
    const xLabels = [];
    let lastX = -50;
    days.forEach((d, i) => {
      if (i % showEvery !== 0 && i !== days.length - 1) return;
      const x = pad.left + i * xStep;
      if (x - lastX < 40) return;
      lastX = x;
      xLabels.push({ date: d.date.slice(5), x });
    });

    const currencySymbol = Billing.getCurrencySymbol();

    return `
      <div class="billing-chart-card billing-trend-card">
        <div class="billing-chart-header">
          <h4>${I18n.t("billing.costTrend") || "Cost Trend"}</h4>
        </div>
        <div class="billing-trend-chart">
          <svg viewBox="0 0 ${w} ${h}" preserveAspectRatio="xMidYMid meet" class="billing-trend-svg" data-plot-left="${pad.left}" data-x-step="${xStep}" data-count="${costs.length}">
            ${yLabels.map(l => `
              <line x1="${pad.left}" y1="${l.y}" x2="${w - pad.right}" y2="${l.y}" class="billing-trend-grid-line" />
              <text x="${pad.left - 6}" y="${l.y + 4}" class="billing-trend-y-label">${currencySymbol}${_formatCost(l.val)}</text>
            `).join("")}
            ${xLabels.map(l => `
              <text x="${l.x}" y="${h - 4}" class="billing-trend-x-label">${l.date}</text>
            `).join("")}
            <defs>
              <linearGradient id="billing-trend-grad" x1="0" y1="0" x2="0" y2="1">
                <stop offset="0%" stop-color="#4f46e5" stop-opacity="0.15" />
                <stop offset="100%" stop-color="#4f46e5" stop-opacity="0.02" />
              </linearGradient>
            </defs>
            <path d="${areaPath}" fill="url(#billing-trend-grad)" class="billing-trend-area" />
            <line class="billing-trend-crosshair billing-trend-crosshair-x" x1="0" y1="${pad.top}" x2="0" y2="${pad.top + plotH}" />
            <line class="billing-trend-crosshair billing-trend-crosshair-y" x1="${pad.left}" y1="0" x2="${w - pad.right}" y2="0" />
            <path d="${linePath}" fill="none" class="billing-trend-line" />
            ${costs.map((c, i) => `
              <circle cx="${pts[i].x.toFixed(2)}" cy="${pts[i].y.toFixed(2)}" r="${dotRadius}" class="billing-trend-dot" data-index="${i}" data-date="${days[i].date}" data-cost="${currencySymbol}${_formatCost(c)}" />
            `).join("")}
          </svg>
        </div>
      </div>
    `;
  }

  function _renderCombinedChart() {
    const daily = BillingStore.state.daily;
    if (!daily || daily.length === 0) {
      return `<div class="billing-chart-card billing-chart-wide"><div class="billing-chart-empty">${I18n.t("billing.noData") || "No data available"}</div></div>`;
    }

    const recentDays = daily.slice(-14);
    const maxInput = Math.max(...recentDays.map(d => d.prompt_tokens || 0), 1);
    const maxOutput = Math.max(...recentDays.map(d => d.completion_tokens || 0), 1);
    const maxVal = Math.max(maxInput, maxOutput);

    const chartHeight = 120;

    const chartBars = recentDays.map((d, i) => {
      const cacheHit = d.cache_read_tokens || 0;
      const totalPrompt = d.prompt_tokens || 0;
      const cacheMiss = Math.max(totalPrompt - cacheHit, 0);
      const output = d.completion_tokens || 0;
      const totalInput = totalPrompt;
      const totalTokens = totalInput + output;

      const cacheHitPx = Math.max((cacheHit / maxVal) * chartHeight, cacheHit > 0 ? 2 : 0);
      const cacheMissPx = Math.max((cacheMiss / maxVal) * chartHeight, cacheMiss > 0 ? 2 : 0);
      const outputPx = Math.max((output / maxVal) * chartHeight, output > 0 ? 2 : 0);
      const date = d.date.slice(5);
      const showLabel = i % 2 === 0 || i === recentDays.length - 1;

      const tooltipData = `data-date="${d.date}" data-total="${_formatCompact(totalTokens)}" data-cache-hit="${_formatCompact(cacheHit)}" data-cache-miss="${_formatCompact(cacheMiss)}" data-output="${_formatCompact(output)}"`;

      return `
        <div class="billing-bar-group" ${tooltipData}>
          <div class="billing-bar-pair">
            <div class="billing-input-stack">
              <div class="billing-cache-hit" style="height: ${cacheHitPx}px"></div>
              <div class="billing-cache-miss" style="height: ${cacheMissPx}px"></div>
            </div>
            <div class="billing-output-bar" style="height: ${outputPx}px"></div>
          </div>
          ${showLabel ? `<span class="billing-bar-date">${date}</span>` : '<span class="billing-bar-date"></span>'}
        </div>
      `;
    }).join("");

    return `
      <div class="billing-chart-card billing-chart-wide">
        <div class="billing-chart-header">
          <h4>${I18n.t("billing.dailyUsage") || "Token Usage Trend"}</h4>
          <div class="billing-chart-legends">
            <span class="billing-chart-legend">
              <span class="billing-legend-dot billing-legend-total"></span>
              ${I18n.t("billing.totalTokens") || "Total Tokens"}
            </span>
            <span class="billing-chart-legend">
              <span class="billing-legend-dot billing-legend-cache-hit"></span>
              ${I18n.t("billing.inputCacheHit") || "Input (Hit)"}
            </span>
            <span class="billing-chart-legend">
              <span class="billing-legend-dot billing-legend-cache-miss"></span>
              ${I18n.t("billing.inputCacheMiss") || "Input (Miss)"}
            </span>
            <span class="billing-chart-legend">
              <span class="billing-legend-dot billing-legend-output"></span>
              ${I18n.t("billing.output") || "Output"}
            </span>
          </div>
        </div>
        <div class="billing-combined-chart" id="billing-chart-container">
          ${chartBars}
        </div>
      </div>
      <div class="billing-chart-tooltip" id="billing-tooltip"></div>
    `;
  }

  function _renderSessionList() {
    const sessions = BillingStore.state.sessions;
    if (!sessions || sessions.length === 0) {
      return `
        <div class="billing-sessions-section">
          <h3>${I18n.t("billing.sessions") || "Sessions"}</h3>
          <div class="billing-sessions-empty">${I18n.t("billing.noSessions") || "No session data"}</div>
        </div>
      `;
    }

    const rows = sessions.map((s, index) => {
      const sessionId = s.session_id || "unknown";
      const isDeleted = s.is_deleted;
      const sessionName = s.session_name || sessionId;
      const displayName = isDeleted ? (I18n.t("billing.deletedSessions") || "已删除会话") : (sessionName.length > 25 ? sessionName.slice(0, 25) + "..." : sessionName);
      const totalCost = Billing.convertCost(s.total_cost || 0);
      const totalTokens = s.total_tokens || 0;
      const promptTokens = s.prompt_tokens || 0;
      const cacheHit = s.cache_read_tokens || 0;
      const cacheMiss = Math.max(promptTokens - cacheHit, 0);
      const completionTokens = s.completion_tokens || 0;
      const requests = s.requests || 0;
      const models = (s.models || []).join(", ");
      const lastRequest = s.last_request ? new Date(s.last_request).toLocaleString() : "-";
      const rowClass = isDeleted ? "billing-session-row billing-session-deleted" : "billing-session-row";

      return `
        <div class="${rowClass}" data-session-id="${_esc(sessionId)}">
          <div class="billing-cell billing-cell-index">${index + 1}</div>
          <div class="billing-cell billing-cell-session" data-tooltip="${_esc(sessionName)}" data-tooltip-pos="top">
            <span class="billing-cell-main">${_esc(displayName)}</span>
            <span class="billing-cell-sub">${requests} ${I18n.t("billing.requests") || "req"} · ${_esc(models)}</span>
          </div>
          <div class="billing-cell billing-cell-number billing-cell-total">${_formatCompact(totalTokens)}</div>
          <div class="billing-cell billing-cell-number billing-cell-hit">${_formatCompact(cacheHit)}</div>
          <div class="billing-cell billing-cell-number billing-cell-miss">${_formatCompact(cacheMiss)}</div>
          <div class="billing-cell billing-cell-number billing-cell-output">${_formatCompact(completionTokens)}</div>
          <div class="billing-cell billing-cell-cost">${Billing.getCurrencySymbol()}${_formatCost(totalCost)}</div>
          <div class="billing-cell billing-cell-time">${lastRequest}</div>
          <div class="billing-session-numbers-row">
            <span class="billing-cell-number">${_formatCompact(totalTokens)} tok</span>
            <span class="billing-cell-number billing-cell-hit">${_formatCompact(cacheHit)} hit</span>
            <span class="billing-cell-number billing-cell-output">${_formatCompact(completionTokens)} out</span>
            <span class="billing-cell-cost">${Billing.getCurrencySymbol()}${_formatCost(totalCost)}</span>
            <span class="billing-cell-time">${lastRequest}</span>
          </div>
        </div>
      `;
    }).join("");

    return `
      <div class="billing-sessions-section">
        <h3>${I18n.t("billing.sessions") || "Sessions"}</h3>
        <div class="billing-sessions-header">
          <span class="billing-cell billing-cell-index">#</span>
          <span class="billing-cell billing-cell-session">${I18n.t("billing.sessionId") || "Session"}</span>
          <span class="billing-cell billing-cell-number">${I18n.t("billing.headerTotal") || "总消耗"}</span>
          <span class="billing-cell billing-cell-number">${I18n.t("billing.headerHit") || "命中"}</span>
          <span class="billing-cell billing-cell-number">${I18n.t("billing.headerMiss") || "未命中"}</span>
          <span class="billing-cell billing-cell-number">${I18n.t("billing.headerOutput") || "输出"}</span>
          <span class="billing-cell billing-cell-cost">${I18n.t("billing.cost") || "Cost"}</span>
          <span class="billing-cell billing-cell-time">${I18n.t("billing.lastRequest") || "Time"}</span>
        </div>
        <div class="billing-sessions-list">
          ${rows}
        </div>
      </div>
    `;
  }

  // ── Helpers ───────────────────────────────────────────────────────────────

  function _formatCost(cost) {
    if (cost == null || cost === 0) return "0.0000";
    return cost.toFixed(4);
  }

  function _formatNumber(num) {
    if (num == null || num === 0) return "0";
    return num.toLocaleString();
  }

  function _periodLabel(period) {
    const labels = {
      day: I18n.t("billing.period.day") || "Today",
      week: I18n.t("billing.period.week") || "This Week",
      month: I18n.t("billing.period.month") || "This Month",
      year: I18n.t("billing.period.year") || "This Year",
      all: I18n.t("billing.period.all") || "All Time"
    };
    return labels[period] || period;
  }

  function _esc(str) {
    if (!str) return "";
    const div = document.createElement("div");
    div.textContent = str;
    return div.innerHTML;
  }

  function _subscribe() {
    Billing.on("billing:loading", _onLoading);
    Billing.on("billing:changed", _render);
    Billing.on("billing:error", _onError);
    Billing.on("billing:actionError", _onActionError);
    document.addEventListener("currencychange", () => Billing.refreshView());
    document.getElementById("header-print-receipt")?.addEventListener("click", _openScorecardShare);
    window.matchMedia?.(MOBILE_CHART_MEDIA_QUERY).addEventListener?.("change", _render);
  }

  return { init: _subscribe };
})();

BillingView.init();
