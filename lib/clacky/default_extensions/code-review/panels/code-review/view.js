// ── Official panel: code review ────────────────────────────────────────────
//
// GitHub pull requests across every repository the user can see, rendered in
// the right-hand aside: filterable list (section + density), pull request
// detail (summary / activity / checks), the per-file diff, plus the actions
// that hand a PR to the chat (review prompt), approve it, or comment on it.
//
// ─────────────────────────────────────────────────────────────────────────
(() => {
  if (!window.Clacky || !Clacky.ext) return;

  const API_BASE = "/api/ext/code-review";
  const INSTALL_URL = "https://github.com/apps/openclacky-code-review/installations/new";
  const SLOT = "session.aside";
  const TAB_ID = "code-review";
  const ASIDE_WIDTH = 600;
  const LIST_LIMIT = 30;
  const SECTION_KEY = "clacky.codeReview.section";
  const DENSITY_KEY = "clacky.codeReview.density";
  const MERGE_METHOD_KEY = "clacky.codeReview.mergeMethod";
  const MERGE_METHODS = ["merge", "squash", "rebase"];
  const REFRESH_AFTER_MS = 60 * 1000;
  const ACCESS_POLL_MS = 5000;
  const REVIEW_POLL_MS = 2500;
  const MAX_ACTIVITY = 40;
  const MAX_DIFF_LINES = 800;
  const SECTIONS = ["recent", "created", "review_requested", "team_review_requested", "merged"];
  const DENSITIES = ["compact", "detailed"];
  const MENU_SELECTOR = ".cr-popover, .cr-menu-btn, .cr-account-btn";
  const DEFAULT_REVIEW_PROMPTS = {
    zh: "请针对 {url} 运行一次私密审查。查找可修复的缺陷，并评估整体影响。不要修改代码，也不要代表我发送或发布任何内容。",
    en: "Run a private review of {url}. Find fixable defects and assess the overall impact. Don't modify code or send or publish anything on my behalf."
  };

  const I18N = {
    zh: {
      tab: "代码审查",
      "section.recent": "最近",
      "section.created": "我创建的",
      "section.review_requested": "待我审查",
      "section.team_review_requested": "需要我的团队审查",
      "section.merged": "最近合并",
      "density.compact": "紧凑",
      "density.detailed": "详细",
      "menu.view": "视图",
      "menu.section": "板块",
      "action.refresh": "刷新",
      "action.filter": "视图与板块",
      "action.back": "返回列表",
      "action.openGithub": "在 GitHub 打开",
      "action.disconnect": "断开连接",
      "action.retry": "重试",
      "action.connect": "连接 GitHub",
      "action.connecting": "正在连接…",
      "action.cancel": "取消授权",
      "action.copy": "复制验证码",
      "action.copied": "已复制",
      "action.openAuth": "打开 GitHub 授权",
      "action.installApp": "安装 GitHub App",
      "state.open": "已打开",
      "state.merged": "已合并",
      "state.closed": "已关闭",
      "state.draft": "草稿",
      loading: "加载中…",
      "list.empty": "暂时没有 Pull Request",
      "list.empty.hint": "换个板块，或稍后刷新看看",
      "list.error": "加载 Pull Request 失败：{message}",
      "list.permission": "GitHub App 未安装或权限不足（读不到私有仓库的代码与检查状态）",
      "detail.loading": "加载 Pull Request 详情…",
      "detail.error": "加载详情失败：{message}",
      "detail.tab.summary": "摘要",
      "detail.tab.files": "更改",
      "detail.opened": "{login} 创建于 {time}",
      "detail.reviewers": "请求审查",
      "detail.body.empty": "没有描述",
      "detail.activity": "活动",
      "detail.activity.empty": "还没有活动",
      "detail.team": "{name} 团队",
      "checks.none": "没有检查",
      "checks.passed": "{n} 项检查已通过",
      "checks.failed": "{n} 项检查未通过",
      "checks.pending": "{n} 项检查进行中",
      "checks.short.success": "通过",
      "checks.short.failure": "未通过",
      "checks.short.pending": "进行中",
      "activity.opened": "创建了此 Pull Request",
      "activity.commit": "推送了提交 {sha}",
      "activity.commitMessage": "推送了提交 {sha} {message}",
      "activity.review": "提交了审查：{state}",
      "activity.comment": "发表了评论",
      "review.approved": "已批准",
      "review.changes_requested": "请求修改",
      "review.commented": "已评论",
      "review.dismissed": "已忽略",
      "review.reviewed": "已审查",
      "files.summary": "{n} 个文件，+{add} −{del}",
      "files.loading": "加载文件更改…",
      "files.error": "加载文件更改失败：{message}",
      "files.empty": "没有文件更改",
      "files.expandAll": "全部展开",
      "files.collapseAll": "全部收起",
      "files.nodiff": "无法显示差异（二进制文件或改动过大）",
      "files.truncated": "（差异过长，已截断）",
      "action.review": "审查",
      "action.reviewing": "审查中…",
      "action.rereview": "重新审查",
      "action.approve": "批准",
      "action.approving": "批准中…",
      "action.approved": "已批准",
      "action.merge": "合并",
      "action.merging": "合并中…",
      "action.merged": "已合并",
      "action.dismiss": "取消",
      "action.save": "保存",
      "action.editPrompt": "审查提示词…",
      "detail.approve.title": "批准这个 PR？",
      "detail.approve.body": "将在 GitHub 上以 {login} 的身份批准 {repo} #{number}，该操作对所有人可见。",
      "detail.approve.failed": "批准失败：{message}",
      "detail.approve.unavailable": "当前状态无法批准",
      "detail.merge.title": "合并这个 PR？",
      "detail.merge.body": "将把 {head} 合并到 {base}（{repo} #{number}），合并后无法撤销。",
      "detail.merge.failed": "合并失败：{message}",
      "detail.merge.blocked": "合并失败：PR 当前无法合并（存在冲突，或未满足分支保护的检查／审批要求）。",
      "detail.merge.unavailable": "当前状态无法合并",
      "detail.merge.conflict": "存在冲突，无法合并",
      "detail.merge.method": "合并方式",
      "detail.merge.method.default": "仓库默认",
      "detail.merge.method.merge": "合并提交",
      "detail.merge.method.squash": "压缩合并",
      "detail.merge.method.rebase": "变基合并",
      "detail.merge.desc.default": "按仓库设置里配置的默认方式合并",
      "detail.merge.desc.merge": "该分支的所有提交通过一个合并提交并入 {base}",
      "detail.merge.desc.squash": "该分支的提交压缩成一个提交并入 {base}",
      "detail.merge.desc.rebase": "该分支的提交变基后逐个并入 {base}",
      "review.title": "AI 审查",
      "review.running": "正在审查…",
      "review.doneAt": "完成于 {time}",
      "review.failedAt": "审查未完成",
      "review.runningHint": "不需要守着，可以先去做别的；审查完成后结果会出现在这里。",
      "review.viewSession": "查看会话",
      "review.retry": "重试",
      "review.sessionName": "审查 {repo}",
      "review.startFailed": "启动审查失败：{message}",
      "review.emptySummary": "审查没有留下结论。",
      "review.failedHint": "可以打开会话看看过程，或再试一次。",
      "review.fail.timeout": "审查超时，已停止等待。",
      "review.fail.empty": "审查没有产生结论。",
      "review.fail.ended": "审查会话已结束，没有产生结论。",
      "list.reviewed": "已审查",
      "list.reviewing": "审查中",
      "comment.placeholder": "写评论…",
      "comment.trigger": "评论",
      "comment.cancel": "取消",
      "comment.submit": "评论",
      "comment.failed": "评论失败：{message}",
      "comment.hint": "⌘/Ctrl + Enter 发送",
      "prompt.title": "自定义审查提示词",
      "prompt.intro": "点击「审查」后，这段提示会在一个独立的审查会话里执行。可用占位符：{url}、{repo}、{number}、{title}。",
      "prompt.reset": "恢复默认",
      "prompt.saved": "已保存",
      "prompt.failed": "保存失败：{message}",
      "connect.unavailable": "当前版本尚未启用 GitHub 授权。",
      "connect.intro": "连接你的 GitHub 账号，跨仓库查看「待我审查」「我创建的」等 Pull Request，并可直接批准和评论。",
      "access.notInstalled": "这个仓库还没有安装 GitHub App，安装后才能批准和评论。",
      "connect.service": "连不上 Clacky 服务，请确认 OpenClacky 正在运行后重试。",
      "connect.network": "连不上 GitHub，请检查网络或代理后重试。",
      "connect.expired": "GitHub 授权已失效，请重新连接。",
      "connect.disconnected": "已断开 GitHub 连接。",
      "flow.title": "在浏览器里完成授权",
      "flow.intro": "打开 GitHub，输入下面的验证码并批准访问。",
      "flow.hint": "等待授权中… 授权完成后会自动连接。",
      "flow.retrying": "网络有些波动，正在自动重试…",
      "flow.expired": "验证码已过期，请重新连接。",
      "flow.denied": "你在 GitHub 上拒绝了授权。",
      "flow.failed": "授权失败：{message}",
      "time.justNow": "刚刚",
      "time.minutesAgo": "{n} 分钟前",
      "time.hoursAgo": "{n} 小时前",
      "time.daysAgo": "{n} 天前",
      "account.readonly": "已授权 GitHub",
      "account.unknown": "GitHub 账号"
    },
    en: {
      tab: "Code review",
      "section.recent": "Recent",
      "section.created": "Created by me",
      "section.review_requested": "Review requested",
      "section.team_review_requested": "Team review requested",
      "section.merged": "Recently merged",
      "density.compact": "Compact",
      "density.detailed": "Detailed",
      "menu.view": "View",
      "menu.section": "Section",
      "action.refresh": "Refresh",
      "action.filter": "View and section",
      "action.back": "Back to list",
      "action.openGithub": "Open on GitHub",
      "action.disconnect": "Disconnect",
      "action.retry": "Retry",
      "action.connect": "Connect GitHub",
      "action.connecting": "Connecting…",
      "action.cancel": "Cancel",
      "action.copy": "Copy code",
      "action.copied": "Copied",
      "action.openAuth": "Open GitHub to authorize",
      "action.installApp": "Install GitHub App",
      "state.open": "Open",
      "state.merged": "Merged",
      "state.closed": "Closed",
      "state.draft": "Draft",
      loading: "Loading…",
      "list.empty": "No pull requests here",
      "list.empty.hint": "Try another section, or refresh in a moment",
      "list.error": "Failed to load pull requests: {message}",
      "list.permission": "The GitHub App is not installed or lacks permission to read code and checks on private repositories",
      "detail.loading": "Loading pull request…",
      "detail.error": "Failed to load detail: {message}",
      "detail.tab.summary": "Summary",
      "detail.tab.files": "Changes",
      "detail.opened": "{login} opened {time}",
      "detail.reviewers": "Review requested",
      "detail.body.empty": "No description",
      "detail.activity": "Activity",
      "detail.activity.empty": "No activity yet",
      "detail.team": "{name} team",
      "checks.none": "No checks",
      "checks.passed": "{n} checks passed",
      "checks.failed": "{n} checks failed",
      "checks.pending": "{n} checks running",
      "checks.short.success": "passed",
      "checks.short.failure": "failed",
      "checks.short.pending": "running",
      "activity.opened": "opened this pull request",
      "activity.commit": "pushed commit {sha}",
      "activity.commitMessage": "pushed commit {sha} {message}",
      "activity.review": "submitted a review: {state}",
      "activity.comment": "commented",
      "review.approved": "approved",
      "review.changes_requested": "changes requested",
      "review.commented": "commented",
      "review.dismissed": "dismissed",
      "review.reviewed": "reviewed",
      "files.summary": "{n} files, +{add} −{del}",
      "files.loading": "Loading changes…",
      "files.error": "Failed to load changes: {message}",
      "files.empty": "No file changes",
      "files.expandAll": "Expand all",
      "files.collapseAll": "Collapse all",
      "files.nodiff": "Diff not available (binary file or too large)",
      "files.truncated": "(diff truncated)",
      "action.review": "Review",
      "action.reviewing": "Reviewing…",
      "action.rereview": "Review again",
      "action.approve": "Approve",
      "action.approving": "Approving…",
      "action.approved": "Approved",
      "action.merge": "Merge",
      "action.merging": "Merging…",
      "action.merged": "Merged",
      "action.dismiss": "Cancel",
      "action.save": "Save",
      "action.editPrompt": "Review prompt…",
      "detail.approve.title": "Approve this pull request?",
      "detail.approve.body": "This approves {repo} #{number} on GitHub as {login}, visible to everyone.",
      "detail.approve.failed": "Approve failed: {message}",
      "detail.approve.unavailable": "Cannot approve right now",
      "detail.merge.title": "Merge this pull request?",
      "detail.merge.body": "This merges {head} into {base} in {repo} #{number}. Merging cannot be undone from here.",
      "detail.merge.failed": "Merge failed: {message}",
      "detail.merge.blocked": "Merge failed: this pull request cannot be merged right now (conflicts, or branch protection checks/reviews are not satisfied).",
      "detail.merge.unavailable": "Cannot merge right now",
      "detail.merge.conflict": "Conflicts with the base branch",
      "detail.merge.method": "Merge method",
      "detail.merge.method.default": "Repository default",
      "detail.merge.method.merge": "Merge commit",
      "detail.merge.method.squash": "Squash",
      "detail.merge.method.rebase": "Rebase",
      "detail.merge.desc.default": "Use the merge method configured in repository settings",
      "detail.merge.desc.merge": "All commits from this branch will be added to {base} via a merge commit",
      "detail.merge.desc.squash": "Commits from this branch will be squashed into one commit on {base}",
      "detail.merge.desc.rebase": "Commits from this branch will be rebased onto {base}",
      "review.title": "AI review",
      "review.running": "Reviewing…",
      "review.doneAt": "Finished {time}",
      "review.failedAt": "Review incomplete",
      "review.runningHint": "Runs in the background — you can keep working, the result lands here when done.",
      "review.viewSession": "Open session",
      "review.retry": "Retry",
      "review.sessionName": "Review {repo}",
      "review.startFailed": "Could not start review: {message}",
      "review.emptySummary": "The review left no conclusion.",
      "review.failedHint": "Open the session to see what happened, or try again.",
      "review.fail.timeout": "The review timed out.",
      "review.fail.empty": "The review produced no result.",
      "review.fail.ended": "The review session ended without a result.",
      "list.reviewed": "Reviewed",
      "list.reviewing": "Reviewing",
      "comment.placeholder": "Write a comment…",
      "comment.trigger": "Comment",
      "comment.cancel": "Cancel",
      "comment.submit": "Comment",
      "comment.failed": "Comment failed: {message}",
      "comment.hint": "⌘/Ctrl + Enter to send",
      "prompt.title": "Customize review prompt",
      "prompt.intro": "Runs in its own review session when you click Review. Placeholders: {url}, {repo}, {number}, {title}.",
      "prompt.reset": "Reset to default",
      "prompt.saved": "Saved",
      "prompt.failed": "Save failed: {message}",
      "connect.unavailable": "GitHub authorization is not enabled in this build.",
      "connect.intro": "Connect your GitHub account to browse pull requests across repositories — review requested, created by you and more. Approve and comment right from the panel.",
      "access.notInstalled": "The GitHub App is not installed on this repository yet. Install it to approve and comment.",
      "connect.service": "Couldn't reach the Clacky service — make sure OpenClacky is running, then try again.",
      "connect.network": "Couldn't reach GitHub — check your network or proxy, then try again.",
      "connect.expired": "GitHub authorization expired — reconnect.",
      "connect.disconnected": "Disconnected from GitHub.",
      "flow.title": "Finish in your browser",
      "flow.intro": "Open GitHub and enter the code below to authorize.",
      "flow.hint": "Waiting for authorization… the panel connects on its own.",
      "flow.retrying": "Network hiccup — retrying automatically…",
      "flow.expired": "The code expired — start over.",
      "flow.denied": "Authorization was denied on GitHub.",
      "flow.failed": "Authorization failed: {message}",
      "time.justNow": "just now",
      "time.minutesAgo": "{n}m ago",
      "time.hoursAgo": "{n}h ago",
      "time.daysAgo": "{n}d ago",
      "account.readonly": "GitHub connected",
      "account.unknown": "GitHub account"
    }
  };

  const lang = () => (typeof I18n !== "undefined" && I18n.lang && I18n.lang() === "en") ? "en" : "zh";

  const t = (key, params) => {
    const table = I18N[lang()] || I18N.zh;
    let text = table[key] != null ? table[key] : (I18N.zh[key] != null ? I18N.zh[key] : key);
    if (params) {
      Object.keys(params).forEach((name) => {
        text = text.replace(new RegExp("\\{" + name + "\\}", "g"), String(params[name]));
      });
    }
    return text;
  };

  const ICONS = {
    prOpen: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="6" cy="6" r="3"/><circle cx="6" cy="18" r="3"/><circle cx="18" cy="18" r="3"/><path d="M6 9v6"/><path d="M18 15V9a3 3 0 0 0-3-3h-3"/></svg>',
    prMerged: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="18" cy="18" r="3"/><circle cx="6" cy="6" r="3"/><path d="M6 21V9a9 9 0 0 0 9 9"/></svg>',
    prClosed: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="6" cy="6" r="3"/><circle cx="6" cy="18" r="3"/><path d="M6 9v6"/><path d="m15 9 6 6"/><path d="m21 9-6 6"/></svg>',
    prDraft: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="6" cy="6" r="3"/><circle cx="6" cy="18" r="3"/><path d="M6 9v6"/><path d="M18 6h-4a2 2 0 0 0-2 2v2"/><circle cx="18" cy="18" r="2" stroke-dasharray="2 2"/></svg>',
    alert: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 9v4"/><path d="M12 17h.01"/><path d="M10.3 3.9 1.8 18a2 2 0 0 0 1.7 3h17a2 2 0 0 0 1.7-3L13.7 3.9a2 2 0 0 0-3.4 0Z"/></svg>',
    check: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"><path d="M20 6 9 17l-5-5"/></svg>',
    x: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"><path d="M18 6 6 18"/><path d="m6 6 12 12"/></svg>',
    clock: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/></svg>',
    minus: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"><path d="M5 12h14"/></svg>',
    refresh: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M21 12a9 9 0 1 1-3-6.7"/><path d="M21 4v5h-5"/></svg>',
    sliders: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M4 6h9"/><path d="M18 6h2"/><path d="M4 12h3"/><path d="M12 12h8"/><path d="M4 18h11"/><path d="M20 18h0"/><circle cx="15.5" cy="6" r="2"/><circle cx="9.5" cy="12" r="2"/><circle cx="17.5" cy="18" r="2"/></svg>',
    chevronDown: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m6 9 6 6 6-6"/></svg>',
    chevronRight: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m9 6 6 6-6 6"/></svg>',
    arrowRight: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M5 12h14"/><path d="m12 5 7 7-7 7"/></svg>',
    back: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M19 12H5"/><path d="m12 19-7-7 7-7"/></svg>',
    external: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M15 3h6v6"/><path d="M10 14 21 3"/><path d="M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6"/></svg>',
    copy: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect width="14" height="14" x="8" y="8" rx="2"/><path d="M4 16c-1.1 0-2-.9-2-2V4c0-1.1.9-2 2-2h10c1.1 0 2 .9 2 2"/></svg>',
    comment: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2z"/></svg>',
    commit: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="3"/><path d="M3 12h6"/><path d="M15 12h6"/></svg>',
    review: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 3l2.3 6.7L21 12l-6.7 2.3L12 21l-2.3-6.7L3 12l6.7-2.3z"/></svg>',
    spinner: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M21 12a9 9 0 1 1-6.219-8.56"/></svg>',
    approve: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M7 10v12"/><path d="M15 5.88 14 10h5.83a2 2 0 0 1 1.92 2.56l-2.33 8A2 2 0 0 1 17.5 22H4a2 2 0 0 1-2-2v-8a2 2 0 0 1 2-2h2.76a2 2 0 0 0 1.79-1.11L12 2a3.13 3.13 0 0 1 3 3.88Z"/></svg>',
    merge: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="18" cy="18" r="3"/><circle cx="6" cy="6" r="3"/><path d="M6 21V9a9 9 0 0 0 9 9"/></svg>',
    file: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8z"/><path d="M14 2v6h6"/></svg>',
    edit: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 20h9"/><path d="M16.5 3.5a2.121 2.121 0 0 1 3 3L7 19l-4 1 1-4Z"/></svg>',
    team: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M17 21v-2a4 4 0 0 0-4-4H5a4 4 0 0 0-4 4v2"/><circle cx="9" cy="7" r="4"/><path d="M23 21v-2a4 4 0 0 0-3-3.87"/><path d="M16 3.13a4 4 0 0 1 0 7.75"/></svg>',
    logout: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M9 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4"/><path d="m16 17 5-5-5-5"/><path d="M21 12H9"/></svg>',
    user: '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M19 21v-2a4 4 0 0 0-4-4H9a4 4 0 0 0-4 4v2"/><circle cx="12" cy="7" r="4"/></svg>'
  };

  const el = (tag, className, text) => {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text != null) node.textContent = text;
    return node;
  };

  const icon = (name, extraClass) => {
    const span = el("span", "cr-icon" + (extraClass ? " " + extraClass : ""));
    span.innerHTML = ICONS[name] || "";
    return span;
  };

  const skel = (className, width) => {
    const node = el("span", "cr-skel" + (className ? " " + className : ""));
    if (width) node.style.width = width;
    return node;
  };

  const LIST_SKELETON_LINES = [
    ["72%", "44%"],
    ["58%", "36%"],
    ["84%", "52%"],
    ["66%", "40%"],
    ["50%", "34%"]
  ];

  const listSkeleton = (label) => {
    const box = el("div", "cr-pr-list cr-skel-list");
    box.setAttribute("role", "status");
    box.setAttribute("aria-label", label || "");
    LIST_SKELETON_LINES.forEach((widths) => {
      const row = el("div", "cr-pr-row cr-skel-row");
      row.appendChild(skel("cr-skel-icon"));
      const titles = el("div", "cr-pr-titles");
      titles.appendChild(skel("cr-skel-line", widths[0]));
      titles.appendChild(skel("cr-skel-line cr-skel-sm", widths[1]));
      row.appendChild(titles);
      const side = el("div", "cr-pr-side");
      side.appendChild(skel("cr-skel-line cr-skel-sm", "32px"));
      side.appendChild(skel("cr-skel-line cr-skel-sm", "24px"));
      row.appendChild(side);
      box.appendChild(row);
    });
    return box;
  };

  const detailSkeleton = (label) => {
    const box = el("div", "cr-skel-detail");
    box.setAttribute("role", "status");
    box.setAttribute("aria-label", label || "");
    box.appendChild(skel("cr-skel-pill"));
    box.appendChild(skel("cr-skel-line", "90%"));
    box.appendChild(skel("cr-skel-line cr-skel-sm", "62%"));
    box.appendChild(skel("cr-skel-card"));
    box.appendChild(skel("cr-skel-card"));
    box.appendChild(skel("cr-skel-card"));
    return box;
  };

  const filesSkeleton = (label) => {
    const box = el("div", "cr-skel-files");
    box.setAttribute("role", "status");
    box.setAttribute("aria-label", label || "");
    box.appendChild(skel("cr-skel-line cr-skel-sm", "38%"));
    for (let i = 0; i < 3; i++) box.appendChild(skel("cr-skel-file"));
    return box;
  };

  const markdownHtml = (raw) => {
    const api = window.Clacky && Clacky.Sessions;
    if (api && typeof api.renderMarkdown === "function") return api.renderMarkdown(raw || "");
    const node = el("div");
    node.textContent = raw || "";
    return node.innerHTML;
  };

  const markdownNode = (raw) => {
    const node = el("div", "cr-md");
    node.innerHTML = markdownHtml(raw);
    node.addEventListener("click", (event) => {
      const button = event.target.closest(".code-block-copy");
      if (!button) return;
      const code = button.closest(".code-block").querySelector("pre code");
      if (!code) return;
      event.preventDefault();
      event.stopPropagation();
      copyText(code.textContent || "").then(() => {
        button.classList.add("is-copied");
        setTimeout(() => button.classList.remove("is-copied"), 1500);
      });
    });
    return node;
  };

  const api = {
    request: async (path, options) => {
      const opts = Object.assign({ credentials: "same-origin" }, options || {});
      let res;
      try {
        res = await fetch(API_BASE + path, opts);
      } catch (e) {
        const err = new Error(t("connect.service"));
        err.status = 0;
        throw err;
      }
      let data = {};
      try { data = await res.json(); } catch (e) { data = {}; }
      if (!res.ok) {
        const err = new Error((data && data.error) || ("HTTP " + res.status));
        err.status = res.status;
        err.errorType = data && data.error_type;
        throw err;
      }
      return data || {};
    },
    get: (path) => api.request(path, { method: "GET" }),
    post: (path, body) => api.request(path, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body || {})
    })
  };

  const enc = (value) => encodeURIComponent(String(value == null ? "" : value));

  const pad2 = (n) => (n < 10 ? "0" + n : String(n));

  const relTime = (iso) => {
    if (!iso) return "";
    const then = new Date(iso).getTime();
    if (!then) return "";
    const seconds = Math.max(0, Date.now() - then) / 1000;
    if (seconds < 60) return t("time.justNow");
    if (seconds < 3600) return t("time.minutesAgo", { n: Math.floor(seconds / 60) });
    if (seconds < 86400) return t("time.hoursAgo", { n: Math.floor(seconds / 3600) });
    if (seconds < 86400 * 30) return t("time.daysAgo", { n: Math.floor(seconds / 86400) });
    const d = new Date(then);
    return d.getFullYear() + "-" + pad2(d.getMonth() + 1) + "-" + pad2(d.getDate());
  };

  const initials = (login) => String(login || "?").trim().slice(0, 1).toUpperCase() || "?";

  const avatar = (url, login, size) => {
    const box = el("span", "cr-avatar");
    if (size) {
      box.style.width = size + "px";
      box.style.height = size + "px";
    }
    const fallback = () => {
      box.replaceChildren();
      box.textContent = initials(login);
    };
    if (url) {
      const img = document.createElement("img");
      img.src = url;
      img.alt = login || "";
      img.loading = "lazy";
      img.referrerPolicy = "no-referrer";
      img.addEventListener("error", fallback);
      box.appendChild(img);
    } else {
      box.textContent = initials(login);
    }
    return box;
  };

  const readStored = (key, allowed, fallback) => {
    try {
      const value = window.localStorage.getItem(key);
      if (value && allowed.indexOf(value) !== -1) return value;
    } catch (e) { /* storage blocked */ }
    return fallback;
  };

  const writeStored = (key, value) => {
    try { window.localStorage.setItem(key, value); } catch (e) { /* storage blocked */ }
  };

  const clearStored = (key) => {
    try { window.localStorage.removeItem(key); } catch (e) { /* storage blocked */ }
  };

  const rememberedMergeMethod = (pr) => {
    const methods = pr && Array.isArray(pr.merge_methods) ? pr.merge_methods : [];
    const stored = readStored(MERGE_METHOD_KEY, MERGE_METHODS, null);
    return stored && methods.indexOf(stored) !== -1 ? stored : null;
  };

  const copyText = (text) => {
    if (navigator.clipboard && navigator.clipboard.writeText) {
      return navigator.clipboard.writeText(text).catch(() => fallbackCopy(text));
    }
    fallbackCopy(text);
    return Promise.resolve();
  };

  const fallbackCopy = (text) => {
    const area = document.createElement("textarea");
    area.value = text;
    area.style.position = "fixed";
    area.style.opacity = "0";
    document.body.appendChild(area);
    area.select();
    try { document.execCommand("copy"); } catch (e) { /* ignore */ }
    area.remove();
  };

  const styles = () => {
    if (document.getElementById("code-review-ext-css")) return;
    const style = document.createElement("style");
    style.id = "code-review-ext-css";
    style.textContent = `
      .cr-root { position: relative; flex: 1 1 auto; min-height: 0; display: flex; flex-direction: column;
                 overflow: hidden; font-size: 0.875rem; line-height: 1.5; color: var(--color-text-primary); }
      .cr-root * { box-sizing: border-box; }
      .cr-icon { display: inline-flex; align-items: center; justify-content: center; flex: none; }
      .cr-icon svg { display: block; }
      .cr-header { flex: none; display: flex; align-items: center; gap: 6px; padding: 8px 10px;
                   border-bottom: 1px solid var(--color-border-secondary); min-height: 42px; }
      .cr-header-title { font-size: 0.875rem; font-weight: 600; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
      .cr-header-count { font-size: 0.75rem; color: var(--color-text-tertiary); }
      .cr-header-repo { font-size: 0.8125rem; color: var(--color-text-secondary); font-family: var(--font-mono); white-space: nowrap;
                        overflow: hidden; text-overflow: ellipsis; min-width: 0; }
      .cr-spacer { flex: 1 1 auto; }
      .cr-iconbtn { display: inline-flex; align-items: center; justify-content: center; width: 26px; height: 26px;
                    padding: 0; border: none; border-radius: var(--radius-sm); background: transparent;
                    color: var(--color-text-secondary); cursor: pointer; text-decoration: none; }
      .cr-iconbtn:hover { background: var(--color-bg-hover); color: var(--color-text-primary); }
      .cr-header .cr-iconbtn { color: var(--color-text-tertiary); }
      .cr-header .cr-iconbtn:hover { color: var(--color-text-secondary); }
      .cr-iconbtn.spinning .cr-icon { animation: cr-spin 0.9s linear infinite; }
      @keyframes cr-spin { to { transform: rotate(360deg); } }
      .cr-body { flex: 1 1 auto; min-height: 0; overflow-y: auto; overflow-x: hidden; }
      .cr-muted { color: var(--color-text-tertiary); font-size: 0.8125rem; }
      .cr-h2 { margin: 0 0 6px; font-size: 1.0625rem; font-weight: 600; }
      .cr-p { margin: 0 0 10px; color: var(--color-text-secondary); font-size: 0.84375rem; }
      .cr-connect { display: flex; flex-direction: column; padding: 24px; text-align: center; }
      .cr-connect-content { margin: auto; max-width: 320px; }
      .cr-connect-content > .cr-icon { width: 44px; height: 44px; margin-bottom: 12px;
                                      border: 1px solid var(--color-border-primary); border-radius: var(--radius-md);
                                      background: var(--color-bg-secondary); }
      .cr-connect-content > .cr-icon svg { width: 22px; height: 22px; }
      .cr-connect .cr-h2 { font-size: 1.1875rem; }
      .cr-connect .cr-connect-btn { height: 34px; padding: 0 18px; border-radius: 999px; }
      .cr-install-link { color: var(--color-accent-primary); text-decoration: none; }
      .cr-install-link:hover { text-decoration: underline; }
      .cr-auth-dialog { position: fixed; margin: auto; max-height: calc(100% - 32px); overflow-y: auto;
                        width: min(420px, calc(100% - 32px)); padding: 24px;
                        border: 1px solid var(--color-border-primary); border-radius: var(--radius-md);
                        background: var(--color-bg-primary); color: var(--color-text-primary);
                        box-shadow: 0 16px 48px rgba(0, 0, 0, 0.20); }
      .cr-auth-dialog::backdrop { background: rgba(0, 0, 0, 0.3); }
      .cr-auth-dialog .cr-h2 { padding-right: 24px; }
      .cr-auth-close { position: absolute; top: 12px; right: 12px; }
      .cr-btn { display: inline-flex; align-items: center; justify-content: center; gap: 6px; height: 30px; padding: 0 12px;
                border: 1px solid var(--color-border-primary); border-radius: var(--radius-sm); background: var(--color-bg-secondary);
                color: var(--color-text-primary); font-size: 0.84375rem; font-family: var(--font-sans); cursor: pointer;
                text-decoration: none; white-space: nowrap;
                transition: background var(--transition-fast), border-color var(--transition-fast), color var(--transition-fast); }
      .cr-btn:hover:not(:disabled) { background: var(--color-bg-hover); border-color: var(--color-border-strong); color: var(--color-text-primary); }
      .cr-btn:disabled { opacity: 0.6; cursor: default; }
      .cr-btn-primary { border-color: transparent; background: var(--color-button-primary); color: var(--color-text-inverse); }
      .cr-btn-primary:hover:not(:disabled) { background: var(--color-button-primary-hover); border-color: transparent; color: var(--color-text-inverse); }
      .cr-btn-primary:disabled { opacity: 1; border-color: transparent; background: var(--color-bg-tertiary); color: var(--color-text-tertiary); }
      .cr-head-btn { display: inline-flex; align-items: center; gap: 5px; height: 26px; padding: 0 10px; border: none;
                     border-radius: var(--radius-pill); background: var(--color-accent-soft); color: var(--color-accent-primary);
                     font-size: 0.8125rem; font-weight: 600; font-family: var(--font-sans); cursor: pointer; white-space: nowrap;
                     transition: background var(--transition-fast); }
      .cr-head-btn:hover:not(:disabled) { background: color-mix(in srgb, var(--color-accent-primary) 16%, transparent); }
      .cr-head-btn:disabled { opacity: 0.55; cursor: default; }
      .cr-head-btn .cr-icon svg { width: 14px; height: 14px; }
      .cr-head-btn.approve { background: var(--color-success-bg); color: var(--color-success); }
      .cr-head-btn.approve:hover:not(:disabled) { background: color-mix(in srgb, var(--color-success) 16%, transparent); }
      .cr-head-btn.approve.done { background: transparent; opacity: 1; }
      .cr-head-btn.merge { background: var(--color-button-primary); color: var(--color-button-primary-text); }
      .cr-head-btn.merge:hover:not(:disabled) { background: var(--color-button-primary-hover); }
      .cr-head-btn.merge.done { background: transparent; color: var(--color-text-secondary); opacity: 1; }
      .cr-merge-methods { display: flex; flex-direction: column; margin: 12px 0 2px; padding: 6px;
                          border: 1px solid var(--color-border-primary); border-radius: var(--radius-md);
                          background: var(--color-bg-primary); }
      .cr-merge-opt { display: flex; align-items: flex-start; gap: 8px; width: 100%; padding: 8px 10px; border: none;
                      border-radius: var(--radius-sm); background: transparent;
                      color: var(--color-text-primary); font-family: var(--font-sans); text-align: left; cursor: pointer; }
      .cr-merge-opt:hover { background: var(--color-bg-hover); }
      .cr-merge-divider { height: 1px; margin: 2px 10px; background: var(--color-border-primary); }
      .cr-merge-check { flex: none; margin-top: 2px; visibility: hidden; color: var(--color-accent-primary); }
      .cr-merge-opt.on .cr-merge-check { visibility: visible; }
      .cr-merge-opt-text { display: block; min-width: 0; }
      .cr-merge-opt-title { display: block; font-size: 0.84375rem; font-weight: 600; }
      .cr-merge-opt-desc { display: block; margin-top: 2px; font-size: 0.75rem; line-height: 1.5; color: var(--color-text-secondary); }
      .cr-dialog { position: fixed; margin: auto; max-height: calc(100% - 32px); overflow-y: auto;
                   width: min(440px, calc(100% - 32px)); padding: 20px;
                   border: 1px solid var(--color-border-primary); border-radius: var(--radius-md);
                   background: var(--color-bg-primary); color: var(--color-text-primary);
                   box-shadow: 0 16px 48px rgba(0, 0, 0, 0.20); }
      .cr-dialog::backdrop { background: rgba(0, 0, 0, 0.3); }
      .cr-dialog .cr-h2 { padding-right: 24px; }
      .cr-dialog-close { position: absolute; top: 10px; right: 10px; }
      .cr-dialog-actions { display: flex; align-items: center; gap: 8px; margin-top: 14px; }
      .cr-dialog-textarea { width: 100%; min-height: 120px; padding: 9px 10px; resize: vertical;
                            border: 1px solid var(--color-border-primary); border-radius: var(--radius-sm);
                            background: var(--color-bg-secondary); color: var(--color-text-primary);
                            font-family: var(--font-sans); font-size: 0.84375rem; line-height: 1.5; }
      .cr-dialog-textarea:focus { outline: none; border-color: var(--color-accent-primary); }
      .cr-comment-bar { flex: none; display: flex; flex-direction: column; gap: 8px; padding: 10px 12px 12px;
                        border-top: 1px solid var(--color-border-secondary); background: var(--color-bg-primary); }
      .cr-comment-trigger { display: flex; align-items: center; justify-content: center; gap: 6px; width: 100%; height: 32px;
                            border: 1px solid var(--color-border-primary); border-radius: var(--radius-md);
                            background: var(--color-bg-secondary); color: var(--color-text-secondary);
                            font-family: var(--font-sans); font-size: 0.84375rem; font-weight: 500; cursor: pointer;
                            transition: background var(--transition-fast), border-color var(--transition-fast), color var(--transition-fast); }
      .cr-comment-trigger .cr-icon svg { width: 14px; height: 14px; }
      .cr-comment-trigger:hover { background: color-mix(in srgb, var(--color-accent-primary) 8%, transparent);
                                  border-color: var(--color-accent-primary); color: var(--color-accent-primary); }
      .cr-comment-input { width: 100%; min-height: 38px; max-height: 120px; padding: 8px 10px; resize: none;
                          border: 1px solid var(--color-border-primary); border-radius: var(--radius-md);
                          background: var(--color-bg-secondary); color: var(--color-text-primary);
                          font-family: var(--font-sans); font-size: 0.875rem; line-height: 1.5;
                          overflow-y: auto; scrollbar-width: thin; }
      .cr-comment-input::placeholder { color: var(--color-text-tertiary); }
      .cr-comment-input:focus { outline: none; border-color: var(--color-accent-primary);
                                box-shadow: 0 0 0 3px color-mix(in srgb, var(--color-accent-primary) 14%, transparent); }
      .cr-comment-actions { display: flex; justify-content: flex-end; gap: 8px; }
      .cr-comment-actions .cr-btn { height: 30px; }
      .cr-comment-error { margin-top: 6px; font-size: 0.8125rem; color: var(--color-error); }
      .cr-toast { position: absolute; left: 50%; bottom: 18px; transform: translateX(-50%); z-index: 40;
                  padding: 6px 12px; border-radius: var(--radius-pill); font-size: 0.8125rem; white-space: nowrap;
                  background: color-mix(in srgb, var(--color-text-primary) 88%, transparent);
                  color: var(--color-bg-primary); box-shadow: 0 6px 20px rgba(0, 0, 0, 0.18); pointer-events: none; }
      .cr-toast.error { background: var(--color-error); color: #fff; }
      .cr-notice { margin-top: 10px; padding: 8px 10px; border-radius: var(--radius-sm); font-size: 0.8125rem;
                   background: var(--color-warning-bg); color: var(--color-warning-text);
                   border: 1px solid var(--color-warning-border); }
      .cr-error-text { margin-top: 10px; padding: 8px 10px; border-radius: var(--radius-sm); font-size: 0.8125rem;
                       background: var(--color-error-bg); color: var(--color-error);
                       border: 1px solid var(--color-error-border); }
      .cr-install-note { display: flex; align-items: flex-start; gap: 7px; margin-top: 10px; padding: 9px 10px;
                         border-radius: var(--radius-sm); font-size: 0.8125rem; line-height: 1.5;
                         background: var(--color-warning-bg); color: var(--color-warning-text);
                         border: 1px solid var(--color-warning-border); }
      .cr-install-note .cr-icon { flex: none; margin-top: 1px; }
      .cr-install-note .cr-icon svg { width: 14px; height: 14px; }
      .cr-install-note .cr-install-link { color: inherit; font-weight: 600; text-decoration: underline;
                                          white-space: nowrap; }
      .cr-usercode { margin: 12px 0; padding: 12px; text-align: center; font-family: var(--font-mono); font-size: 1.5rem;
                     font-weight: 600; letter-spacing: 3px; background: var(--color-bg-tertiary);
                     border: 1px dashed var(--color-border-strong); border-radius: var(--radius-md); user-select: all; }
      .cr-flow-actions { display: flex; gap: 8px; flex-wrap: wrap; margin-bottom: 10px; }
      .cr-popover { position: absolute; top: 40px; right: 8px; z-index: 30; min-width: 190px; padding: 6px;
                    background: var(--color-bg-secondary); border: 1px solid var(--color-border-primary);
                    border-radius: var(--radius-md); box-shadow: 0 10px 30px rgba(0, 0, 0, 0.14); }
      .cr-menu-label { padding: 4px 8px; font-size: 0.75rem; color: var(--color-text-tertiary); }
      .cr-menu-item { display: flex; align-items: center; gap: 6px; width: 100%; padding: 5px 8px; border: none;
                      border-radius: var(--radius-sm); background: transparent; color: var(--color-text-primary);
                      font-size: 0.84375rem; font-family: var(--font-sans); text-align: left; cursor: pointer; }
      .cr-menu-item:hover { background: var(--color-bg-hover); }
      .cr-menu-check { visibility: hidden; color: var(--color-accent-primary); }
      .cr-menu-item.checked .cr-menu-check { visibility: visible; }
      .cr-menu-divider { height: 1px; margin: 5px 4px; background: var(--color-border-secondary); }
      .cr-account-head { display: flex; align-items: center; gap: 8px; padding: 6px 8px; }
      .cr-account-texts { min-width: 0; }
      .cr-account-login { font-size: 0.84375rem; font-weight: 600; }
      .cr-account-sub { font-size: 0.75rem; color: var(--color-text-tertiary); }
      .cr-avatar { display: inline-flex; align-items: center; justify-content: center; flex: none; width: 20px; height: 20px;
                   border-radius: 50%; overflow: hidden; background: var(--color-accent-soft); color: var(--color-accent-primary);
                   font-size: 0.6875rem; font-weight: 600; }
      .cr-avatar img { width: 100%; height: 100%; object-fit: cover; display: block; }
      .cr-empty { display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 6px;
                  padding: 44px 20px; text-align: center; }
      .cr-empty-fill { height: 100%; }
      .cr-empty-icon { display: inline-flex; align-items: center; justify-content: center; width: 44px; height: 44px;
                       margin-bottom: 4px; border-radius: 50%; border: 1px solid var(--color-border-secondary);
                       background: var(--color-bg-secondary); color: var(--color-text-tertiary); }
      .cr-empty-icon .cr-icon svg { width: 20px; height: 20px; }
      .cr-empty-icon-error { color: var(--color-error); border-color: var(--color-error-border);
                             background: var(--color-error-bg); }
      .cr-empty-title { font-size: 0.875rem; font-weight: 500; color: var(--color-text-secondary); }
      .cr-empty-hint { font-size: 0.8125rem; color: var(--color-text-tertiary); }
      .cr-empty-btn { margin-top: 8px; }
      .cr-skel { display: block; border-radius: var(--radius-xs);
                 background-color: color-mix(in srgb, var(--color-text-tertiary) 14%, transparent);
                 background-image: linear-gradient(90deg, transparent 0%,
                   color-mix(in srgb, var(--color-text-tertiary) 18%, transparent) 50%, transparent 100%);
                 background-size: 200% 100%; background-repeat: no-repeat;
                 animation: cr-shimmer 1.4s ease-in-out infinite; }
      @keyframes cr-shimmer { from { background-position: 200% 0; } to { background-position: -200% 0; } }
      @media (prefers-reduced-motion: reduce) { .cr-skel { animation: none; } }
      .cr-skel-icon { width: 16px; height: 16px; margin-top: 2px; border-radius: 50%; flex: none; }
      .cr-skel-line { height: 12px; }
      .cr-skel-sm { height: 10px; }
      .cr-skel-pill { width: 78px; height: 20px; border-radius: var(--radius-pill); }
      .cr-skel-card { width: 100%; height: 64px; border-radius: var(--radius-md); }
      .cr-skel-file { width: 100%; height: 108px; border-radius: var(--radius-md); }
      .cr-skel-row { min-height: 56px; cursor: default; }
      .cr-skel-row:hover { background: transparent; }
      .cr-skel-row .cr-pr-titles { display: flex; flex-direction: column; gap: 7px; margin-left: auto; }
      .cr-skel-detail { display: flex; flex-direction: column; gap: 10px; }
      .cr-skel-files { display: flex; flex-direction: column; gap: 10px; }
      .cr-state-icon.cr-state-open { color: var(--color-success); }
      .cr-state-icon.cr-state-merged { color: #8250df; }
      .cr-state-icon.cr-state-closed { color: var(--color-error); }
      .cr-state-icon.cr-state-draft { color: var(--color-text-tertiary); }
      .cr-pr-list { display: flex; flex-direction: column; }
      .cr-pr-row { display: grid; grid-template-columns: minmax(0, 1fr) auto; align-items: start;
                   padding: 8px 10px; cursor: pointer;
                   border-bottom: 1px solid var(--color-border-secondary); }
      .cr-pr-row.cr-skel-row { display: flex; align-items: flex-start; gap: 8px; }
      .cr-pr-row:hover { background: var(--color-bg-hover); }
      .cr-pr-row:focus-visible { outline: 2px solid var(--color-accent-primary); outline-offset: -2px; }
      .cr-pr-main { grid-column: 1; grid-row: 1; min-width: 0; position: relative; }
      .cr-pr-main > .cr-state-icon { position: absolute; left: 0; top: 2px; }
      .cr-pr-titles { flex: 1 1 auto; min-width: 0; }
      .cr-pr-title { font-size: 0.875rem; font-weight: 500; color: var(--color-text-primary);
                     display: -webkit-box; -webkit-line-clamp: 2; -webkit-box-orient: vertical; overflow: hidden;
                     text-indent: 1.4375rem; }
      .cr-pr-meta { grid-column: 1 / -1; grid-row: 2; display: flex; align-items: center; gap: 5px;
                    flex-wrap: wrap; margin-top: 3px;
                    font-size: 0.78125rem; color: var(--color-text-tertiary); }
      .cr-pr-repo { font-family: var(--font-mono); font-size: 0.75rem; }
      .cr-pr-meta-part { display: inline-flex; align-items: center; gap: 5px; white-space: nowrap; }
      .cr-pr-who { display: inline-flex; align-items: center; gap: 4px; }
      .cr-pr-author { color: var(--color-text-secondary); }
      .cr-pr-comments { display: inline-flex; align-items: center; gap: 2px; }
      .cr-pr-comments .cr-icon svg { width: 11px; height: 11px; }
      .cr-pr-branch { font-family: var(--font-mono); font-size: 0.75rem; }
      .cr-pr-branch-line { grid-column: 1 / -1; grid-row: 3; margin-top: 2px;
                           font-family: var(--font-mono); font-size: 0.75rem;
                           color: var(--color-text-tertiary); overflow: hidden; text-overflow: ellipsis;
                           white-space: nowrap; }
      .cr-checks-none { color: var(--color-text-tertiary); }
      .cr-checks-row .cr-icon:first-child svg { width: 14px; height: 14px; }
      .cr-pr-side { grid-column: 2; grid-row: 1 / span 3; align-self: start; padding-left: 8px;
                    display: flex; flex-direction: column; align-items: flex-end; gap: 4px; }
      .cr-row-stats { display: inline-flex; align-items: center; gap: 7px; }
      .cr-checks { display: inline-flex; align-items: center; gap: 3px; font-size: 0.75rem; }
      .cr-checks .cr-icon svg { width: 12px; height: 12px; }
      .cr-checks-success { color: var(--color-success); }
      .cr-checks-failure { color: var(--color-error); }
      .cr-checks-pending { color: var(--color-warning); }
      .cr-diffstat { display: inline-flex; gap: 4px; font-size: 0.75rem; font-family: var(--font-mono); }
      .cr-add { color: var(--color-success); }
      .cr-del { color: var(--color-error); }
      .cr-tabs { flex: none; display: flex; gap: 4px; padding: 6px 10px; border-bottom: 1px solid var(--color-border-secondary); }
      .cr-tab { display: inline-flex; align-items: center; gap: 5px; height: 1.75rem; padding: 0 11px; border: none;
                border-radius: var(--radius-pill); background: transparent; color: var(--color-text-secondary);
                font-size: 0.84375rem; font-family: var(--font-sans); cursor: pointer; }
      .cr-tab:hover { background: var(--color-bg-hover); }
      .cr-tab.active { background: var(--color-accent-soft); color: var(--color-accent-primary); font-weight: 600; }
      .cr-tab .cr-diffstat { font-size: 0.75rem; }
      .cr-detail { padding: 12px 14px 24px; }
      .cr-detail-state { display: flex; align-items: center; gap: 8px; margin-bottom: 6px; }
      .cr-state-pill { display: inline-flex; align-items: center; gap: 4px; height: 1.5rem; padding: 0 9px; border-radius: var(--radius-pill);
                       font-size: 0.78125rem; font-weight: 600; }
      .cr-state-pill .cr-icon svg { width: 12px; height: 12px; }
      .cr-state-pill.open { background: var(--color-success-bg); color: var(--color-success); border: 1px solid var(--color-success-border); }
      .cr-state-pill.merged { background: rgba(130, 80, 223, 0.12); color: #8250df; border: 1px solid rgba(130, 80, 223, 0.35); }
      .cr-state-pill.closed { background: var(--color-error-bg); color: var(--color-error); border: 1px solid var(--color-error-border); }
      .cr-state-pill.draft { background: var(--color-bg-hover); color: var(--color-text-secondary); border: 1px solid var(--color-border-primary); }
      .cr-detail-repo { font-family: var(--font-mono); font-size: 0.8125rem; color: var(--color-text-secondary); }
      .cr-detail-title { margin: 0 0 8px; font-size: 1.0625rem; font-weight: 600; line-height: 1.35; }
      .cr-detail-meta { display: flex; align-items: center; gap: 8px; flex-wrap: wrap; font-size: 0.8125rem; color: var(--color-text-tertiary); }
      .cr-branch { display: inline-flex; align-items: center; gap: 4px; }
      .cr-branch .cr-icon svg { width: 12px; height: 12px; }
      .cr-branch-ref { padding: 1px 5px; border-radius: var(--radius-xs); background: var(--color-accent-soft); color: var(--color-accent-primary);
                       font-family: var(--font-mono); font-size: 0.75rem; }
      .cr-card { margin-top: 12px; padding: 9px 11px; border: 1px solid var(--color-border-secondary);
                 border-radius: var(--radius-md); background: var(--color-bg-card); }
      .cr-card-row { display: flex; align-items: center; gap: 7px; flex-wrap: wrap; padding: 3px 0; }
      .cr-card-label { font-size: 0.8125rem; color: var(--color-text-secondary); }
      .cr-checks-row { cursor: pointer; border-radius: var(--radius-sm); }
      .cr-checks-row:hover { background: var(--color-bg-hover); }
      .cr-checks-row .cr-icon:last-child svg { width: 13px; height: 13px; }
      .cr-reviewer-chips { display: inline-flex; gap: 5px; flex-wrap: wrap; }
      .cr-chip { display: inline-flex; align-items: center; gap: 4px; padding: 2px 7px 2px 3px; border-radius: var(--radius-pill);
                 background: var(--color-bg-hover); font-size: 0.78125rem; color: var(--color-text-secondary); }
      .cr-chip .cr-icon svg { width: 12px; height: 12px; }
      .cr-check-list { margin-top: 4px; padding-top: 4px; border-top: 1px solid var(--color-border-secondary); }
      .cr-check-item { display: flex; align-items: center; gap: 6px; padding: 3px 0; font-size: 0.8125rem; }
      .cr-check-item .cr-icon svg { width: 13px; height: 13px; }
      .cr-check-name { color: var(--color-text-secondary); text-decoration: none; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      a.cr-check-name:hover { text-decoration: underline; color: var(--color-link); }
      .cr-markdown { padding: 11px 13px; }
      .cr-md { font-size: 0.875rem; line-height: 1.7; color: var(--color-text-secondary); word-break: break-word; }
      .cr-md p { margin: 0 0 0.75em; }
      .cr-md ul, .cr-md ol { margin: 0.5em 0 0.75em; padding-left: 1.5em; }
      .cr-md li { margin: 0.25em 0; }
      .cr-md li > p { margin: 0 0 0.4em; }
      .cr-md li > :last-child { margin-bottom: 0; }
      .cr-md > :first-child { margin-top: 0; }
      .cr-md > :last-child { margin-bottom: 0; }
      .cr-md pre { padding: 0.5rem; border-radius: var(--radius-sm); background: var(--color-bg-hover); overflow-x: auto; }
      .cr-md code { font-family: var(--font-mono); font-size: 0.8125rem; }
      .cr-md .code-block { margin: 0.5em 0; border: 1px solid var(--color-border-primary); border-radius: 6px; overflow: hidden; }
      .cr-md .code-block pre { margin: 0; padding: 12px 14px; border-radius: 0; background: var(--color-bg-primary); font-size: 0.85em; line-height: 1.5; }
      .cr-md .code-block pre code { font-size: inherit; }
      .cr-md img { max-width: 100%; height: auto; }
      .cr-section-title { margin: 16px 0 8px; font-size: 0.8125rem; font-weight: 600; color: var(--color-text-secondary);
                          text-transform: uppercase; letter-spacing: 0.04em; }
      .cr-timeline { display: flex; flex-direction: column; gap: 10px; }
      .cr-event { display: flex; gap: 8px; }
      .cr-event-dot { flex: none; display: inline-flex; align-items: center; justify-content: center; width: 24px; height: 24px;
                      border-radius: 50%; background: var(--color-bg-hover); color: var(--color-text-secondary); }
      .cr-event-dot .cr-icon svg { width: 13px; height: 13px; }
      .cr-event-main { flex: 1 1 auto; min-width: 0; }
      .cr-event-head { display: flex; align-items: baseline; gap: 5px; flex-wrap: wrap; font-size: 0.8125rem; color: var(--color-text-secondary); }
      .cr-event-actor { font-weight: 600; color: var(--color-text-primary); }
      .cr-event-time { color: var(--color-text-tertiary); font-size: 0.75rem; }
      .cr-event-main .cr-md { margin-top: 4px; padding: 7px 9px; border: 1px solid var(--color-border-secondary);
                              border-radius: var(--radius-sm); background: var(--color-bg-card); }
      .cr-files-summary { display: flex; align-items: center; gap: 8px; margin-bottom: 8px; font-size: 0.8125rem;
                          color: var(--color-text-secondary); }
      .cr-linkbtn { height: 1.5rem; padding: 0 9px; border: none;
                    border-radius: var(--radius-pill); background: var(--color-accent-soft);
                    color: var(--color-accent-primary); font-size: 0.78125rem; font-family: var(--font-sans);
                    cursor: pointer; white-space: nowrap; }
      .cr-linkbtn:hover { background: color-mix(in srgb, var(--color-accent-primary) 16%, transparent); }
      .cr-file-list { display: flex; flex-direction: column; gap: 8px; }
      .cr-file { border: 1px solid var(--color-border-secondary); border-radius: var(--radius-md); overflow: hidden; }
      .cr-file-head { display: flex; align-items: center; gap: 6px; width: 100%; padding: 6px 8px; border: none;
                      background: var(--color-bg-tertiary); color: var(--color-text-primary); cursor: pointer;
                      font-family: var(--font-mono); font-size: 0.78125rem; text-align: left; }
      .cr-file-head:hover { background: var(--color-bg-hover); }
      .cr-file-head .cr-icon svg { width: 13px; height: 13px; }
      .cr-file-status { flex: none; width: 16px; text-align: center; font-weight: 700; }
      .cr-file-status.added { color: var(--color-success); }
      .cr-file-status.removed { color: var(--color-error); }
      .cr-file-status.modified { color: var(--color-warning); }
      .cr-file-status.renamed { color: var(--color-info); }
      .cr-file-name { flex: 1 1 auto; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .cr-file-nodiff { padding: 9px 10px; font-size: 0.8125rem; color: var(--color-text-tertiary); }
      .cr-diff { overflow-x: auto; }
      .cr-diff-table { width: 100%; border-collapse: collapse; font-family: var(--font-mono); font-size: 0.78125rem; line-height: 1.45; }
      .cr-diff-table td { padding: 0 6px; vertical-align: top; }
      .cr-diff-no { width: 1%; min-width: 26px; text-align: right; color: var(--color-text-muted); user-select: none; }
      .cr-diff-text { white-space: pre; }
      .cr-diff-hunk td { padding: 3px 6px; background: var(--color-accent-soft); color: var(--color-accent-primary); }
      .cr-diff-add { background: var(--color-success-bg); }
      .cr-diff-add .cr-diff-text { color: var(--color-success); }
      .cr-diff-del { background: var(--color-error-bg); }
      .cr-diff-del .cr-diff-text { color: var(--color-error); }
      .cr-diff-truncated { padding: 5px 8px; font-size: 0.78125rem; color: var(--color-text-tertiary); }
      .cr-row-review { display: inline-flex; align-items: center; gap: 5px; height: 24px; padding: 0 10px;
                       border: 1px solid var(--color-border-primary); border-radius: var(--radius-pill);
                       background: var(--color-bg-primary); color: var(--color-text-secondary);
                       font-size: 0.8125rem; font-weight: 400; font-family: var(--font-sans);
                       line-height: 1; cursor: pointer; white-space: nowrap;
                       transition: background var(--transition-fast), border-color var(--transition-fast), color var(--transition-fast); }
      .cr-row-review .cr-icon svg { width: 13px; height: 13px; }
      .cr-row-review:hover:not(:disabled) { background: color-mix(in srgb, var(--color-accent-primary) 8%, transparent);
                       border-color: var(--color-accent-primary); color: var(--color-accent-primary); }
      .cr-row-review:disabled { background: var(--color-bg-tertiary);
                       border-color: transparent; color: var(--color-text-tertiary); cursor: default; }
      .cr-row-review.running { background: var(--color-warning-bg); border-color: var(--color-warning-border);
                       color: var(--color-warning-text); cursor: default; }
      .cr-row-review.running .cr-icon { animation: cr-pulse 1.3s ease-in-out infinite; }
      @keyframes cr-pulse { 0%, 100% { opacity: 0.35; } 50% { opacity: 0.9; } }
      .cr-ai-card { padding: 10px 12px; }
      .cr-ai-head { display: flex; align-items: center; gap: 6px; }
      .cr-ai-icon { display: inline-flex; color: var(--color-accent-primary); }
      .cr-ai-icon svg { width: 14px; height: 14px; }
      .cr-ai-title { font-size: 0.84375rem; font-weight: 600; color: var(--color-text-primary); }
      .cr-ai-status { display: inline-flex; align-items: center; gap: 5px; font-size: 0.78125rem;
                      color: var(--color-text-tertiary); }
      .cr-ai-spinner { display: inline-flex; animation: cr-spin 0.9s linear infinite; }
      .cr-ai-spinner svg { width: 0.8125rem; height: 0.8125rem; }
      .cr-ai-status.running { color: var(--color-accent-primary); }
      .cr-ai-status.failed { color: var(--color-error); }
      .cr-ai-link { border: none; background: transparent; padding: 2px 6px; margin: -2px -6px;
                    border-radius: 6px; font-size: 0.78125rem; color: var(--color-accent-primary);
                    cursor: pointer; font-family: inherit; }
      .cr-ai-link:hover { background: color-mix(in srgb, var(--color-accent-primary) 8%, transparent); }
      .cr-ai-note { margin-top: 6px; line-height: 1.5; }
      .cr-ai-body { margin-top: 8px; font-size: 0.875rem; line-height: 1.6; color: var(--color-text-primary); }
      .cr-ai-retry { margin-top: 8px; display: inline-block; }
    `;
    document.head.appendChild(style);
  };

  // ── Runtime ──────────────────────────────────────────────────────────────

  const runtimes = new Map();

  function create(ctx) {
    const key = (ctx && ctx.sessionId) || "default";
    const existing = runtimes.get(key);
    if (existing) return existing;
    const rt = {
      key: key,
      booted: false,
      connected: false,
      account: null,
      view: "loading",
      section: readStored(SECTION_KEY, SECTIONS, "recent"),
      density: readStored(DENSITY_KEY, DENSITIES, "detailed"),
      items: [],
      listLoading: false,
      listError: null,
      listAt: 0,
      detail: null,
      detailKey: null,
      detailTab: "summary",
      files: [],
      filesFor: null,
      filesLoading: false,
      filesError: null,
      expandedFiles: {},
      checksOpen: false,
      reviewPrompt: "",
      promptOpen: false,
      promptDraft: "",
      promptError: null,
      promptSaving: false,
      approveOpen: false,
      approving: false,
      approveChecking: false,
      approveError: null,
      mergeOpen: false,
      merging: false,
      mergeChecking: false,
      mergeMethod: null,
      mergeError: null,
      accessKey: null,
      accessOk: null,
      accessCheck: null,
      reviewNotice: null,
      review: null,
      reviewFor: null,
      reviewBusy: false,
      reviewPollTimer: null,
      listReviewBusy: {},
      listReviewTimer: null,
      noticeTimer: null,
      commentDraft: "",
      commentOpen: false,
      commenting: false,
      commentError: null,
      commentFocused: false,
      flow: null,
      pollTimer: null,
      connectNotice: null,
      menuOpen: false,
      accountOpen: false,
      dismissHandler: null,
      el: null,
      releaseWidth: null,
      disposed: false
    };
    runtimes.set(key, rt);
    rt.dispose = () => {
      if (rt.disposed) return;
      rt.disposed = true;
      rt.flow = null;
      clearPollTimer(rt);
      clearReviewPoll(rt);
      clearListReviewPoll(rt);
      if (rt.accessWatch) clearInterval(rt.accessWatch);
      rt.accessWatch = null;
      if (rt.noticeTimer) clearTimeout(rt.noticeTimer);
      removeDismiss(rt);
      if (rt.releaseWidth) {
        try { rt.releaseWidth(); } catch (e) { /* already released */ }
        rt.releaseWidth = null;
      }
      rt.el = null;
      runtimes.delete(key);
    };
    return rt;
  }

  const clearPollTimer = (rt) => {
    if (rt.pollTimer) {
      clearTimeout(rt.pollTimer);
      rt.pollTimer = null;
    }
  };

  const removeDismiss = (rt) => {
    if (rt.dismissHandler) {
      document.removeEventListener("mousedown", rt.dismissHandler);
      rt.dismissHandler = null;
    }
  };

  const syncDismiss = (rt) => {
    if (!rt.menuOpen && !rt.accountOpen) {
      removeDismiss(rt);
      return;
    }
    if (rt.dismissHandler) return;
    rt.dismissHandler = (e) => {
      const target = e.target;
      if (target && target.closest && target.closest(MENU_SELECTOR)) return;
      rt.menuOpen = false;
      rt.accountOpen = false;
      removeDismiss(rt);
      paint(rt);
    };
    document.addEventListener("mousedown", rt.dismissHandler);
  };

  const requestWidth = (rt) => {
    if (rt.releaseWidth) return;
    const aside = window.Clacky && Clacky.Aside;
    if (!aside || typeof aside.requestWidth !== "function") return;
    try { rt.releaseWidth = aside.requestWidth(ASIDE_WIDTH); } catch (e) { rt.releaseWidth = null; }
  };

  const paint = (rt) => {
    if (!rt || !rt.el || !rt.el.container) return;
    draw(rt.el.container, rt);
    syncAccessWatch(rt);
  };

  async function boot(rt) {
    rt.booted = true;
    try {
      const data = await api.get("/status");
      rt.connected = !!data.connected;
      rt.account = data.account || null;
      rt.reviewPrompt = data.review_prompt || "";
      rt.view = rt.connected ? "list" : "disconnected";
      paint(rt);
      if (rt.connected) loadList(rt, false);
    } catch (err) {
      rt.booted = false;
      rt.view = "disconnected";
      rt.connectNotice = t("connect.network");
      paint(rt);
    }
  }

  async function startAuth(rt) {
    if (rt.flow) return;
    const flow = {};
    rt.flow = flow;
    rt.connectNotice = null;
    paint(rt);
    try {
      const data = await api.post("/auth/start", {});
      if (rt.disposed || rt.flow !== flow) return;
      Object.assign(flow, {
        id: data.flow_id,
        userCode: data.user_code || "",
        completeUri: data.verification_uri_complete || data.verification_uri || "",
        interval: Math.max(1, Number(data.interval) || 5),
        expiresAt: Date.now() + (Number(data.expires_in) || 900) * 1000
      });
      paint(rt);
      schedulePoll(rt, flow.interval);
    } catch (err) {
      if (rt.disposed || rt.flow !== flow) return;
      flow.error = err.errorType === "not_configured" ? t("connect.unavailable") : t("connect.network");
      paint(rt);
    }
  }

  const cancelAuth = (rt) => {
    clearPollTimer(rt);
    rt.flow = null;
    rt.view = "disconnected";
    rt.connectNotice = null;
    paint(rt);
    rt.el.container.querySelector(".cr-connect-btn").focus();
  };

  const authLost = (rt, message) => {
    clearPollTimer(rt);
    clearReviewPoll(rt);
    clearListReviewPoll(rt);
    rt.connected = false;
    rt.account = null;
    rt.items = [];
    rt.detail = null;
    rt.detailKey = null;
    rt.review = null;
    rt.reviewFor = null;
    rt.reviewBusy = false;
    rt.listReviewBusy = {};
    rt.files = [];
    rt.filesFor = null;
    rt.listLoading = false;
    rt.approveOpen = false;
    rt.approveChecking = false;
    rt.mergeOpen = false;
    rt.mergeChecking = false;
    rt.mergeMethod = null;
    rt.mergeError = null;
    rt.accessKey = null;
    rt.accessOk = null;
    rt.accessCheck = null;
    rt.promptOpen = false;
    rt.commentDraft = "";
    rt.commentOpen = false;
    rt.commentError = null;
    rt.view = "disconnected";
    rt.connectNotice = message || t("connect.expired");
    paint(rt);
  };

  const disconnect = async (rt) => {
    rt.accountOpen = false;
    removeDismiss(rt);
    try { await api.post("/logout", {}); } catch (e) { /* token already gone */ }
    authLost(rt, t("connect.disconnected"));
  };

  const showNotice = (rt, text, kind) => {
    rt.reviewNotice = { text: text, kind: kind || "ok" };
    if (rt.noticeTimer) clearTimeout(rt.noticeTimer);
    rt.noticeTimer = setTimeout(() => {
      rt.noticeTimer = null;
      rt.reviewNotice = null;
      paint(rt);
    }, 2600);
  };

  const openPromptDialog = (rt) => {
    rt.promptOpen = true;
    rt.promptDraft = reviewPromptTemplate(rt);
    rt.promptError = null;
    rt.promptSaving = false;
    paint(rt);
  };

  const closePromptDialog = (rt) => {
    rt.promptOpen = false;
    rt.promptError = null;
    rt.promptSaving = false;
    paint(rt);
  };

  async function savePrompt(rt) {
    if (rt.promptSaving) return;
    const text = String(rt.promptDraft == null ? "" : rt.promptDraft).trim();
    rt.promptSaving = true;
    rt.promptError = null;
    paint(rt);
    try {
      const value = text === defaultReviewPrompt() ? "" : text;
      const data = await api.post("/settings", { review_prompt: value });
      rt.reviewPrompt = data.review_prompt || "";
      rt.promptSaving = false;
      rt.promptOpen = false;
      showNotice(rt, t("prompt.saved"));
      paint(rt);
    } catch (err) {
      rt.promptSaving = false;
      if (err.status === 401) {
        authLost(rt, t("connect.expired"));
        return;
      }
      rt.promptError = t("prompt.failed", { message: err.message || String(err) });
      paint(rt);
    }
  }

  // Writes need the GitHub App installed on the repo; without one GitHub
  // rejects with 403, so check first and surface the install hint up front.
  const writeAccess = (rt) => {
    const d = rt.detail;
    if (!d || !d.owner) return Promise.resolve(null);
    const key = rt.detailKey;
    if (rt.accessKey === key) {
      if (rt.accessOk !== null) return Promise.resolve(rt.accessOk);
      if (rt.accessCheck) return rt.accessCheck;
    }
    const path = "/prs/" + enc(d.owner) + "/" + enc(d.repo) + "/" + d.number + "/access";
    rt.accessKey = key;
    rt.accessOk = null;
    const check = api.get(path).then((data) => {
      const allowed = !data || data.can_write !== false;
      if (rt.accessKey === key) {
        rt.accessOk = allowed;
        rt.accessCheck = null;
      }
      return allowed;
    }).catch(() => {
      if (rt.accessKey === key) rt.accessCheck = null;
      return null;
    });
    rt.accessCheck = check;
    return check;
  };

  // A cached "not installed" goes stale as soon as the App is installed, so
  // any explicit retry or a return to the tab has to ask GitHub again.
  const forgetDeniedAccess = (rt) => {
    if (rt.accessOk !== false) return;
    rt.accessKey = null;
    rt.accessOk = null;
    rt.accessCheck = null;
  };

  const recheckWriteAccess = (rt) => {
    if (!rt || rt.disposed || rt.accessOk !== false) return;
    const key = rt.detailKey;
    forgetDeniedAccess(rt);
    writeAccess(rt).then((allowed) => {
      if (rt.disposed || rt.detailKey !== key || allowed === false) return;
      let changed = false;
      if (rt.approveError === t("access.notInstalled")) {
        rt.approveError = null;
        changed = true;
      }
      if (rt.mergeError === t("access.notInstalled")) {
        rt.mergeError = null;
        changed = true;
      }
      if (rt.commentError === t("access.notInstalled")) {
        rt.commentError = null;
        changed = true;
      }
      if (changed) paint(rt);
    });
  };

  const denyAccess = (rt) => {
    rt.accessKey = rt.detailKey;
    rt.accessOk = false;
    rt.accessCheck = null;
  };

  // Focus events do not always fire when the install happens in another
  // browser window, so a dialog blocked on the missing App keeps asking
  // GitHub until the App shows up.
  const syncAccessWatch = (rt) => {
    const blocked = rt && !rt.disposed && rt.accessOk === false && (
      rt.approveError === t("access.notInstalled") ||
      rt.mergeError === t("access.notInstalled") ||
      rt.commentError === t("access.notInstalled"));
    if (blocked && !rt.accessWatch) {
      rt.accessWatch = setInterval(() => recheckWriteAccess(rt), ACCESS_POLL_MS);
    } else if (!blocked && rt.accessWatch) {
      clearInterval(rt.accessWatch);
      rt.accessWatch = null;
    }
  };

  const openApproveDialog = (rt) => {
    if (rt.approveChecking) return;
    const key = rt.detailKey;
    rt.approveChecking = true;
    forgetDeniedAccess(rt);
    paint(rt);
    writeAccess(rt).then((allowed) => {
      rt.approveChecking = false;
      if (rt.disposed || rt.detailKey !== key) return;
      if (rt.approveOpen) {
        paint(rt);
        return;
      }
      rt.approveOpen = true;
      rt.approveError = allowed === false ? t("access.notInstalled") : null;
      paint(rt);
    });
  };

  const closeApproveDialog = (rt) => {
    if (rt.approving) return;
    rt.approveOpen = false;
    rt.approveError = null;
    paint(rt);
  };

  async function submitApprove(rt) {
    const d = rt.detail;
    if (!d || !d.pr || rt.approving) return;
    const key = rt.detailKey;
    rt.approving = true;
    rt.approveError = null;
    paint(rt);
    try {
      const allowed = await writeAccess(rt);
      if (rt.detailKey !== key) return;
      if (allowed === false) {
        rt.approving = false;
        rt.approveError = t("access.notInstalled");
        paint(rt);
        return;
      }
      await api.post("/prs/" + enc(d.owner) + "/" + enc(d.repo) + "/" + d.number + "/approve", {});
      if (rt.detailKey !== key) return;
      rt.approving = false;
      rt.approveOpen = false;
      if (rt.detail && rt.detail.pr) {
        rt.detail.pr.reviews = (rt.detail.pr.reviews || []).concat([{
          author: {
            login: (rt.account && rt.account.login) || "",
            avatar_url: (rt.account && rt.account.avatar_url) || ""
          },
          state: "approved",
          body: "",
          submitted_at: new Date().toISOString()
        }]);
      }
      showNotice(rt, t("action.approved"));
      paint(rt);
      loadDetail(rt, key);
    } catch (err) {
      if (rt.detailKey !== key) return;
      rt.approving = false;
      if (err.status === 401) {
        authLost(rt, t("connect.expired"));
        return;
      }
      if (err.errorType === "app_not_installed") {
        denyAccess(rt);
        rt.approveError = t("access.notInstalled");
      } else {
        rt.approveError = t("detail.approve.failed", { message: err.message || String(err) });
      }
      paint(rt);
    }
  }

  const openMergeDialog = (rt) => {
    if (rt.mergeChecking) return;
    const key = rt.detailKey;
    rt.mergeChecking = true;
    rt.mergeMethod = null;
    forgetDeniedAccess(rt);
    paint(rt);
    writeAccess(rt).then((allowed) => {
      rt.mergeChecking = false;
      if (rt.disposed || rt.detailKey !== key) return;
      if (rt.mergeOpen) {
        paint(rt);
        return;
      }
      rt.mergeOpen = true;
      rt.mergeMethod = rememberedMergeMethod(rt.detail && rt.detail.pr);
      rt.mergeError = allowed === false ? t("access.notInstalled") : null;
      paint(rt);
    });
  };

  const closeMergeDialog = (rt) => {
    if (rt.merging) return;
    rt.mergeOpen = false;
    rt.mergeMethod = null;
    rt.mergeError = null;
    paint(rt);
  };

  async function submitMerge(rt) {
    const d = rt.detail;
    if (!d || !d.pr || rt.merging) return;
    const key = rt.detailKey;
    rt.merging = true;
    rt.mergeError = null;
    paint(rt);
    try {
      const allowed = await writeAccess(rt);
      if (rt.detailKey !== key) return;
      if (allowed === false) {
        rt.merging = false;
        rt.mergeError = t("access.notInstalled");
        paint(rt);
        return;
      }
      const payload = rt.mergeMethod ? { merge_method: rt.mergeMethod } : {};
      await api.post("/prs/" + enc(d.owner) + "/" + enc(d.repo) + "/" + d.number + "/merge", payload);
      if (rt.detailKey !== key) return;
      rt.merging = false;
      rt.mergeOpen = false;
      if (rt.detail && rt.detail.pr) {
        rt.detail.pr.state = "merged";
        rt.detail.pr.merged = true;
        rt.detail.pr.merged_at = new Date().toISOString();
      }
      showNotice(rt, t("action.merged"));
      paint(rt);
      loadDetail(rt, key);
    } catch (err) {
      if (rt.detailKey !== key) return;
      rt.merging = false;
      if (err.status === 401) {
        authLost(rt, t("connect.expired"));
        return;
      }
      if (err.errorType === "app_not_installed") {
        denyAccess(rt);
        rt.mergeError = t("access.notInstalled");
      } else {
        rt.mergeError = err.errorType === "not_mergeable" ? t("detail.merge.blocked") :
          t("detail.merge.failed", { message: err.message || String(err) });
      }
      paint(rt);
    }
  }

  async function submitComment(rt) {
    const d = rt.detail;
    if (!d || !d.pr || rt.commenting) return;
    const text = String(rt.commentDraft || "").trim();
    if (!text) return;
    const key = rt.detailKey;
    rt.commenting = true;
    rt.commentError = null;
    paint(rt);
    try {
      const allowed = await writeAccess(rt);
      if (rt.detailKey !== key) return;
      if (allowed === false) {
        rt.commenting = false;
        rt.commentError = t("access.notInstalled");
        paint(rt);
        return;
      }
      await api.post("/prs/" + enc(d.owner) + "/" + enc(d.repo) + "/" + d.number + "/comments", { body: text });
      if (rt.detailKey !== key) return;
      rt.commenting = false;
      rt.commentDraft = "";
      rt.commentOpen = false;
      rt.commentFocused = false;
      paint(rt);
      loadDetail(rt, key);
    } catch (err) {
      if (rt.detailKey !== key) return;
      rt.commenting = false;
      if (err.status === 401) {
        authLost(rt, t("connect.expired"));
        return;
      }
      if (err.errorType === "app_not_installed") {
        denyAccess(rt);
        rt.commentError = t("access.notInstalled");
      } else {
        rt.commentError = t("comment.failed", { message: err.message || String(err) });
      }
      paint(rt);
    }
  }

  function schedulePoll(rt, delaySeconds) {
    clearPollTimer(rt);
    const flow = rt.flow;
    if (!flow) return;
    rt.pollTimer = setTimeout(() => { pollFlow(rt, flow); }, Math.max(1, Number(delaySeconds) || 5) * 1000);
  }

  function setFlowHint(rt, text) {
    if (!rt || !rt.el || !rt.el.container) return;
    const hint = rt.el.container.querySelector(".cr-flow-hint");
    if (hint) hint.textContent = text;
  }

  async function pollFlow(rt, flow) {
    rt.pollTimer = null;
    if (!flow || rt.flow !== flow) return;
    if (Date.now() > flow.expiresAt) {
      rt.flow = null;
      rt.view = "disconnected";
      rt.connectNotice = t("flow.expired");
      paint(rt);
      return;
    }
    let data;
    try {
      data = await api.post("/auth/poll", { flow_id: flow.id });
    } catch (err) {
      if (rt.flow !== flow) return;
      if (err.status === 404) {
        rt.flow = null;
        rt.view = "disconnected";
        rt.connectNotice = t("flow.expired");
        paint(rt);
        return;
      }
      setFlowHint(rt, t("flow.retrying"));
      schedulePoll(rt, flow.interval);
      return;
    }
    if (rt.flow !== flow) return;
    if (data.status === "pending") {
      if (data.interval) flow.interval = Math.max(1, Number(data.interval));
      setFlowHint(rt, t("flow.hint"));
      schedulePoll(rt, flow.interval);
      return;
    }
    if (data.status === "success") {
      rt.flow = null;
      rt.connected = true;
      rt.account = data.account || null;
      rt.items = [];
      rt.listError = null;
      rt.connectNotice = null;
      rt.view = "list";
      paint(rt);
      loadList(rt, false);
      return;
    }
    rt.flow = null;
    rt.view = "disconnected";
    if (data.status === "denied") rt.connectNotice = t("flow.denied");
    else if (data.status === "expired") rt.connectNotice = t("flow.expired");
    else rt.connectNotice = t("flow.failed", { message: data.message || data.error || "" });
    paint(rt);
  }

  async function loadList(rt, refresh) {
    if (rt.listLoading) return;
    rt.listLoading = true;
    rt.listError = null;
    const section = rt.section;
    paint(rt);
    try {
      const query = "/prs?section=" + enc(section) + "&limit=" + LIST_LIMIT + (refresh ? "&refresh=1" : "");
      const data = await api.get(query);
      if (rt.section === section) {
        rt.items = data.items || [];
        rt.listAt = Date.now();
      }
    } catch (err) {
      if (rt.section === section) {
        rt.listLoading = false;
        if (err.status === 401 || err.errorType === "not_connected") {
          authLost(rt, t("connect.expired"));
          return;
        }
        rt.listError = err.errorType === "app_not_installed" ? t("list.permission") : (err.message || String(err));
      }
    }
    rt.listLoading = false;
    scheduleListReviewPoll(rt);
    paint(rt);
  }

  const itemKey = (item) => (item.repo || "") + "#" + item.number;

  const splitRepo = (full) => {
    const parts = String(full || "").split("/");
    return { owner: parts[0] || "", repo: parts[1] || "" };
  };

  const defaultReviewPrompt = () => DEFAULT_REVIEW_PROMPTS[lang()] || DEFAULT_REVIEW_PROMPTS.zh;

  const reviewPromptTemplate = (rt) => ((rt.reviewPrompt || "").trim() || defaultReviewPrompt());

  const renderPrompt = (template, values) => String(template || "")
    .replace(/\{(url|repo|number|title)\}/g, (match, key) => (values[key] == null ? match : String(values[key])));

  const prUrl = (pr, d) => pr.url || ("https://github.com/" + (pr.repo || (d.owner + "/" + d.repo)) + "/pull/" + (pr.number || d.number));

  const openSession = (id) => {
    if (!id) return;
    window.open(location.pathname + "#session/" + id, "_blank", "noopener");
  };

  const syncListReview = (rt, key) => {
    const item = (rt.items || []).find((it) => itemKey(it) === key);
    if (item && rt.review) item.review = rt.review.status;
  };

  const reviewSessionName = (repo, number) => t("review.sessionName", { repo: repo + "#" + number });

  const buildReviewPrompt = (rt, url, repo, number, title) => renderPrompt(reviewPromptTemplate(rt), {
    url: url,
    repo: repo,
    number: number,
    title: title || ""
  });

  const postReview = (owner, repo, number, text, name) => api.post(
    "/prs/" + enc(owner) + "/" + enc(repo) + "/" + number + "/reviews",
    { prompt: text, name: name }
  );

  const clearReviewPoll = (rt) => {
    if (rt.reviewPollTimer) {
      clearTimeout(rt.reviewPollTimer);
      rt.reviewPollTimer = null;
    }
  };

  const listRunningReviews = (rt) => (rt.items || []).filter((it) => it.review === "running");

  const clearListReviewPoll = (rt) => {
    if (rt.listReviewTimer) {
      clearTimeout(rt.listReviewTimer);
      rt.listReviewTimer = null;
    }
  };

  const scheduleListReviewPoll = (rt) => {
    clearListReviewPoll(rt);
    if (rt.disposed || rt.view !== "list" || !listRunningReviews(rt).length) return;
    rt.listReviewTimer = setTimeout(() => {
      rt.listReviewTimer = null;
      if (rt.disposed || rt.view !== "list") return;
      loadListReviews(rt);
    }, REVIEW_POLL_MS);
  };

  async function loadListReviews(rt) {
    try {
      const data = await api.get("/reviews");
      if (rt.disposed || rt.view !== "list") return;
      const map = data.reviews || {};
      (rt.items || []).forEach((it) => {
        const record = map[itemKey(it)];
        if (record && record.status) it.review = record.status;
      });
      scheduleListReviewPoll(rt);
      paint(rt);
    } catch (err) {
      if (rt.disposed) return;
      if (err.status === 401) {
        authLost(rt, t("connect.expired"));
        return;
      }
      scheduleListReviewPoll(rt);
    }
  }

  async function startListReview(rt, item) {
    if (!item || rt.disposed) return;
    const key = itemKey(item);
    if (item.review === "running" || rt.listReviewBusy[key]) return;
    const parts = splitRepo(item.repo);
    if (!parts.owner || !parts.repo) return;
    const repoName = item.repo;
    const text = buildReviewPrompt(
      rt,
      prUrl(item, { owner: parts.owner, repo: parts.repo, number: item.number }),
      repoName,
      item.number,
      item.title
    );
    rt.listReviewBusy[key] = true;
    paint(rt);
    try {
      const data = await postReview(parts.owner, parts.repo, item.number, text, reviewSessionName(repoName, item.number));
      delete rt.listReviewBusy[key];
      if (rt.disposed) return;
      if (data.review && data.review.status) item.review = data.review.status;
      scheduleListReviewPoll(rt);
      paint(rt);
    } catch (err) {
      delete rt.listReviewBusy[key];
      if (rt.disposed) return;
      if (err.status === 401) {
        authLost(rt, t("connect.expired"));
        return;
      }
      showNotice(rt, t("review.startFailed", { message: err.message || String(err) }), "error");
      paint(rt);
    }
  }

  const scheduleReviewPoll = (rt) => {
    clearReviewPoll(rt);
    if (rt.disposed) return;
    rt.reviewPollTimer = setTimeout(() => {
      rt.reviewPollTimer = null;
      if (rt.disposed || rt.view !== "detail" || !rt.detail) return;
      if (!rt.review || rt.review.status !== "running") return;
      loadReview(rt);
    }, REVIEW_POLL_MS);
  };

  async function loadReview(rt) {
    const d = rt.detail;
    if (!d) return;
    const key = rt.detailKey;
    try {
      const data = await api.get("/prs/" + enc(d.owner) + "/" + enc(d.repo) + "/" + d.number + "/reviews");
      if (rt.detailKey !== key || !rt.detail) return;
      rt.review = data.review || null;
      rt.reviewFor = key;
      if (rt.review && rt.review.status === "running") scheduleReviewPoll(rt);
      paint(rt);
    } catch (err) {
      if (rt.detailKey !== key || !rt.detail) return;
      if (err.status === 401) {
        authLost(rt, t("connect.expired"));
        return;
      }
      scheduleReviewPoll(rt);
    }
  }

  async function startReview(rt) {
    const d = rt.detail;
    const pr = d && d.pr;
    if (!d || !pr || rt.reviewBusy) return;
    if (rt.review && rt.review.status === "running" && rt.reviewFor === rt.detailKey) return;
    const key = rt.detailKey;
    const repoName = pr.repo || (d.owner + "/" + d.repo);
    const number = pr.number || d.number;
    const text = buildReviewPrompt(rt, prUrl(pr, d), repoName, number, pr.title);
    rt.reviewBusy = true;
    paint(rt);
    try {
      const data = await postReview(d.owner, d.repo, d.number, text, reviewSessionName(repoName, number));
      if (rt.detailKey !== key) return;
      rt.reviewBusy = false;
      rt.review = data.review || null;
      rt.reviewFor = key;
      syncListReview(rt, key);
      if (rt.review && rt.review.status === "running") scheduleReviewPoll(rt);
      paint(rt);
    } catch (err) {
      if (rt.detailKey !== key) return;
      rt.reviewBusy = false;
      if (err.status === 401) {
        authLost(rt, t("connect.expired"));
        return;
      }
      showNotice(rt, t("review.startFailed", { message: err.message || String(err) }), "error");
      paint(rt);
    }
  }

  const myReviewState = (pr, login) => {
    if (!login) return null;
    const mine = (pr.reviews || []).filter((review) => {
      const state = String(review.state || "").toLowerCase();
      return review.author && review.author.login === login && review.submitted_at &&
        state !== "pending" && state !== "commented";
    });
    if (!mine.length) return null;
    mine.sort((a, b) => new Date(a.submitted_at).getTime() - new Date(b.submitted_at).getTime());
    return String(mine[mine.length - 1].state || "").toLowerCase();
  };

  const approvedByMe = (pr, rt) => myReviewState(pr, rt.account && rt.account.login) === "approved";

  const canApprove = (pr, rt) => {
    if (!pr || pr.state !== "open" || pr.draft) return false;
    return !approvedByMe(pr, rt);
  };

  // BLOCKED / UNSTABLE is left to GitHub: it answers 405 with the exact reason.
  const canMerge = (pr) => {
    if (!pr || pr.state !== "open" || pr.draft || pr.merged) return false;
    return pr.mergeable !== "conflicting";
  };

  function openDetail(rt, item) {
    const parts = splitRepo(item.repo);
    rt.detailKey = itemKey(item);
    rt.detail = {
      owner: parts.owner,
      repo: parts.repo,
      number: item.number,
      item: item,
      pr: null,
      commits: [],
      loading: true,
      error: null
    };
    rt.detailTab = "summary";
    rt.files = [];
    rt.filesFor = null;
    rt.filesError = null;
    rt.filesLoading = false;
    rt.expandedFiles = {};
    rt.checksOpen = false;
    rt.approveOpen = false;
    rt.approveError = null;
    rt.approveChecking = false;
    rt.mergeOpen = false;
    rt.mergeError = null;
    rt.mergeMethod = null;
    rt.mergeChecking = false;
    rt.accessKey = null;
    rt.accessOk = null;
    rt.accessCheck = null;
    rt.reviewNotice = null;
    clearReviewPoll(rt);
    clearListReviewPoll(rt);
    rt.review = null;
    rt.reviewFor = rt.detailKey;
    rt.reviewBusy = false;
    rt.commentDraft = "";
    rt.commentOpen = false;
    rt.commentError = null;
    rt.commenting = false;
    rt.view = "detail";
    paint(rt);
    writeAccess(rt);
    loadDetail(rt, rt.detailKey);
  }

  async function loadDetail(rt, key) {
    const d = rt.detail;
    if (!d) return;
    try {
      const path = "/prs/" + enc(d.owner) + "/" + enc(d.repo) + "/" + d.number;
      const data = await api.get(path);
      if (rt.detailKey !== key || !rt.detail) return;
      rt.detail.pr = data.pull_request || null;
      rt.review = data.review || null;
      rt.reviewFor = key;
      syncListReview(rt, key);
      if (rt.review && rt.review.status === "running") scheduleReviewPoll(rt);
      rt.detail.commits = data.commits || [];
      rt.detail.loading = false;
      rt.detail.error = null;
    } catch (err) {
      if (rt.detailKey !== key || !rt.detail) return;
      rt.detail.loading = false;
      if (err.status === 401) {
        authLost(rt, t("connect.expired"));
        return;
      }
      rt.detail.error = err.errorType === "app_not_installed" ? t("list.permission") : (err.message || String(err));
    }
    paint(rt);
  }

  async function loadFiles(rt) {
    const d = rt.detail;
    if (!d || rt.filesLoading) return;
    const key = rt.detailKey;
    rt.filesLoading = true;
    rt.filesError = null;
    paint(rt);
    try {
      const path = "/prs/" + enc(d.owner) + "/" + enc(d.repo) + "/" + d.number + "/files";
      const data = await api.get(path);
      if (rt.detailKey !== key) return;
      rt.files = data.files || [];
      rt.filesFor = key;
      if (rt.files.length === 1) rt.expandedFiles[rt.files[0].filename] = true;
    } catch (err) {
      if (rt.detailKey !== key) return;
      rt.filesLoading = false;
      if (err.status === 401) {
        authLost(rt, t("connect.expired"));
        return;
      }
      rt.filesError = err.message || String(err);
      paint(rt);
      return;
    }
    rt.filesLoading = false;
    paint(rt);
  }

  // ── Views ────────────────────────────────────────────────────────────────

  const scrollViewKey = (rt) => (rt.detail
    ? "detail:" + (rt.detailKey || "") + ":" + (rt.detailTab || "summary")
    : "list");

  function draw(container, rt) {
    if (!container) return;
    const viewKey = scrollViewKey(rt);
    const prevBody = container.querySelector(".cr-body");
    const prevTop = prevBody ? prevBody.scrollTop : 0;
    const keepScroll = rt.drawnViewKey === viewKey;
    container.replaceChildren();
    const root = el("div", "cr-root");
    container.appendChild(root);
    if (rt.view === "loading") {
      root.appendChild(headerBar(t("tab")));
      const body = el("div", "cr-body cr-list");
      body.appendChild(listSkeleton(t("loading")));
      root.appendChild(body);
    } else if (rt.view === "disconnected") {
      drawConnect(root, rt);
      if (rt.flow) drawAuthDialog(root, rt);
    } else if (rt.detail) drawDetail(root, rt);
    else drawList(root, rt);
    const body = root.querySelector(".cr-body");
    if (body) {
      if (keepScroll) body.scrollTop = prevTop;
      rt.drawnViewKey = viewKey;
    } else {
      rt.drawnViewKey = null;
    }
    syncDismiss(rt);
    if (rt.reviewNotice) {
      root.appendChild(el("div", "cr-toast " + (rt.reviewNotice.kind || "ok"), rt.reviewNotice.text));
    }
    if (rt.promptOpen && rt.view !== "disconnected" && rt.view !== "loading") drawPromptDialog(root, rt);
    if (rt.approveOpen && rt.detail && rt.detail.pr) drawApproveDialog(root, rt);
    if (rt.mergeOpen && rt.detail && rt.detail.pr) drawMergeDialog(root, rt);
  }

  function drawPromptDialog(root, rt) {
    const dialog = el("dialog", "cr-dialog");
    dialog.setAttribute("aria-label", t("prompt.title"));
    dialog.addEventListener("cancel", (event) => {
      event.preventDefault();
      closePromptDialog(rt);
    });
    const close = el("button", "cr-iconbtn cr-dialog-close");
    close.type = "button";
    close.setAttribute("aria-label", t("action.dismiss"));
    close.appendChild(icon("x"));
    close.addEventListener("click", () => closePromptDialog(rt));
    dialog.appendChild(close);
    dialog.appendChild(el("h2", "cr-h2", t("prompt.title")));
    dialog.appendChild(el("p", "cr-p", t("prompt.intro")));
    const area = document.createElement("textarea");
    area.className = "cr-dialog-textarea";
    area.value = rt.promptDraft || "";
    area.addEventListener("input", () => {
      rt.promptDraft = area.value;
      rt.promptError = null;
    });
    dialog.appendChild(area);
    if (rt.promptError) {
      const error = el("div", "cr-error-text", rt.promptError);
      error.setAttribute("role", "alert");
      dialog.appendChild(error);
    }
    const actions = el("div", "cr-dialog-actions");
    const reset = el("button", "cr-btn", t("prompt.reset"));
    reset.type = "button";
    reset.addEventListener("click", () => {
      rt.promptDraft = defaultReviewPrompt();
      area.value = rt.promptDraft;
    });
    actions.appendChild(reset);
    actions.appendChild(el("span", "cr-spacer"));
    const cancel = el("button", "cr-btn", t("action.dismiss"));
    cancel.type = "button";
    cancel.addEventListener("click", () => closePromptDialog(rt));
    actions.appendChild(cancel);
    const save = el("button", "cr-btn cr-btn-primary", t("action.save"));
    save.type = "button";
    save.disabled = !!rt.promptSaving;
    save.addEventListener("click", () => savePrompt(rt));
    actions.appendChild(save);
    dialog.appendChild(actions);
    root.appendChild(dialog);
    dialog.showModal();
    if (!rt.promptSaving) {
      area.focus();
      const end = area.value.length;
      try { area.setSelectionRange(end, end); } catch (e) { /* ignore */ }
    }
  }

  function drawApproveDialog(root, rt) {
    const pr = rt.detail.pr;
    const d = rt.detail;
    const dialog = el("dialog", "cr-dialog");
    dialog.setAttribute("aria-label", t("detail.approve.title"));
    dialog.addEventListener("cancel", (event) => {
      event.preventDefault();
      closeApproveDialog(rt);
    });
    const close = el("button", "cr-iconbtn cr-dialog-close");
    close.type = "button";
    close.setAttribute("aria-label", t("action.dismiss"));
    close.appendChild(icon("x"));
    close.addEventListener("click", () => closeApproveDialog(rt));
    dialog.appendChild(close);
    dialog.appendChild(el("h2", "cr-h2", t("detail.approve.title")));
    dialog.appendChild(el("p", "cr-p", t("detail.approve.body", {
      login: (rt.account && rt.account.login) || "ghost",
      repo: pr.repo || (d.owner + "/" + d.repo),
      number: pr.number || d.number
    })));
    const blocked = rt.approveError === t("access.notInstalled");
    if (blocked) {
      dialog.appendChild(installNote(false));
    } else if (rt.approveError) {
      const error = el("div", "cr-error-text", rt.approveError);
      error.setAttribute("role", "alert");
      dialog.appendChild(error);
    }
    const actions = el("div", "cr-dialog-actions");
    actions.appendChild(el("span", "cr-spacer"));
    const cancel = el("button", "cr-btn", t("action.dismiss"));
    cancel.type = "button";
    cancel.disabled = !!rt.approving;
    cancel.addEventListener("click", () => closeApproveDialog(rt));
    actions.appendChild(cancel);
    if (blocked) {
      const install = el("a", "cr-btn cr-btn-primary", t("action.installApp"));
      install.href = INSTALL_URL;
      install.target = "_blank";
      install.rel = "noopener noreferrer";
      actions.appendChild(install);
    } else {
      const confirm = el("button", "cr-btn cr-btn-primary", t("action.approve"));
      confirm.type = "button";
      confirm.disabled = !!rt.approving;
      confirm.addEventListener("click", () => submitApprove(rt));
      actions.appendChild(confirm);
    }
    dialog.appendChild(actions);
    root.appendChild(dialog);
    dialog.showModal();
  }

  function drawMergeDialog(root, rt) {
    const pr = rt.detail.pr;
    const d = rt.detail;
    const dialog = el("dialog", "cr-dialog");
    dialog.setAttribute("aria-label", t("detail.merge.title"));
    dialog.addEventListener("cancel", (event) => {
      event.preventDefault();
      closeMergeDialog(rt);
    });
    const close = el("button", "cr-iconbtn cr-dialog-close");
    close.type = "button";
    close.setAttribute("aria-label", t("action.dismiss"));
    close.appendChild(icon("x"));
    close.addEventListener("click", () => closeMergeDialog(rt));
    dialog.appendChild(close);
    dialog.appendChild(el("h2", "cr-h2", t("detail.merge.title")));
    const baseRef = pr.base_ref || (pr.base && pr.base.ref) || "base";
    dialog.appendChild(el("p", "cr-p", t("detail.merge.body", {
      head: pr.head_ref || (pr.head && pr.head.ref) || "head",
      base: baseRef,
      repo: pr.repo || (d.owner + "/" + d.repo),
      number: pr.number || d.number
    })));
    const methods = Array.isArray(pr.merge_methods) ? pr.merge_methods : [];
    if (methods.length > 1) {
      const box = el("div", "cr-merge-methods");
      box.setAttribute("role", "radiogroup");
      const options = [["", t("detail.merge.method.default"), t("detail.merge.desc.default", { base: baseRef })]].concat(
        methods.map((m) => [m, t("detail.merge.method." + m), t("detail.merge.desc." + m, { base: baseRef })])
      );
      options.forEach(([value, label, desc], index) => {
        if (index > 0) box.appendChild(el("div", "cr-merge-divider"));
        const on = (rt.mergeMethod || "") === value;
        const btn = el("button", "cr-merge-opt" + (on ? " on" : ""));
        btn.type = "button";
        btn.setAttribute("role", "radio");
        btn.setAttribute("aria-checked", on ? "true" : "false");
        btn.appendChild(icon("check", "cr-merge-check"));
        const texts = el("span", "cr-merge-opt-text");
        texts.appendChild(el("span", "cr-merge-opt-title", label));
        texts.appendChild(el("span", "cr-merge-opt-desc", desc));
        btn.appendChild(texts);
        btn.addEventListener("click", () => {
          rt.mergeMethod = value || null;
          if (value) writeStored(MERGE_METHOD_KEY, value); else clearStored(MERGE_METHOD_KEY);
          paint(rt);
        });
        box.appendChild(btn);
      });
      dialog.appendChild(box);
    }
    const blocked = rt.mergeError === t("access.notInstalled");
    if (blocked) {
      dialog.appendChild(installNote(false));
    } else if (rt.mergeError) {
      const error = el("div", "cr-error-text", rt.mergeError);
      error.setAttribute("role", "alert");
      dialog.appendChild(error);
    }
    const actions = el("div", "cr-dialog-actions");
    actions.appendChild(el("span", "cr-spacer"));
    const cancel = el("button", "cr-btn", t("action.dismiss"));
    cancel.type = "button";
    cancel.disabled = !!rt.merging;
    cancel.addEventListener("click", () => closeMergeDialog(rt));
    actions.appendChild(cancel);
    if (blocked) {
      const install = el("a", "cr-btn cr-btn-primary", t("action.installApp"));
      install.href = INSTALL_URL;
      install.target = "_blank";
      install.rel = "noopener noreferrer";
      actions.appendChild(install);
    } else {
      const confirm = el("button", "cr-btn cr-btn-primary",
        rt.merging ? t("action.merging") : t("action.merge"));
      confirm.type = "button";
      confirm.disabled = !!rt.merging;
      confirm.addEventListener("click", () => submitMerge(rt));
      actions.appendChild(confirm);
    }
    dialog.appendChild(actions);
    root.appendChild(dialog);
    dialog.showModal();
  }

  function commentBar(rt) {
    const bar = el("div", "cr-comment-bar");
    if (!rt.commentOpen) {
      const open = el("button", "cr-comment-trigger");
      open.type = "button";
      open.appendChild(icon("comment"));
      open.appendChild(el("span", null, t("comment.trigger")));
      open.addEventListener("click", () => {
        const key = rt.detailKey;
        forgetDeniedAccess(rt);
        writeAccess(rt).then((allowed) => {
          if (rt.disposed || rt.detailKey !== key || rt.commentOpen) return;
          rt.commentOpen = true;
          rt.commentFocused = true;
          rt.commentError = allowed === false ? t("access.notInstalled") : null;
          paint(rt);
        });
      });
      bar.appendChild(open);
      return bar;
    }
    const area = document.createElement("textarea");
    area.className = "cr-comment-input";
    area.rows = 1;
    area.placeholder = t("comment.placeholder");
    area.title = t("comment.hint");
    area.setAttribute("aria-label", t("comment.placeholder"));
    area.value = rt.commentDraft || "";
    const grow = () => {
      area.style.height = "auto";
      const border = area.offsetHeight - area.clientHeight;
      area.style.height = Math.min(120, Math.max(38, area.scrollHeight + border)) + "px";
    };
    area.addEventListener("input", () => {
      rt.commentDraft = area.value;
      rt.commentError = null;
      submit.disabled = !!rt.commenting || !area.value.trim();
      grow();
    });
    area.addEventListener("focus", () => { rt.commentFocused = true; });
    area.addEventListener("blur", () => { rt.commentFocused = false; });
    area.addEventListener("keydown", (event) => {
      if (event.key === "Enter" && (event.metaKey || event.ctrlKey)) {
        event.preventDefault();
        submitComment(rt);
      }
    });
    bar.appendChild(area);
    if (rt.commentError === t("access.notInstalled")) bar.appendChild(installNote(true));
    const actions = el("div", "cr-comment-actions");
    const cancel = el("button", "cr-btn", t("comment.cancel"));
    cancel.type = "button";
    cancel.disabled = !!rt.commenting;
    cancel.addEventListener("click", () => {
      rt.commentOpen = false;
      rt.commentFocused = false;
      rt.commentError = null;
      paint(rt);
    });
    actions.appendChild(cancel);
    const submit = el("button", "cr-btn cr-btn-primary cr-comment-submit", t("comment.submit"));
    submit.type = "button";
    submit.disabled = !!rt.commenting || !String(rt.commentDraft || "").trim();
    submit.addEventListener("click", () => submitComment(rt));
    actions.appendChild(submit);
    bar.appendChild(actions);
    if (rt.commentError && rt.commentError !== t("access.notInstalled")) {
      const error = el("div", "cr-comment-error", rt.commentError);
      error.setAttribute("role", "alert");
      bar.appendChild(error);
    }
    requestAnimationFrame(() => {
      if (!area.isConnected) return;
      grow();
      if (rt.commentFocused) {
        area.focus();
        const end = area.value.length;
        try { area.setSelectionRange(end, end); } catch (e) { /* ignore */ }
      }
    });
    return bar;
  }

  function headerBar(title, count) {
    const header = el("div", "cr-header");
    header.appendChild(el("span", "cr-header-title", title));
    if (count) header.appendChild(el("span", "cr-header-count", count));
    header.appendChild(el("span", "cr-spacer"));
    return header;
  }

  function emptyState(iconName, text, hint, fill) {
    const box = el("div", "cr-empty" + (fill ? " cr-empty-fill" : ""));
    const badge = el("div", "cr-empty-icon");
    badge.appendChild(icon(iconName));
    box.appendChild(badge);
    box.appendChild(el("div", "cr-empty-title", text));
    if (hint) box.appendChild(el("div", "cr-empty-hint", hint));
    return box;
  }

  function installLink() {
    const link = el("a", "cr-install-link", t("action.installApp"));
    link.href = INSTALL_URL;
    link.target = "_blank";
    link.rel = "noopener noreferrer";
    return link;
  }

  function installNote(withLink) {
    const note = el("div", "cr-install-note");
    note.setAttribute("role", "status");
    note.appendChild(icon("alert"));
    note.appendChild(el("span", null, t("access.notInstalled") + (withLink ? " " : "")));
    if (withLink) note.appendChild(installLink());
    return note;
  }

  function errorState(text, onRetry) {
    const box = el("div", "cr-empty");
    const badge = el("div", "cr-empty-icon cr-empty-icon-error");
    badge.appendChild(icon("x"));
    box.appendChild(badge);
    box.appendChild(el("div", "cr-empty-title", text));
    if (onRetry) {
      const btn = el("button", "cr-btn cr-empty-btn", t("action.retry"));
      btn.type = "button";
      btn.addEventListener("click", onRetry);
      box.appendChild(btn);
    }
    return box;
  }

  function drawConnect(root, rt) {
    const body = el("div", "cr-body cr-connect");
    root.appendChild(body);
    const content = el("div", "cr-connect-content");
    body.appendChild(content);
    content.appendChild(icon("prOpen"));
    content.appendChild(el("h2", "cr-h2", t("tab")));
    content.appendChild(el("p", "cr-p", t("connect.intro")));
    const btn = el("button", "cr-btn cr-btn-primary cr-connect-btn", t("action.connect"));
    btn.type = "button";
    btn.addEventListener("click", () => startAuth(rt));
    content.appendChild(btn);
    if (rt.connectNotice) content.appendChild(el("div", "cr-notice", rt.connectNotice));
  }

  function drawAuthDialog(root, rt) {
    const flow = rt.flow;
    const body = el("dialog", "cr-auth-dialog");
    const title = flow.id ? t("flow.title") : t("action.connect");
    body.setAttribute("aria-label", title);
    body.addEventListener("cancel", (event) => {
      event.preventDefault();
      cancelAuth(rt);
    });
    const close = el("button", "cr-iconbtn cr-auth-close");
    close.type = "button";
    close.setAttribute("aria-label", t("action.cancel"));
    close.appendChild(icon("x"));
    close.addEventListener("click", () => cancelAuth(rt));
    body.appendChild(close);
    body.appendChild(el("h2", "cr-h2", title));
    if (flow.error) {
      const error = el("div", "cr-error-text", flow.error);
      error.setAttribute("role", "alert");
      body.appendChild(error);
    } else if (!flow.id) {
      const status = el("p", "cr-p", t("action.connecting"));
      status.setAttribute("role", "status");
      body.appendChild(status);
    } else {
      drawFlow(body, flow);
    }
    root.appendChild(body);
    body.showModal();
  }

  function drawFlow(body, flow) {
    body.appendChild(el("p", "cr-p", t("flow.intro")));
    body.appendChild(el("div", "cr-usercode", flow.userCode));
    const actions = el("div", "cr-flow-actions");
    const open = el("a", "cr-btn cr-btn-primary");
    open.href = flow.completeUri || "https://github.com/login/device";
    open.target = "_blank";
    open.rel = "noopener noreferrer";
    open.appendChild(icon("external"));
    open.appendChild(el("span", null, t("action.openAuth")));
    actions.appendChild(open);
    const copy = el("button", "cr-btn");
    copy.type = "button";
    copy.appendChild(icon("copy"));
    const copyLabel = el("span", null, t("action.copy"));
    copy.appendChild(copyLabel);
    copy.addEventListener("click", () => {
      copyText(flow.userCode).then(() => {
        copyLabel.textContent = t("action.copied");
        setTimeout(() => { copyLabel.textContent = t("action.copy"); }, 1800);
      });
    });
    actions.appendChild(copy);
    body.appendChild(actions);
    body.appendChild(el("div", "cr-muted cr-flow-hint", t("flow.hint")));
  }

  function menuItem(label, checked, onPick) {
    const btn = el("button", "cr-menu-item" + (checked ? " checked" : ""));
    btn.type = "button";
    const mark = icon("check", "cr-menu-check");
    btn.appendChild(mark);
    btn.appendChild(el("span", null, label));
    btn.addEventListener("click", (e) => { e.stopPropagation(); onPick(); });
    return btn;
  }

  const setDensity = (rt, value) => {
    rt.density = value;
    writeStored(DENSITY_KEY, value);
    rt.menuOpen = false;
    removeDismiss(rt);
    paint(rt);
  };

  const setSection = (rt, value) => {
    rt.menuOpen = false;
    removeDismiss(rt);
    if (rt.section === value) {
      paint(rt);
      return;
    }
    rt.section = value;
    writeStored(SECTION_KEY, value);
    rt.items = [];
    rt.listError = null;
    rt.listAt = 0;
    paint(rt);
    loadList(rt, false);
  };

  function buildFilterMenu(rt) {
    const menu = el("div", "cr-popover cr-filter-menu");
    menu.addEventListener("mousedown", (e) => e.stopPropagation());
    menu.appendChild(el("div", "cr-menu-label", t("menu.view")));
    DENSITIES.forEach((value) => {
      menu.appendChild(menuItem(t("density." + value), rt.density === value, () => setDensity(rt, value)));
    });
    menu.appendChild(el("div", "cr-menu-divider"));
    menu.appendChild(el("div", "cr-menu-label", t("menu.section")));
    SECTIONS.forEach((value) => {
      menu.appendChild(menuItem(t("section." + value), rt.section === value, () => setSection(rt, value)));
    });
    return menu;
  }

  function buildAccountMenu(rt) {
    const menu = el("div", "cr-popover cr-account-menu");
    menu.addEventListener("mousedown", (e) => e.stopPropagation());
    const who = rt.account || {};
    const head = el("div", "cr-account-head");
    head.appendChild(avatar(who.avatar_url, who.login, 28));
    const texts = el("div", "cr-account-texts");
    texts.appendChild(el("div", "cr-account-login", who.login || t("account.unknown")));
    texts.appendChild(el("div", "cr-account-sub", t("account.readonly")));
    head.appendChild(texts);
    menu.appendChild(head);
    menu.appendChild(el("div", "cr-menu-divider"));
    const promptBtn = el("button", "cr-menu-item");
    promptBtn.type = "button";
    promptBtn.appendChild(icon("edit"));
    promptBtn.appendChild(el("span", null, t("action.editPrompt")));
    promptBtn.addEventListener("click", (e) => {
      e.stopPropagation();
      rt.accountOpen = false;
      removeDismiss(rt);
      openPromptDialog(rt);
    });
    menu.appendChild(promptBtn);
    menu.appendChild(el("div", "cr-menu-divider"));
    const out = el("button", "cr-menu-item");
    out.type = "button";
    out.appendChild(icon("logout"));
    out.appendChild(el("span", null, t("action.disconnect")));
    out.addEventListener("click", (e) => { e.stopPropagation(); disconnect(rt); });
    menu.appendChild(out);
    return menu;
  }

  function drawList(root, rt) {
    const header = headerBar(t("section." + rt.section), rt.items.length ? String(rt.items.length) : "");
    const menuBtn = el("button", "cr-iconbtn cr-menu-btn");
    menuBtn.type = "button";
    menuBtn.title = t("action.filter");
    menuBtn.setAttribute("aria-label", t("action.filter"));
    menuBtn.appendChild(icon("sliders"));
    menuBtn.addEventListener("click", (e) => {
      e.stopPropagation();
      rt.menuOpen = !rt.menuOpen;
      rt.accountOpen = false;
      paint(rt);
    });
    header.appendChild(menuBtn);

    const refreshBtn = el("button", "cr-iconbtn" + (rt.listLoading ? " spinning" : ""));
    refreshBtn.type = "button";
    refreshBtn.title = t("action.refresh");
    refreshBtn.setAttribute("aria-label", t("action.refresh"));
    refreshBtn.appendChild(icon("refresh"));
    refreshBtn.addEventListener("click", (e) => { e.stopPropagation(); loadList(rt, true); });
    header.appendChild(refreshBtn);

    const accountBtn = el("button", "cr-iconbtn cr-account-btn");
    accountBtn.type = "button";
    accountBtn.title = (rt.account && rt.account.login) || t("account.unknown");
    accountBtn.setAttribute("aria-label", t("account.unknown"));
    if (rt.account && rt.account.avatar_url) accountBtn.appendChild(avatar(rt.account.avatar_url, rt.account.login, 20));
    else accountBtn.appendChild(icon("user"));
    accountBtn.addEventListener("click", (e) => {
      e.stopPropagation();
      rt.accountOpen = !rt.accountOpen;
      rt.menuOpen = false;
      paint(rt);
    });
    header.appendChild(accountBtn);
    root.appendChild(header);

    if (rt.menuOpen) root.appendChild(buildFilterMenu(rt));
    if (rt.accountOpen) root.appendChild(buildAccountMenu(rt));

    const body = el("div", "cr-body cr-list");
    root.appendChild(body);
    if (rt.listLoading && !rt.items.length) {
      body.appendChild(listSkeleton(t("loading")));
      return;
    }
    if (rt.listError) {
      body.appendChild(errorState(t("list.error", { message: rt.listError }), () => loadList(rt, true)));
      return;
    }
    if (!rt.items.length) {
      body.appendChild(emptyState("prOpen", t("list.empty"), t("list.empty.hint"), true));
      return;
    }
    const list = el("div", "cr-pr-list " + rt.density);
    rt.items.forEach((item) => list.appendChild(drawRow(item, rt)));
    body.appendChild(list);
  }

  const stateKind = (item) => {
    if (item.draft && item.state !== "merged" && item.state !== "closed") return "draft";
    if (item.state === "merged") return "merged";
    if (item.state === "closed") return "closed";
    return "open";
  };

  const stateIcon = (item) => {
    const kind = stateKind(item);
    const name = { open: "prOpen", merged: "prMerged", closed: "prClosed", draft: "prDraft" }[kind];
    return icon(name, "cr-state-" + kind + " cr-state-icon");
  };

  function checksBadge(item, compact) {
    const state = item.checks_state;
    if (!state) return null;
    const span = el("span", "cr-checks cr-checks-" + state);
    span.title = t("checks.short." + state);
    span.appendChild(icon(state === "success" ? "check" : (state === "failure" ? "x" : "clock")));
    if (!compact) span.appendChild(el("span", null, t("checks.short." + state)));
    return span;
  }

  function diffStat(additions, deletions) {
    const stats = el("span", "cr-diffstat");
    stats.appendChild(el("span", "cr-add", "+" + (additions || 0)));
    stats.appendChild(el("span", "cr-del", "−" + (deletions || 0)));
    return stats;
  }

  function drawRow(item, rt) {
    const row = el("div", "cr-pr-row");
    row.setAttribute("role", "button");
    row.tabIndex = 0;
    const open = () => openDetail(rt, item);
    row.addEventListener("click", open);
    row.addEventListener("keydown", (e) => {
      if (e.key === "Enter" || e.key === " ") {
        e.preventDefault();
        open();
      }
    });

    const main = el("div", "cr-pr-main");
    main.appendChild(stateIcon(item));
    const titles = el("div", "cr-pr-titles");
    titles.appendChild(el("div", "cr-pr-title", item.title || "(untitled)"));
    main.appendChild(titles);
    row.appendChild(main);

    const side = el("div", "cr-pr-side");
    side.appendChild(rowReviewButton(item, rt));
    const stats = el("div", "cr-row-stats");
    const badge = checksBadge(item, true);
    if (badge) stats.appendChild(badge);
    stats.appendChild(diffStat(item.additions, item.deletions));
    side.appendChild(stats);
    row.appendChild(side);

    const meta = el("div", "cr-pr-meta");
    const metaParts = [];
    metaParts.push(el("span", "cr-pr-repo", (item.repo || "") + " #" + item.number));
    const who = el("span", "cr-pr-who");
    if (rt.density === "detailed") {
      who.appendChild(avatar(item.author && item.author.avatar_url, item.author && item.author.login, 16));
    }
    who.appendChild(el("span", "cr-pr-author", (item.author && item.author.login) || "ghost"));
    metaParts.push(who);
    metaParts.push(el("span", "cr-pr-time", relTime(item.updated_at || item.created_at)));
    if (rt.density === "detailed" && item.comments_count) {
      const comments = el("span", "cr-pr-comments");
      comments.appendChild(icon("comment"));
      comments.appendChild(el("span", null, String(item.comments_count)));
      metaParts.push(comments);
    }
    metaParts.forEach((node, index) => {
      if (index === 0) {
        meta.appendChild(node);
        return;
      }
      const part = el("span", "cr-pr-meta-part");
      part.appendChild(el("span", "cr-pr-dot", "·"));
      part.appendChild(node);
      meta.appendChild(part);
    });
    row.appendChild(meta);
    if (rt.density === "detailed" && (item.head_ref || item.base_ref)) {
      row.appendChild(el("div", "cr-pr-branch-line", (item.head_ref || "?") + " → " + (item.base_ref || "?")));
    }
    return row;
  }

  function rowReviewButton(item, rt) {
    const key = itemKey(item);
    const state = item.review === "running" ? "running" : (item.review ? "repeat" : "fresh");
    const label = state === "running" ? t("action.reviewing")
      : (state === "repeat" ? t("action.rereview") : t("action.review"));
    const btn = el("button", "cr-row-review " + state);
    btn.type = "button";
    btn.title = label;
    btn.appendChild(icon("review"));
    btn.appendChild(el("span", null, label));
    if (state === "running" || rt.listReviewBusy[key]) btn.disabled = true;
    btn.addEventListener("click", (e) => {
      e.stopPropagation();
      startListReview(rt, item);
    });
    btn.addEventListener("keydown", (e) => e.stopPropagation());
    return btn;
  }

  function drawDetail(root, rt) {
    const d = rt.detail;
    const header = el("div", "cr-header");
    const back = el("button", "cr-iconbtn");
    back.type = "button";
    back.title = t("action.back");
    back.setAttribute("aria-label", t("action.back"));
    back.appendChild(icon("back"));
    back.addEventListener("click", () => {
      clearReviewPoll(rt);
      rt.detail = null;
      rt.detailKey = null;
      rt.view = "list";
      paint(rt);
      loadList(rt, true);
    });
    header.appendChild(back);
    header.appendChild(el("span", "cr-header-repo", (d.repo || "") + " #" + d.number));
    header.appendChild(el("span", "cr-spacer"));
    const pr = d.pr;
    if (pr) {
      const reviewState = rt.review && rt.reviewFor === rt.detailKey ? rt.review.status : null;
      const reviewLabel = reviewState === "running" ? t("action.reviewing")
        : (reviewState ? t("action.rereview") : t("action.review"));
      const reviewBtn = el("button", "cr-head-btn cr-review-btn");
      reviewBtn.type = "button";
      reviewBtn.title = reviewLabel;
      reviewBtn.appendChild(icon("review"));
      reviewBtn.appendChild(el("span", null, reviewLabel));
      if (reviewState === "running" || rt.reviewBusy) reviewBtn.disabled = true;
      reviewBtn.addEventListener("click", () => startReview(rt));
      header.appendChild(reviewBtn);

      const approved = approvedByMe(pr, rt);
      const approveBtn = el("button", "cr-head-btn approve" + (approved ? " done" : ""));
      approveBtn.type = "button";
      approveBtn.appendChild(icon("approve"));
      if (approved) {
        approveBtn.disabled = true;
        approveBtn.appendChild(el("span", null, t("action.approved")));
      } else if (rt.approveChecking) {
        approveBtn.disabled = true;
        approveBtn.appendChild(el("span", null, t("action.approving")));
      } else {
        const allowed = canApprove(pr, rt) && !rt.approving;
        approveBtn.disabled = !allowed;
        if (!allowed) approveBtn.setAttribute("data-tooltip", t("detail.approve.unavailable"));
        approveBtn.appendChild(el("span", null, t("action.approve")));
        approveBtn.addEventListener("click", () => openApproveDialog(rt));
      }
      header.appendChild(approveBtn);

      const merged = pr.merged === true || pr.state === "merged";
      const mergeBtn = el("button", "cr-head-btn merge" + (merged ? " done" : ""));
      mergeBtn.type = "button";
      mergeBtn.appendChild(icon("merge"));
      if (merged) {
        mergeBtn.disabled = true;
        mergeBtn.appendChild(el("span", null, t("action.merged")));
      } else if (rt.merging) {
        mergeBtn.disabled = true;
        mergeBtn.appendChild(el("span", null, t("action.merging")));
      } else {
        const mergeAllowed = canMerge(pr) && !rt.merging;
        mergeBtn.disabled = !mergeAllowed;
        if (!mergeAllowed) {
          mergeBtn.setAttribute("data-tooltip", pr.mergeable === "conflicting" ?
            t("detail.merge.conflict") : t("detail.merge.unavailable"));
        }
        mergeBtn.appendChild(el("span", null, t("action.merge")));
        mergeBtn.addEventListener("click", () => openMergeDialog(rt));
      }
      header.appendChild(mergeBtn);

      const promptBtn = el("button", "cr-iconbtn cr-prompt-btn");
      promptBtn.type = "button";
      promptBtn.title = t("action.editPrompt");
      promptBtn.setAttribute("aria-label", t("action.editPrompt"));
      promptBtn.appendChild(icon("edit"));
      promptBtn.addEventListener("click", () => openPromptDialog(rt));
      header.appendChild(promptBtn);
    }
    if (pr && pr.url) {
      const ext = el("a", "cr-iconbtn");
      ext.href = pr.url;
      ext.target = "_blank";
      ext.rel = "noopener noreferrer";
      ext.title = t("action.openGithub");
      ext.setAttribute("aria-label", t("action.openGithub"));
      ext.appendChild(icon("external"));
      header.appendChild(ext);
    }
    root.appendChild(header);

    const tabs = el("div", "cr-tabs");
    const summaryTab = el("button", "cr-tab" + (rt.detailTab === "summary" ? " active" : ""));
    summaryTab.type = "button";
    summaryTab.textContent = t("detail.tab.summary");
    summaryTab.addEventListener("click", () => {
      if (rt.detailTab === "summary") return;
      rt.detailTab = "summary";
      paint(rt);
    });
    tabs.appendChild(summaryTab);

    const filesTab = el("button", "cr-tab" + (rt.detailTab === "files" ? " active" : ""));
    filesTab.type = "button";
    filesTab.appendChild(el("span", null, t("detail.tab.files")));
    if (pr) filesTab.appendChild(diffStat(pr.additions, pr.deletions));
    filesTab.addEventListener("click", () => {
      rt.detailTab = "files";
      paint(rt);
      if (!rt.filesFor || rt.filesFor !== rt.detailKey) loadFiles(rt);
    });
    tabs.appendChild(filesTab);
    root.appendChild(tabs);

    const body = el("div", "cr-body cr-detail");
    root.appendChild(body);

    if (!pr) {
      if (d.loading) {
        body.appendChild(detailSkeleton(t("detail.loading")));
      } else {
        body.appendChild(errorState(t("detail.error", { message: d.error || "" }), () => {
          d.error = null;
          d.loading = true;
          paint(rt);
          loadDetail(rt, rt.detailKey);
        }));
      }
      return;
    }

    root.appendChild(commentBar(rt));

    if (rt.detailTab === "files") drawFilesTab(body, rt, pr);
    else drawSummaryTab(body, rt, pr, d);
  }

  function checksSummaryIcon(checks) {
    if (!checks || !checks.total) return icon("minus", "cr-checks-none");
    if (checks.failed > 0) return icon("x", "cr-checks-failure");
    if (checks.pending > 0) return icon("clock", "cr-checks-pending");
    return icon("check", "cr-checks-success");
  }

  function checkStateIcon(state) {
    if (state === "failure") return icon("x", "cr-checks-failure");
    if (state === "pending") return icon("clock", "cr-checks-pending");
    if (state === "success") return icon("check", "cr-checks-success");
    return icon("minus", "cr-checks-none");
  }

  function checksSummaryText(checks) {
    if (!checks || !checks.total) return t("checks.none");
    if (checks.failed > 0) return t("checks.failed", { n: checks.failed });
    if (checks.pending > 0) return t("checks.pending", { n: checks.pending });
    return t("checks.passed", { n: checks.total });
  }

  function checksRow(pr, rt) {
    const checks = pr.checks || {};
    const wrap = el("div", "cr-checks-wrap");
    const row = el("div", "cr-card-row cr-checks-row");
    row.appendChild(checksSummaryIcon(checks));
    row.appendChild(el("span", "cr-card-label", checksSummaryText(checks)));
    if (checks.total) {
      row.appendChild(icon(rt.checksOpen ? "chevronDown" : "chevronRight"));
      row.addEventListener("click", () => {
        rt.checksOpen = !rt.checksOpen;
        paint(rt);
      });
    }
    wrap.appendChild(row);
    if (checks.total && rt.checksOpen) {
      const list = el("div", "cr-check-list");
      (checks.items || []).forEach((item) => {
        const line = el("div", "cr-check-item");
        line.appendChild(checkStateIcon(item.state));
        if (item.url) {
          const link = el("a", "cr-check-name");
          link.href = item.url;
          link.target = "_blank";
          link.rel = "noopener noreferrer";
          link.textContent = item.name || "";
          line.appendChild(link);
        } else {
          line.appendChild(el("span", "cr-check-name", item.name || ""));
        }
        list.appendChild(line);
      });
      wrap.appendChild(list);
    }
    return wrap;
  }

  function drawSummaryTab(body, rt, pr, d) {
    const top = el("div");
    const stateRow = el("div", "cr-detail-state");
    const kind = stateKind(pr);
    const pill = el("span", "cr-state-pill " + kind);
    pill.appendChild(stateIcon({ state: pr.state, draft: pr.draft }));
    pill.appendChild(el("span", null, t("state." + kind)));
    stateRow.appendChild(pill);
    stateRow.appendChild(el("span", "cr-detail-repo", (pr.repo || "") + " #" + pr.number));
    top.appendChild(stateRow);
    top.appendChild(el("h1", "cr-detail-title", pr.title || "(untitled)"));

    const meta = el("div", "cr-detail-meta");
    meta.appendChild(avatar(pr.author && pr.author.avatar_url, pr.author && pr.author.login, 20));
    meta.appendChild(el("span", "cr-detail-opened", t("detail.opened", {
      login: (pr.author && pr.author.login) || "ghost",
      time: relTime(pr.created_at)
    })));
    const branch = el("span", "cr-branch");
    branch.appendChild(el("code", "cr-branch-ref", pr.head_ref || "?"));
    branch.appendChild(icon("arrowRight"));
    branch.appendChild(el("code", "cr-branch-ref", pr.base_ref || "?"));
    meta.appendChild(branch);
    top.appendChild(meta);
    body.appendChild(top);

    const aiCard = reviewCard(rt);
    if (aiCard) body.appendChild(aiCard);

    const card = el("div", "cr-card");
    const reviewers = pr.review_requests || [];
    if (reviewers.length) {
      const row = el("div", "cr-card-row");
      row.appendChild(el("span", "cr-card-label", t("detail.reviewers")));
      const chips = el("span", "cr-reviewer-chips");
      reviewers.forEach((who) => {
        const chip = el("span", "cr-chip");
        if (who.type === "team") {
          chip.appendChild(icon("team"));
          chip.appendChild(el("span", null, t("detail.team", { name: who.name || who.slug || "" })));
        } else {
          chip.appendChild(avatar(who.avatar_url, who.login, 16));
          chip.appendChild(el("span", null, who.login || "ghost"));
        }
        chips.appendChild(chip);
      });
      row.appendChild(chips);
      card.appendChild(row);
    }
    card.appendChild(checksRow(pr, rt));
    body.appendChild(card);

    const bodyCard = el("div", "cr-card cr-markdown");
    const raw = String(pr.body || "").trim();
    if (raw) bodyCard.appendChild(markdownNode(raw));
    else bodyCard.appendChild(el("div", "cr-muted", t("detail.body.empty")));
    body.appendChild(bodyCard);

    body.appendChild(el("div", "cr-section-title", t("detail.activity")));
    const events = buildActivity(pr, d.commits || []);
    if (!events.length) {
      body.appendChild(el("div", "cr-muted", t("detail.activity.empty")));
    } else {
      const timeline = el("div", "cr-timeline");
      events.slice(0, MAX_ACTIVITY).forEach((ev) => timeline.appendChild(drawEvent(ev)));
      body.appendChild(timeline);
    }
  }

  const reviewFailText = (code) => {
    const raw = String(code || "").trim();
    if (raw === "timeout") return t("review.fail.timeout");
    if (raw === "empty") return t("review.fail.empty");
    if (raw === "session_ended") return t("review.fail.ended");
    return raw;
  };

  function reviewCard(rt) {
    const r = rt.review && rt.reviewFor === rt.detailKey ? rt.review : null;
    if (!r) return null;
    const status = r.status || "running";
    const card = el("div", "cr-card cr-ai-card");

    const head = el("div", "cr-ai-head");
    head.appendChild(icon("review", "cr-ai-icon"));
    head.appendChild(el("span", "cr-ai-title", t("review.title")));
    const statusText = status === "running" ? t("review.running")
      : (status === "done" ? t("review.doneAt", { time: relTime(r.finished_at) }) : t("review.failedAt"));
    const statusNode = el("span", "cr-ai-status " + status);
    if (status === "running") statusNode.appendChild(icon("spinner", "cr-ai-spinner"));
    statusNode.appendChild(document.createTextNode(statusText));
    head.appendChild(statusNode);
    head.appendChild(el("span", "cr-spacer"));
    if (r.session_id) {
      const link = el("button", "cr-ai-link");
      link.type = "button";
      link.textContent = t("review.viewSession");
      link.addEventListener("click", () => openSession(r.session_id));
      head.appendChild(link);
    }
    card.appendChild(head);

    if (status === "running") {
      card.appendChild(el("div", "cr-muted cr-ai-note", t("review.runningHint")));
      return card;
    }

    if (status === "done") {
      const body = el("div", "cr-ai-body");
      const summary = String(r.summary || "").trim();
      if (summary) body.appendChild(markdownNode(summary));
      else body.appendChild(el("div", "cr-muted", t("review.emptySummary")));
      card.appendChild(body);
      return card;
    }

    const reason = reviewFailText(r.error);
    card.appendChild(el("div", "cr-muted cr-ai-note", reason || t("review.failedHint")));
    const retry = el("button", "cr-ai-link cr-ai-retry");
    retry.type = "button";
    retry.textContent = t("review.retry");
    retry.addEventListener("click", () => startReview(rt));
    card.appendChild(retry);
    return card;
  }

  function buildActivity(pr, commits) {
    const events = [];
    if (pr.created_at) events.push({ kind: "opened", at: pr.created_at, actor: pr.author || {} });
    (commits || []).forEach((c) => {
      if (c.at) events.push({ kind: "commit", at: c.at, actor: c.author || {}, sha: c.sha || "", message: c.message || "" });
    });
    (pr.reviews || []).forEach((review) => {
      if (!review.submitted_at) return;
      const state = String(review.state || "").toLowerCase();
      if (state === "pending") return;
      events.push({ kind: "review", at: review.submitted_at, actor: review.author || {}, state: state, body: review.body || "" });
    });
    (pr.comments || []).forEach((comment) => {
      if (comment.created_at) events.push({ kind: "comment", at: comment.created_at, actor: comment.author || {}, body: comment.body || "" });
    });
    events.sort((a, b) => new Date(b.at).getTime() - new Date(a.at).getTime());
    return events;
  }

  const eventIcon = (kind) => {
    if (kind === "commit") return "commit";
    if (kind === "review") return "review";
    if (kind === "comment") return "comment";
    return "prOpen";
  };

  function reviewStateLabel(state) {
    const key = "review." + state;
    const label = t(key);
    return label === key ? t("review.reviewed") : label;
  }

  function eventText(ev) {
    if (ev.kind === "opened") return t("activity.opened");
    if (ev.kind === "commit") {
      if (ev.message) return t("activity.commitMessage", { sha: ev.sha, message: ev.message });
      return t("activity.commit", { sha: ev.sha });
    }
    if (ev.kind === "review") return t("activity.review", { state: reviewStateLabel(ev.state) });
    if (ev.kind === "comment") return t("activity.comment");
    return "";
  }

  function drawEvent(ev) {
    const row = el("div", "cr-event cr-event-" + ev.kind);
    const dot = el("div", "cr-event-dot");
    dot.appendChild(icon(eventIcon(ev.kind)));
    row.appendChild(dot);
    const main = el("div", "cr-event-main");
    const head = el("div", "cr-event-head");
    head.appendChild(el("span", "cr-event-actor", (ev.actor && ev.actor.login) || "ghost"));
    head.appendChild(el("span", "cr-event-text", eventText(ev)));
    head.appendChild(el("span", "cr-event-time", relTime(ev.at)));
    main.appendChild(head);
    if ((ev.kind === "review" || ev.kind === "comment") && String(ev.body || "").trim()) {
      main.appendChild(markdownNode(ev.body));
    }
    row.appendChild(main);
    return row;
  }

  // ── Files tab ────────────────────────────────────────────────────────────

  function filesSummary(rt, adds, dels) {
    const row = el("div", "cr-files-summary");
    row.appendChild(el("span", null, t("files.summary", { n: rt.files.length, add: adds, del: dels })));
    row.appendChild(el("span", "cr-spacer"));
    const expandAll = el("button", "cr-linkbtn", t("files.expandAll"));
    expandAll.type = "button";
    expandAll.addEventListener("click", () => setAllFilesOpen(rt, true));
    row.appendChild(expandAll);
    const collapseAll = el("button", "cr-linkbtn", t("files.collapseAll"));
    collapseAll.type = "button";
    collapseAll.addEventListener("click", () => setAllFilesOpen(rt, false));
    row.appendChild(collapseAll);
    return row;
  }

  function setAllFilesOpen(rt, open) {
    rt.expandedFiles = {};
    if (open) rt.files.forEach((file) => { if (file.filename) rt.expandedFiles[file.filename] = true; });
    paint(rt);
  }

  function drawFilesTab(body, rt, pr) {
    if (rt.filesLoading) {
      body.appendChild(filesSkeleton(t("files.loading")));
      return;
    }
    if (rt.filesError) {
      body.appendChild(errorState(t("files.error", { message: rt.filesError }), () => loadFiles(rt)));
      return;
    }
    if (!rt.files.length) {
      body.appendChild(emptyState("file", t("files.empty")));
      return;
    }
    let adds = 0;
    let dels = 0;
    rt.files.forEach((file) => {
      adds += Number(file.additions) || 0;
      dels += Number(file.deletions) || 0;
    });
    body.appendChild(filesSummary(rt, adds, dels));
    const list = el("div", "cr-file-list");
    rt.files.forEach((file) => list.appendChild(drawFileCard(file, rt)));
    body.appendChild(list);
  }

  const FILE_STATUS = {
    added: { letter: "A", className: "added" },
    removed: { letter: "D", className: "removed" },
    modified: { letter: "M", className: "modified" },
    renamed: { letter: "R", className: "renamed" },
    copied: { letter: "C", className: "renamed" }
  };

  function drawFileCard(file, rt) {
    const key = file.filename || "";
    const open = !!rt.expandedFiles[key];
    const card = el("div", "cr-file" + (open ? " open" : ""));
    const head = el("button", "cr-file-head");
    head.type = "button";
    head.appendChild(icon(open ? "chevronDown" : "chevronRight"));
    const info = FILE_STATUS[file.status] || { letter: "M", className: "modified" };
    head.appendChild(el("span", "cr-file-status " + info.className, info.letter));
    const name = file.previous_filename ? (file.previous_filename + " → " + key) : key;
    head.appendChild(el("span", "cr-file-name", name));
    head.appendChild(diffStat(file.additions, file.deletions));
    head.addEventListener("click", () => {
      rt.expandedFiles[key] = !open;
      paint(rt);
    });
    card.appendChild(head);
    if (open) {
      if (file.binary || !file.patch) {
        card.appendChild(el("div", "cr-file-nodiff", t("files.nodiff")));
      } else {
        card.appendChild(renderPatch(file.patch));
      }
    }
    return card;
  }

  function renderPatch(patch) {
    const wrap = el("div", "cr-diff");
    const table = el("table", "cr-diff-table");
    const tbody = document.createElement("tbody");
    const lines = String(patch).split("\n");
    let oldNo = 0;
    let newNo = 0;
    let count = 0;
    let truncated = false;
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      if (line === "" && i === lines.length - 1) continue;
      if (line.indexOf("@@") === 0) {
        const m = /^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/.exec(line);
        if (m) {
          oldNo = parseInt(m[1], 10);
          newNo = parseInt(m[2], 10);
        }
        const hunkRow = document.createElement("tr");
        hunkRow.className = "cr-diff-hunk";
        const hunkCell = document.createElement("td");
        hunkCell.colSpan = 3;
        hunkCell.textContent = line;
        hunkRow.appendChild(hunkCell);
        tbody.appendChild(hunkRow);
        continue;
      }
      if (line.indexOf("\\") === 0) continue;
      if (count >= MAX_DIFF_LINES) {
        truncated = true;
        break;
      }
      let type = "ctx";
      if (line.charAt(0) === "+") type = "add";
      else if (line.charAt(0) === "-") type = "del";
      const content = line.slice(1);
      count++;
      const tr = document.createElement("tr");
      tr.className = "cr-diff-" + type;
      const oldCell = document.createElement("td");
      oldCell.className = "cr-diff-no";
      const newCell = document.createElement("td");
      newCell.className = "cr-diff-no";
      const textCell = document.createElement("td");
      textCell.className = "cr-diff-text";
      if (type === "add") {
        newCell.textContent = String(newNo++);
      } else if (type === "del") {
        oldCell.textContent = String(oldNo++);
      } else {
        oldCell.textContent = String(oldNo++);
        newCell.textContent = String(newNo++);
      }
      textCell.textContent = content;
      tr.appendChild(oldCell);
      tr.appendChild(newCell);
      tr.appendChild(textCell);
      tbody.appendChild(tr);
    }
    table.appendChild(tbody);
    wrap.appendChild(table);
    if (truncated) wrap.appendChild(el("div", "cr-diff-truncated", t("files.truncated")));
    return wrap;
  }

  function render(container, ctx, runtime) {
    if (!container || !runtime) return;
    styles();
    const rt = runtime;
    rt.el = { container: container };
    requestWidth(rt);
    if (!rt.booted) {
      boot(rt);
    } else if (rt.connected && rt.view === "list" && !rt.detail && !rt.listLoading &&
               rt.listAt && Date.now() - rt.listAt > REFRESH_AFTER_MS) {
      loadList(rt, false);
    }
    draw(container, rt);
  }

  const recheckOpenPanels = () => {
    runtimes.forEach((rt) => recheckWriteAccess(rt));
  };
  window.addEventListener("focus", recheckOpenPanels);
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "visible") recheckOpenPanels();
  });

  document.addEventListener("langchange", () => {
    runtimes.forEach((rt) => {
      if (!rt.disposed && rt.el && rt.el.container) paint(rt);
    });
  });

  Clacky.ext.ui.mount(SLOT, { create: create, render: render }, {
    order: 35,
    tab: {
      id: TAB_ID,
      label: () => t("tab"),
      icon: '<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="6" cy="6" r="3"/><circle cx="6" cy="18" r="3"/><circle cx="18" cy="18" r="3"/><path d="M6 9v6"/><path d="M18 15V9a3 3 0 0 0-3-3h-3"/></svg>'
    }
  });
})();
