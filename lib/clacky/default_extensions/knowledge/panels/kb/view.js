// Knowledge Base - full-page workspace mounted from the sidebar (end of the
// More group). Opens at #ext/knowledge:
//   • root folders on the left (a book, a project…); the right side shows
//     the selected root with sub-folders of any depth and a breadcrumb
//   • "Add data source" → upload one file into the current folder (converted,
//     previewed in the host editor, saved on Import) / import a folder via
//     the browser's folder picker, keeping its sub-folder structure
//   • rename / move documents, create / rename / delete folders
//   • click a document → host Markdown editor (edit + live preview)
//   • "Recall test" → modal running the same BM25 index the agent uses
// Backend: /api/ext/knowledge/ (api/handler.rb).

(function () {
  const WS_ID = "knowledge";

  const KB_I18N = {
    en: {
      "nav.entry": "Knowledge Base",
      "ws.title": "Knowledge Base",
      "ws.sub": "Documents the Knowledge Base agent consults before answering",
      "btn.add": "Add data source",
      "btn.recall": "Recall test",
      "btn.settings": "Settings",
      "set.title": "Settings",
      "set.allTools": "Allow every tool",
      "set.allTools.desc": "When off, the agent can only search and read these documents — no terminal, files, web, memory or skills. Turn it off for guest-facing agents, e.g. over WeChat or Feishu.",
      "set.followUp": "Suggest follow-up questions",
      "set.followUp.desc": "When on, the agent adds 2-3 suggested follow-up questions below each answer from the knowledge base.",
      "set.followUp.unavailable": "Install and enable the Work Suggestions extension first — it generates the follow-up questions.",
      "set.followUp.goExt": "Open Extensions",
      "set.save": "Save",
      "set.saved": "Saved. New sessions will use this setting.",
      "add.files": "Upload files",
      "add.files.desc": "Markdown, TXT, PDF, Word",
      "add.folder": "Import folder",
      "add.folder.desc": "Import every supported file in a folder",
      "add.rec": "Record audio",
      "add.rec.desc": "Speak — captions appear, then save the text",
      "rec.title": "Record audio",
      "rec.starting": "Opening the microphone…",
      "rec.listening": "Listening… just speak",
      "rec.stop": "Stop recording",
      "rec.wait": "Finishing the last sentences…",
      "rec.empty": "Captions appear here as you speak.",
      "rec.hint": "Speak normally; each sentence shows up once it is recognised. Press stop when you are done.",
      "rec.nothing": "No speech was recognised, so nothing was imported.",
      "rec.sec": "The microphone only works on an https:// page or on localhost. Open this page over https:// and try again.",
      "rec.unsupported": "This browser cannot record audio. Try Chrome or Edge.",
      "rec.denied": "Microphone access was blocked. Allow it for this site in the browser settings, then try again.",
      "rec.noDevice": "No microphone found.",
      "rec.sttMissing": "No speech-to-text model is configured, so the recording cannot be transcribed. Add one in Settings › Models.",
      "rec.segFailed": "This sentence could not be transcribed",
      "rec.confirmTitle": "Save recording",
      "rec.defaultTitle": "Recording {{time}}",
      "rec.source": "Recording",
      "rec.fieldTitle": "Title",
      "rec.fieldFolder": "Save to",
      "rec.fieldBody": "Text",
      "rec.summarize": "Tidy up with AI",
      "rec.summarizing": "Tidying up…",
      "rec.summarized": "Rewritten by AI — check it before saving",
      "rec.restore": "Back to transcript",
      "rec.tooLong": "Too long to tidy up in one go (max {{n}} characters). You can still save it as it is.",
      "rec.llmMissing": "No chat model is configured.",
      "rec.sumFailed": "Could not tidy up: {{msg}}",
      "rec.save": "Save to knowledge base",
      "off": "The knowledge base is switched off, so the agent is not using these documents right now.",
      "close": "Close",
      "filter.all": "All",
      "filter.placeholderAll": "Search all documents",
      "filter.clear": "Clear search",
      "search.scope": "All documents",
      "search.results": "{{n}} results",
      "search.mode.label": "Search scope",
      "search.mode.title": "Title",
      "search.mode.full": "Full text",
      "search.mode.titleTip": "Search titles, file names and folders",
      "search.mode.fullTip": "Search inside document text",
      "search.searching": "Searching…",
      "sort.tip": "Sort by",
      "sort.name": "Default",
      "sort.time": "Last updated",
      "roots.title": "Knowledge bases",
      "root.new": "New knowledge base",
      "unfiled": "Unfiled",
      "add.needRoot": "Create or open a knowledge base first",
      "empty.title": "No documents yet",
      "empty.desc": "Create a knowledge base first — one per book or project — then upload files or import a folder into it. PDF and Word are converted to text automatically.",
      "empty.filter": "No documents match.",
      "empty.folder": "Nothing here yet. Upload files, import a folder or create a folder.",
      "docs": "{{n}} docs",
      "chars": "{{n}} chars",
      "delete": "Delete",
      "deleted": "Moved to trash",
      "confirm.delete": "Delete “{{title}}”? The file is moved to the trash and can be restored.",
      "saved": "Saved",
      "rename": "Rename",
      "title": "Title",
      "save": "Save",
      "cancel": "Cancel",
      "create": "Create",
      "move": "Move to…",
      "move.tip": "Move to another folder",
      "move.title": "Move “{{title}}” to",
      "move.here": "Move here",
      "move.current": "Current",
      "moved": "Moved to {{where}}",
      "folder.new": "New folder",
      "folder.name": "Folder name",
      "confirm.deleteFolder": "Delete the folder “{{name}}” and the {{n}} document(s) in it? Everything is moved to the trash and can be restored.",
      "confirm.deleteEmptyFolder": "Delete the empty folder “{{name}}”?",
      "busy.preview": "Converting…",
      "preview.title": "Preview: {{title}}",
      "preview.import": "Import",
      "preview.parsed": "Text recognised from PDF / Word may contain mistakes — check and fix it, then import.",
      "preview.reflowed": "Paragraph breaks were restored automatically — the text itself is unchanged.",
      "preview.ai": "Refine layout with AI",
      "preview.aiBusy": "Restoring paragraphs…",
      "preview.aiDone": "Layout refined in {{n}} part(s) — the text itself is unchanged.",
      "preview.aiKept": "AI found nothing to improve; the rule-based layout was kept.",
      "preview.aiFailed": "AI did not respond this time; the rule-based layout was kept. You can try again later.",
      "preview.aiRejected": "AI tried to change the wording, so its output was discarded. The rule-based layout was kept.",
      "preview.hint": "Check the content, then import.",
      "preview.where": "It will be saved in “{{where}}”.",
      "busy.folder": "Importing {{i}}/{{n}}…",
      "done": "Imported {{n}} document(s).",
      "done.parsed": "PDF / Word text is recognised automatically and may contain mistakes — open a document to check it. Paragraph breaks were restored automatically.",
      "failed.title": "{{n}} file(s) could not be imported",
      "failed.ok": "OK",
      "folder.title": "Import folder",
      "folder.hint": "{{n}} file(s) found. They will be imported into “{{where}}” with their folder structure; untick any you don't want.",
      "folder.skipped": "{{n}} other file(s) skipped (unsupported or hidden).",
      "folder.start": "Import {{n}}",
      "recall.title": "Recall test",
      "recall.ph": "Type a question the way a user would ask it…",
      "recall.btn": "Search",
      "recall.empty": "Enter a question to start testing",
      "recall.empty.sub": "Results show the matching passages and their scores",
      "recall.none": "Nothing matched. Try other wording, or add a document that covers it.",
      "recall.hint": "The top {{k}} results are given to the AI when it answers.",
      "recall.injected": "Used",
      "recall.score": "Score",
      "recall.score.tip": "Relevance {{score}}\nHigher means a closer match. Ranking only, not a percentage.",
      "recall.open": "View document",
      "recall.history": "Recent searches",
      "recall.history.clear": "Clear",
      "recall.tab.search": "Single search",
      "recall.tab.cases": "Full test",
      "recall.cases": "Test questions",
      "recall.cases.add": "Add a test question",
      "recall.cases.count": "{{n}} questions",
      "recall.cases.search.ph": "Search questions",
      "recall.cases.found": "{{n}} of {{total}}",
      "recall.cases.noMatch": "No question matches that.",
      "recall.cases.empty": "No test questions yet",
      "recall.cases.empty.sub": "Save the questions people ask most; click one to test it again.",
      "recall.cases.del": "Delete",
      "recall.cases.added": "Test question added",
      "recall.cases.deleted": "Test question deleted",
      "recall.cases.confirmDel": "Delete this test question?",
      "recall.cases.run": "Run all",
      "recall.cases.running": "Running…",
      "recall.cases.manage": "View test questions",
      "recall.cases.edit": "Edit",
      "recall.cases.dupe": "That question is already in the list",
      "recall.cases.full": "Too many test questions (max {{n}})",
      "recall.edit.title": "Test question",
      "recall.edit.new": "New test question",
      "recall.edit.intro": "Ask it the way a real user would. The test checks whether the document holding the answer can be found.",
      "recall.edit.q": "Question",
      "recall.edit.q.ph": "e.g. How many rooms are in the building?",
      "recall.edit.expect": "Which document has the answer?",
      "recall.edit.expect.hint": "Optional. Once one is picked, the test checks that this document is found.",
      "recall.edit.expect.none": "Nothing picked — the test only checks that some document is found, not whether the answer is right.",
      "recall.edit.expect.search": "Search documents",
      "recall.edit.more": "More grading rules",
      "recall.edit.must": "Answer must state",
      "recall.edit.must.ph": "One per line, e.g. 208 rooms",
      "recall.edit.must.hint": "Points the answer must state; wording may differ, and missing any one counts as wrong.",
      "recall.edit.forbid": "Answer must not state as fact",
      "recall.edit.forbid.ph": "One per line, e.g. 中央参议员",
      "recall.edit.forbid.hint": "Stating any of these as fact counts as wrong; mentioning one to deny or clarify it is fine.",
      "recall.edit.save": "Save",
      "recall.report.title": "Test report",
      "recall.report.at": "Ran at {{t}} · top {{k}} results per question",
      "recall.report.pass": "Passed",
      "recall.report.miss": "Missed",
      "recall.report.unchecked": "No source",
      "recall.report.recalled": "Recalled",
      "recall.report.recall": "Recall",
      "recall.report.grade": "Graded",
      "recall.report.answer": "Answered",
      "recall.report.nohit": "No results",
      "recall.report.missing": "Missing: {{list}}",
      "recall.report.none": "Every graded question passed.",
      "recall.report.unchecked.tip": "{{n}} questions have no document set, so they only check that something is recalled — not whether the answer is right. Open them in “View test questions” and pick the document each should come from.",
      "recall.report.back": "Back",
      "recall.report.rerun": "Run again",
      "recall.answer.check": "Check answers",
      "recall.answer.running": "Checking {{done}}/{{total}}",
      "recall.answer.hint": "Asks the model the questions and compares the replies with the rules above.",
      "recall.answer.correct": "Answered right",
      "recall.answer.wrong": "Answered wrong",
      "recall.answer.error": "Check failed",
      "recall.answer.errorHint": "The model returned nothing this time. Run the check again — it usually lands on the second try.",
      "recall.answer.unchecked": "No rules",
      "recall.answer.summary": "Answer check: {{ok}} right, {{bad}} wrong",
      "recall.answer.none": "Every checked answer was right.",
      "recall.answer.reply": "The model's reply",
      "recall.answer.missing": "Missing: {{list}}",
      "recall.answer.violated": "Stated as fact: {{list}}",
      "recall.answer.filter": "Show only the ones {{list}}",
      "recall.answer.filtered": "Showing {{n}} {{list}}",
      "recall.answer.showAll": "Show all",
      "recall.run.ready": "Ready to run the full test",
      "recall.run.ready.sub": "{{n}} questions, each checked against the document that should hold the answer. The report appears here.",
      "stats.entry": "Statistics",
      "stats.title": "Usage",
      "stats.sub": "What people ask the knowledge base, and what it fails to answer",
      "stats.range.today": "Today",
      "stats.range.week": "Last 7 days",
      "stats.range.month": "Last 30 days",
      "stats.range.all": "All time",
      "stats.allSessions": "All conversations",
      "stats.allThemes": "All topics",
      "stats.unmatched": "No match",
      "stats.kpi.total": "Questions",
      "stats.kpi.sessions": "Active conversations",
      "stats.kpi.total.sub": "Asked in chats and on the web",
      "stats.kpi.sessions.sub": "One per conversation",
      "stats.kpi.hit": "Answered",
      "stats.kpi.hit.sub": "{{n}} of {{total}} found a document",
      "stats.kpi.gaps": "Needs an answer",
      "stats.kpi.gaps.sub": "Nothing in the base to cite",
      "stats.trend": "Questions per {{unit}}",
      "stats.unit.day": "day",
      "stats.unit.week": "week",
      "stats.unit.month": "month",
      "stats.themes": "Topics",
      "stats.themes.sub": "Top folder of the documents that matched",
      "stats.top": "Most asked",
      "stats.gaps": "Needs an answer",
      "stats.gaps.sub": "Questions the base could not answer — add a document that covers them",
      "stats.hours": "When people ask",
      "stats.peak": "Peak {{h}}:00",
      "stats.sessions": "Conversations",
      "stats.col.question": "Question",
      "stats.col.topic": "Topic",
      "stats.col.times": "Times",
      "stats.col.last": "Last asked",
      "stats.col.session": "Conversation",
      "stats.col.days": "Days",
      "stats.empty": "No questions in this range",
      "stats.empty.sub": "Every question asked on the web or in a chat shows up here.",
      "stats.gaps.empty": "Nothing missing — every question found a document.",
      "stats.src.web": "Web",
      "stats.pf.feishu": "Feishu",
      "stats.pf.wecom": "WeCom",
      "stats.pf.weixin": "WeChat",
      "stats.pf.dingtalk": "DingTalk",
      "stats.pf.qq": "QQ",
      "loadFailed": "Failed to load: {{msg}}",
    },
    zh: {
      "nav.entry": "知识库",
      "ws.title": "知识库",
      "ws.sub": "知识库 Agent 回答前会先查阅这里的资料",
      "btn.add": "添加数据源",
      "btn.recall": "召回测试",
      "btn.settings": "设置",
      "set.title": "设置",
      "set.allTools": "允许使用全部工具",
      "set.allTools.desc": "关闭后，该 Agent 只能检索和阅读这里的资料，不能读写文件、执行终端命令、联网，也不读记忆、不使用技能。适合给访客使用，例如接入微信、飞书。",
      "set.followUp": "推荐后续问题",
      "set.followUp.desc": "开启后，每次基于知识库回答都会附带 2-3 个推荐后续问题。",
      "set.followUp.unavailable": "需先在扩展管理中安装并启用「工作建议」扩展，后续问题由它生成。",
      "set.followUp.goExt": "去扩展管理",
      "set.save": "保存",
      "set.saved": "已保存，新会话生效。",
      "add.files": "上传文件",
      "add.files.desc": "支持 Markdown、TXT、PDF、Word",
      "add.folder": "导入文件夹",
      "add.folder.desc": "导入文件夹内所有支持的文件",
      "add.rec": "录音导入",
      "add.rec.desc": "边说话边出字幕，再整理入库",
      "rec.title": "录音导入",
      "rec.starting": "正在打开麦克风…",
      "rec.listening": "正在听…请说话",
      "rec.stop": "停止录音",
      "rec.wait": "正在处理最后几句话…",
      "rec.empty": "字幕会随着你说话显示在这里。",
      "rec.hint": "正常说话即可，每句话识别完会显示在这里。说完点「停止录音」。",
      "rec.nothing": "没有识别到语音，未导入任何内容。",
      "rec.sec": "浏览器只允许在 https:// 或本机 localhost 页面使用麦克风。请改用 https:// 地址打开本页后重试。",
      "rec.unsupported": "当前浏览器无法录音，请使用 Chrome 或 Edge。",
      "rec.denied": "麦克风权限被拒绝。请在浏览器设置里允许本站使用麦克风后重试。",
      "rec.noDevice": "没有找到麦克风。",
      "rec.sttMissing": "还没有配置语音识别（STT）模型，无法转写录音。请到 设置 › 模型 里添加。",
      "rec.segFailed": "这一句没能识别出来",
      "rec.confirmTitle": "录音入库",
      "rec.defaultTitle": "录音 {{time}}",
      "rec.source": "录音",
      "rec.fieldTitle": "标题",
      "rec.fieldFolder": "保存到",
      "rec.fieldBody": "文字内容",
      "rec.summarize": "总结文字",
      "rec.summarizing": "正在整理…",
      "rec.summarized": "已由 AI 整理，入库前请核对",
      "rec.restore": "恢复原话",
      "rec.tooLong": "文字太长，无法一次整理（上限 {{n}} 字），仍可直接保存原话。",
      "rec.llmMissing": "还没有配置对话模型。",
      "rec.sumFailed": "整理失败：{{msg}}",
      "rec.save": "确认并入库",
      "off": "知识库目前处于关闭状态，AI 回答时不会参考这些资料。",
      "close": "关闭",
      "filter.all": "全部",
      "filter.placeholderAll": "搜索全部资料",
      "filter.clear": "清空搜索",
      "search.scope": "全部资料",
      "search.results": "{{n}} 条结果",
      "search.mode.label": "搜索范围",
      "search.mode.title": "标题",
      "search.mode.full": "全文",
      "search.mode.titleTip": "搜索标题、文件名和目录",
      "search.mode.fullTip": "搜索文档正文内容",
      "search.searching": "搜索中…",
      "sort.tip": "排序方式",
      "sort.name": "默认",
      "sort.time": "更新时间",
      "roots.title": "知识库",
      "root.new": "新建知识库",
      "unfiled": "未归档",
      "add.needRoot": "请先新建或选择一个知识库",
      "empty.title": "还没有资料",
      "empty.desc": "先新建一个知识库（如一本书、一个项目），再往里上传文件或导入文件夹。PDF 和 Word 会自动转成文字。",
      "empty.filter": "没有符合条件的资料。",
      "empty.folder": "这里还没有内容，可以上传文件、导入文件夹或新建目录。",
      "docs": "{{n}} 篇",
      "chars": "{{n}} 字",
      "delete": "删除",
      "deleted": "已移到回收站",
      "confirm.delete": "删除「{{title}}」？文件会移到回收站，可以恢复。",
      "saved": "已保存",
      "rename": "重命名",
      "title": "标题",
      "save": "保存",
      "cancel": "取消",
      "create": "创建",
      "move": "移到…",
      "move.tip": "移到其他文件夹",
      "move.title": "将「{{title}}」移到",
      "move.here": "移到这里",
      "move.current": "当前位置",
      "moved": "已移到「{{where}}」",
      "folder.new": "新建目录",
      "folder.name": "名称",
      "confirm.deleteFolder": "删除「{{name}}」及其中 {{n}} 篇资料？会一起移到回收站，可以恢复。",
      "confirm.deleteEmptyFolder": "删除空的「{{name}}」？",
      "busy.preview": "正在转换…",
      "preview.title": "预览：{{title}}",
      "preview.import": "导入",
      "preview.parsed": "PDF / Word 的文字是自动识别的，可能有错字，确认或修改后再导入。",
      "preview.reflowed": "已自动整理段落，文字内容没有改动。",
      "preview.ai": "AI 精排",
      "preview.aiBusy": "正在整理段落…",
      "preview.aiDone": "已精排 {{n}} 段，文字内容没有改动。",
      "preview.aiKept": "AI 没有提出改进，保留规则整理的结果。",
      "preview.aiFailed": "AI 这次没有返回结果，已保留规则整理的内容，可以稍后再试。",
      "preview.aiRejected": "AI 试图改动文字，结果已丢弃，保留规则整理的结果。",
      "preview.hint": "确认内容无误后点击导入。",
      "preview.where": "将保存到「{{where}}」。",
      "busy.folder": "正在导入 {{i}}/{{n}}…",
      "done": "已导入 {{n}} 篇资料。",
      "done.parsed": "PDF / Word 的文字是自动识别的，可能有错字，点开资料即可修改。段落已自动整理。",
      "failed.title": "{{n}} 个文件导入失败",
      "failed.ok": "知道了",
      "folder.title": "导入文件夹",
      "folder.hint": "找到 {{n}} 个文件，将按原文件夹结构导入到「{{where}}」，不需要的可以取消勾选。",
      "folder.skipped": "另有 {{n}} 个不支持或隐藏的文件已跳过。",
      "folder.start": "导入 {{n}} 个",
      "recall.title": "召回测试",
      "recall.ph": "按用户的问法输入一个问题…",
      "recall.btn": "检索",
      "recall.empty": "输入问题开始检索测试",
      "recall.empty.sub": "结果将展示匹配的资料片段和分数",
      "recall.none": "没有命中。换个说法试试，或补充能回答这个问题的资料。",
      "recall.hint": "排在前 {{k}} 的结果会在回答时提供给 AI。",
      "recall.injected": "会使用",
      "recall.score": "分数",
      "recall.score.tip": "相关度 {{score}}\n越高越相关。只用来排序，不是百分比。",
      "recall.open": "查看原文",
      "recall.history": "搜索历史",
      "recall.history.clear": "清空",
      "recall.tab.search": "查一句话",
      "recall.tab.cases": "整套测试",
      "recall.cases": "测试题集",
      "recall.cases.add": "添加测试题",
      "recall.cases.count": "{{n}} 道题",
      "recall.cases.search.ph": "搜索题目",
      "recall.cases.found": "{{n}} / {{total}} 道题",
      "recall.cases.noMatch": "没有匹配的题目。",
      "recall.cases.empty": "还没有测试题",
      "recall.cases.empty.sub": "把最常被问到的问题存进来，点一下就能复测。",
      "recall.cases.del": "删除",
      "recall.cases.added": "已添加测试题",
      "recall.cases.deleted": "已删除测试题",
      "recall.cases.confirmDel": "删除这道测试题？",
      "recall.cases.run": "运行全部",
      "recall.cases.running": "运行中…",
      "recall.cases.manage": "查看测试题集",
      "recall.cases.edit": "编辑",
      "recall.cases.dupe": "这个问题已经在列表里了",
      "recall.cases.full": "测试题太多了（最多 {{n}} 个）",
      "recall.edit.title": "测试题",
      "recall.edit.new": "新建测试题",
      "recall.edit.intro": "照真实用户的问法来写。测试会检查答案所在的那篇资料能不能被检索到。",
      "recall.edit.q": "问题",
      "recall.edit.q.ph": "例如：楼里一共有多少个房间？",
      "recall.edit.expect": "答案在哪篇资料",
      "recall.edit.expect.hint": "选填。选了就检查这篇资料有没有被检索到。",
      "recall.edit.expect.none": "还没选资料 —— 只检查能不能召回，判断不了答得对不对。",
      "recall.edit.expect.search": "搜索资料",
      "recall.edit.more": "更多判分规则",
      "recall.edit.must": "回答必须说到",
      "recall.edit.must.ph": "一行一个，例如：208 间",
      "recall.edit.must.hint": "回答要讲到的要点；不用一字不差，漏掉任意一条就算答错。",
      "recall.edit.forbid": "回答不能当成事实说",
      "recall.edit.forbid.ph": "一行一个，例如：中央参议员",
      "recall.edit.forbid.hint": "把其中任意一条当成事实说出来就算答错；否认或澄清时提到不算。",
      "recall.edit.save": "保存",
      "recall.report.title": "测试报告",
      "recall.report.at": "运行于 {{t}} · 每题取前 {{k}} 条结果",
      "recall.report.pass": "通过",
      "recall.report.miss": "未命中",
      "recall.report.unchecked": "未设资料",
      "recall.report.recalled": "有召回",
      "recall.report.recall": "召回",
      "recall.report.grade": "判分",
      "recall.report.answer": "回答",
      "recall.report.nohit": "无结果",
      "recall.report.missing": "未命中：{{list}}",
      "recall.report.none": "所有判分题都通过了。",
      "recall.report.unchecked.tip": "其中 {{n}} 道题没指定「答案在哪篇资料」，只能检查能不能召回，判断不了答得对不对。到「查看测试题集」里点开题目补上资料就能判分。",
      "recall.report.back": "返回",
      "recall.report.rerun": "重新运行",
      "recall.answer.check": "检查回答",
      "recall.answer.running": "检查中 {{done}}/{{total}}",
      "recall.answer.hint": "让模型真的答一遍，再按上面的判分规则比对。",
      "recall.answer.correct": "答对",
      "recall.answer.wrong": "答错",
      "recall.answer.error": "检查失败",
      "recall.answer.errorHint": "模型这次没有返回内容，再点一次「检查回答」通常就能出结果。",
      "recall.answer.unchecked": "未设判分",
      "recall.answer.summary": "回答检查：{{ok}} 题答对，{{bad}} 题答错",
      "recall.answer.none": "检查过的题全部答对。",
      "recall.answer.reply": "AI 的回答",
      "recall.answer.missing": "少了：{{list}}",
      "recall.answer.violated": "当成事实说了：{{list}}",
      "recall.answer.filter": "只看{{list}}的题",
      "recall.answer.filtered": "正在看 {{list}} 的 {{n}} 题",
      "recall.answer.showAll": "显示全部",
      "recall.run.ready": "可以运行整套测试了",
      "recall.run.ready.sub": "共 {{n}} 道题，逐题检查是否召回到「答案在哪篇资料」，结果会显示在这里。",
      "stats.entry": "数据统计",
      "stats.title": "使用情况",
      "stats.sub": "谁在问、问什么、哪些没答上来",
      "stats.range.today": "今日",
      "stats.range.week": "近 7 天",
      "stats.range.month": "近 30 天",
      "stats.range.all": "全部",
      "stats.allSessions": "全部会话",
      "stats.allThemes": "全部主题",
      "stats.unmatched": "未命中",
      "stats.kpi.total": "提问总数",
      "stats.kpi.sessions": "活跃会话",
      "stats.kpi.total.sub": "渠道与网页的提问合计",
      "stats.kpi.sessions.sub": "一个会话算一个",
      "stats.kpi.hit": "命中率",
      "stats.kpi.hit.sub": "{{total}} 个提问中 {{n}} 个找到资料",
      "stats.kpi.gaps": "待补充问题",
      "stats.kpi.gaps.sub": "没有资料可以依据",
      "stats.trend": "提问趋势（每{{unit}}）",
      "stats.unit.day": "日",
      "stats.unit.week": "周",
      "stats.unit.month": "月",
      "stats.themes": "主题分布",
      "stats.themes.sub": "按命中资料的顶层目录归类",
      "stats.top": "常问 TOP 20",
      "stats.gaps": "待补充清单",
      "stats.gaps.sub": "知识库答不上来的问题，补齐资料后就会命中",
      "stats.hours": "提问时段",
      "stats.peak": "峰值 {{h}}:00",
      "stats.sessions": "会话排行",
      "stats.col.question": "问题",
      "stats.col.topic": "主题",
      "stats.col.times": "次数",
      "stats.col.last": "最近提问",
      "stats.col.session": "会话",
      "stats.col.days": "活跃天数",
      "stats.empty": "这个时间段还没有提问",
      "stats.empty.sub": "网页或渠道里的每次提问都会统计到这里。",
      "stats.gaps.empty": "没有待补充的问题，每个提问都命中了资料。",
      "stats.src.web": "网页",
      "stats.pf.feishu": "飞书",
      "stats.pf.wecom": "企业微信",
      "stats.pf.weixin": "微信",
      "stats.pf.dingtalk": "钉钉",
      "stats.pf.qq": "QQ",
      "loadFailed": "加载失败：{{msg}}",
    },
  };

  function isZh() {
    const lang = (typeof I18n !== "undefined" && I18n.lang && I18n.lang()) || "en";
    return String(lang).startsWith("zh");
  }

  function t(key, vars) {
    const dict = KB_I18N[isZh() ? "zh" : "en"];
    let str = dict[key] != null ? dict[key] : (KB_I18N.en[key] != null ? KB_I18N.en[key] : key);
    if (vars) Object.keys(vars).forEach((k) => { str = str.split("{{" + k + "}}").join(vars[k]); });
    return str;
  }

  function el(tag, attrs, children) {
    const node = document.createElement(tag);
    if (attrs) Object.keys(attrs).forEach((k) => {
      const v = attrs[k];
      if (v == null || v === false) return;
      if (k === "class") node.className = v;
      else if (k === "text") node.textContent = v;
      else if (k.startsWith("on") && typeof v === "function") node.addEventListener(k.slice(2), v);
      else node.setAttribute(k, v === true ? "" : v);
    });
    (children || []).forEach((c) => { if (c) node.appendChild(typeof c === "string" ? document.createTextNode(c) : c); });
    return node;
  }

  function toast(msg, type) {
    if (window.Clacky && Clacky.Modal && Clacky.Modal.toast) Clacky.Modal.toast(msg, type || "info");
  }

  function confirmBox(msg) {
    if (window.Clacky && Clacky.Modal && Clacky.Modal.confirm) return Clacky.Modal.confirm(msg);
    return Promise.resolve(window.confirm(msg));
  }

  // ── API ────────────────────────────────────────────────────────────────
  const API = "/api/ext/knowledge";

  async function call(method, path, body) {
    const opts = { method };
    if (body instanceof FormData) opts.body = body;
    else if (body !== undefined) {
      opts.headers = { "Content-Type": "application/json" };
      opts.body = JSON.stringify(body);
    }
    const res = await fetch(API + path, opts);
    let data = {};
    try { data = await res.json(); } catch (_e) { /* non-JSON error page */ }
    if (!res.ok) {
      const err = new Error(data.error || `HTTP ${res.status}`);
      err.type = data.error_type;
      throw err;
    }
    return data;
  }

  const q = (path) => encodeURIComponent(path);

  // Backend errors are English; show the common import ones in the UI language.
  const ERRORS = [
    [/^empty file/, { en: "The file is empty", zh: "文件是空的" }],
    [/^file too large/, { en: "Larger than 50 MB", zh: "文件超过 50MB" }],
    [/^unsupported file type/, { en: "Unsupported file type", zh: "不支持的文件类型" }],
    [/^no text found/, { en: "No text found (scanned document?)", zh: "没有识别到文字，可能是扫描件" }],
    [/^parse failed/, { en: "Could not read this file", zh: "无法读取文件内容" }],
    [/^no supported files/, { en: "No supported files in this folder", zh: "文件夹里没有可导入的文件" }],
    [/^too many files/, { en: "Too many files (max 500)", zh: "文件太多（最多 500 个）" }],
    [/^already exists/, { en: "A folder with this name already exists", zh: "已有同名文件夹" }],
  ];
  function errText(msg) {
    const zh = isZh();
    const hit = ERRORS.find(([re]) => re.test(String(msg)));
    return hit ? hit[1][zh ? "zh" : "en"] : msg;
  }

  // ── Icons (lucide) ─────────────────────────────────────────────────────
  const ICON = {
    settings: '<path d="M12.22 2h-.44a2 2 0 0 0-2 2v.18a2 2 0 0 1-1 1.73l-.43.25a2 2 0 0 1-2 0l-.15-.08a2 2 0 0 0-2.73.73l-.22.38a2 2 0 0 0 .73 2.73l.15.1a2 2 0 0 1 1 1.72v.51a2 2 0 0 1-1 1.74l-.15.09a2 2 0 0 0-.73 2.73l.22.38a2 2 0 0 0 2.73.73l.15-.08a2 2 0 0 1 2 0l.43.25a2 2 0 0 1 1 1.73V20a2 2 0 0 0 2 2h.44a2 2 0 0 0 2-2v-.18a2 2 0 0 1 1-1.73l.43-.25a2 2 0 0 1 2 0l.15.08a2 2 0 0 0 2.73-.73l.22-.39a2 2 0 0 0-.73-2.73l-.15-.08a2 2 0 0 1-1-1.74v-.5a2 2 0 0 1 1-1.74l.15-.09a2 2 0 0 0 .73-2.73l-.22-.38a2 2 0 0 0-2.73-.73l-.15.08a2 2 0 0 1-2 0l-.43-.25a2 2 0 0 1-1-1.73V4a2 2 0 0 0-2-2z"/><circle cx="12" cy="12" r="3"/>',
    book: '<path d="M12 7v14"/><path d="M3 18a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1h5a4 4 0 0 1 4 4 4 4 0 0 1 4-4h5a1 1 0 0 1 1 1v13a1 1 0 0 1-1 1h-6a3 3 0 0 0-3 3 3 3 0 0 0-3-3z"/>',
    file: '<path d="M15 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7Z"/><path d="M14 2v4a2 2 0 0 0 2 2h4"/><path d="M10 13H8"/><path d="M16 17H8"/><path d="M16 13h-2"/>',
    upload: '<path d="M12 3v12"/><path d="m17 8-5-5-5 5"/><path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/>',
    download: '<path d="M12 15V3"/><path d="m7 10 5 5 5-5"/><path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/>',
    folder: '<path d="M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z"/>',
    plus: '<path d="M5 12h14"/><path d="M12 5v14"/>',
    search: '<circle cx="11" cy="11" r="8"/><path d="m21 21-4.3-4.3"/>',
    zap: '<path d="M4 14a1 1 0 0 1-.78-1.63l9.9-10.2a.5.5 0 0 1 .86.46l-1.92 6.02A1 1 0 0 0 13 10h7a1 1 0 0 1 .78 1.63l-9.9 10.2a.5.5 0 0 1-.86-.46l1.92-6.02A1 1 0 0 0 11 14z"/>',
    target: '<circle cx="12" cy="12" r="10"/><circle cx="12" cy="12" r="6"/><circle cx="12" cy="12" r="2"/>',
    flask: '<path d="M10 2v7.31"/><path d="M14 9.3V1.99"/><path d="M8.5 2h7"/><path d="M14 9.3a6.5 6.5 0 1 1-4 0"/><path d="M5.52 16h12.96"/>',
    trash: '<path d="M3 6h18"/><path d="M19 6v14c0 1-1 2-2 2H7c-1 0-2-1-2-2V6"/><path d="M8 6V4c0-1 1-2 2-2h4c1 0 2 1 2 2v2"/>',
    pencil: '<path d="M21.17 6.81a1 1 0 0 0-3.98-3.98L3.84 16.17a2 2 0 0 0-.5.83l-1.32 4.35a.5.5 0 0 0 .62.62l4.35-1.32a2 2 0 0 0 .83-.5z"/><path d="m15 5 4 4"/>',
    chevron: '<path d="m6 9 6 6 6-6"/>',
    arrowLeft: '<path d="m12 19-7-7 7-7"/><path d="M19 12H5"/>',
      chevronRight: '<path d="m9 18 6-6-6-6"/>',
    chart: '<path d="M3 3v18h18"/><path d="M18 17V9"/><path d="M13 17V5"/><path d="M8 17v-3"/>',
    folderPlus: '<path d="M12 10v6"/><path d="M9 13h6"/><path d="M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z"/>',
    move: '<path d="M2 9V5a2 2 0 0 1 2-2h3.9a2 2 0 0 1 1.69.9l.81 1.2a2 2 0 0 0 1.67.9H20a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2v-1"/><path d="M2 13h10"/><path d="m9 16 3-3-3-3"/>',
    inbox: '<polyline points="22 12 16 12 14 15 10 15 8 12 2 12"/><path d="M5.45 5.11 2 12v6a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2v-6l-3.45-6.89A2 2 0 0 0 16.76 4H7.24a2 2 0 0 0-1.79 1.11z"/>',
    history: '<path d="M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8"/><path d="M3 3v5h5"/><path d="M12 7v5l4 2"/>',
    sort: '<path d="m21 16-4 4-4-4"/><path d="M17 20V4"/><path d="m3 8 4-4 4 4"/><path d="M7 4v16"/>',
    check: '<path d="M20 6 9 17l-5-5"/>',
    x: '<path d="M18 6 6 18"/><path d="m6 6 12 12"/>',
    mic: '<path d="M12 2a3 3 0 0 0-3 3v7a3 3 0 0 0 6 0V5a3 3 0 0 0-3-3Z"/><path d="M19 10v2a7 7 0 0 1-14 0v-2"/><line x1="12" x2="12" y1="19" y2="22"/>',
  };

  function svg(name, cls, size) {
    const s = size || 16;
    const span = document.createElement("span");
    span.innerHTML =
      `<svg xmlns="http://www.w3.org/2000/svg" width="${s}" height="${s}" viewBox="0 0 24 24" fill="none" ` +
      'stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"' +
      (cls ? ` class="${cls}"` : "") + ">" + ICON[name] + "</svg>";
    return span.firstChild;
  }

  // ── Page ───────────────────────────────────────────────────────────────
  // Left: root folders (a book, a project…) + "New folder". Right: the
  // selected root, any depth below it, with a breadcrumb. state.folder is the
  // full path being viewed ("书/第一章"); "" = loose files at the very top
  // (only shown as "Unfiled" when such files exist); null = nothing yet.

  // Sorting: "name" = the default order (natural, chapter-aware), "time" =
  // newest first. Remembered across visits; folders and documents stay in
  // their own group either way.
  const SORT_KEY = "clacky-kb-sort";
  const SEARCH_MODE_KEY = "clacky-kb-search-mode";
  const RANGE_KEY = "clacky-kb-stats-range";
  const RANGES = ["today", "week", "month", "all"];
  const state = {
    data: null, folder: null, filter: "", busy: null, lastQuery: "", sort: loadSort(),
    searchMode: loadSearchMode(), full: { q: "", items: null, terms: [], error: "" },
    range: loadRange(), statsSession: "", statsTheme: "",
    stats: null, statsKey: "", statsError: "", statsLoading: false,
    statsFiltersSig: "", statsSeq: 0,
    statsBox: null, statsClose: null, statsBody: null,
  };
  function loadRange() {
    try {
      const v = localStorage.getItem(RANGE_KEY);
      return RANGES.includes(v) ? v : "week";
    } catch (_e) { return "week"; }
  }
  function loadSort() {
    try { return localStorage.getItem(SORT_KEY) === "time" ? "time" : "name"; } catch (_e) { return "name"; }
  }
  function loadSearchMode() {
    try { return localStorage.getItem(SEARCH_MODE_KEY) === "full" ? "full" : "title"; } catch (_e) { return "title"; }
  }
  function saveSearchMode(v) {
    try { localStorage.setItem(SEARCH_MODE_KEY, v); } catch (_e) { /* private mode */ }
  }
  function setSort(v) {
    state.sort = v;
    try { localStorage.setItem(SORT_KEY, v); } catch (_e) { /* private mode */ }
    renderPage();
  }

  // Recent recall-test queries, newest first, so a question can be re-run
  // without retyping it. Kept per browser, not per knowledge base.
  const HISTORY_KEY = "clacky-kb-recall-history";
  const HISTORY_MAX = 8;
  function loadHistory() {
    try {
      const list = JSON.parse(localStorage.getItem(HISTORY_KEY) || "[]");
      return Array.isArray(list) ? list.filter((q) => typeof q === "string" && q.trim()).slice(0, HISTORY_MAX) : [];
    } catch (_e) {
      return [];
    }
  }
  function saveHistory(list) {
    try { localStorage.setItem(HISTORY_KEY, JSON.stringify(list.slice(0, HISTORY_MAX))); } catch (_e) { /* private mode */ }
  }
  function rememberQuery(q) {
    const v = q.trim();
    if (!v) return;
    saveHistory([v, ...loadHistory().filter((old) => old !== v)]);
  }
  let root = null;
  const collator = new Intl.Collator(undefined, { numeric: true, sensitivity: "base" });
  // Natural order for chapter names: "第2章" < "第10章", and Chinese numerals
  // count too ("第二章" < "第十章") instead of sorting by pinyin.
  const CN_DIGIT = { 零: 0, 〇: 0, 一: 1, 二: 2, 两: 2, 三: 3, 四: 4, 五: 5, 六: 6, 七: 7, 八: 8, 九: 9 };
  const CN_UNIT = { 十: 10, 百: 100, 千: 1000 };
  const cnToNum = (m) => {
    let total = 0;
    let cur = 0;
    for (const ch of m) {
      if (ch in CN_DIGIT) cur = cur * 10 + CN_DIGIT[ch];
      else { total += (cur || 1) * CN_UNIT[ch]; cur = 0; }
    }
    return String(total + cur);
  };
  const sortKey = (s) => s.replace(/[零〇一二两三四五六七八九十百千]+/g, cnToNum);
  const byName = (a, b) => collator.compare(sortKey(a), sortKey(b));

  const parentOf = (f) => (f.includes("/") ? f.slice(0, f.lastIndexOf("/")) : "");
  const nameOf = (f) => f.slice(f.lastIndexOf("/") + 1);
  const rootOf = (f) => f.split("/")[0];
  const within = (f, top) => f === top || f.startsWith(top + "/");
  const loc = (f) => (f ? f.split("/").join(" / ") : t("unfiled"));

  // Dragged order first, then anything never dragged in name order.
  const orderKey = (parent) => (parent === "" ? "/" : parent);

  function childFolders(parent) {
    const saved = (state.data.folder_order || {})[orderKey(parent)] || [];
    const rank = (f) => saved.indexOf(nameOf(f));
    return state.data.folders
      .filter((f) => f && parentOf(f) === parent)
      .sort((a, b) => {
        const ia = rank(a), ib = rank(b);
        if (ia >= 0 && ib >= 0) return ia - ib;
        if (ia >= 0) return -1;
        if (ib >= 0) return 1;
        return byName(nameOf(a), nameOf(b));
      });
  }

  // Depth-first list of every folder, in tree order.
  function folderOrder() {
    const out = [];
    const walk = (p) => childFolders(p).forEach((f) => { out.push(f); walk(f); });
    walk("");
    return out;
  }

  const unfiled = () => state.data.entries.filter((e) => e.folder === "");
  const entriesIn = (f) => state.data.entries.filter((e) => (f === "" ? e.folder === "" : within(e.folder, f)));
  const latest = (list) => list.reduce((m, e) => (e.updated_at > m ? e.updated_at : m), "");
  function searchMatches(q) {
    return state.data.entries.filter((e) =>
      e.title.toLowerCase().includes(q) || (e.source || "").toLowerCase().includes(q) || e.folder.toLowerCase().includes(q));
  }
  // Uploads / imports / new sub-folders need a root to land in.
  const canAdd = () => !!state.folder;

  function render(container) {
    root = container;
    renderPage();
    loadEntries().then(renderPage).catch((e) => {
      if (!root) return;
      root.replaceChildren(el("div", { class: "kb-page" }, [el("div", { class: "kb-error", text: t("loadFailed", { msg: e.message }) })]));
    });
    return () => { root = null; closeMenus(); };
  }

  async function loadEntries() {
    state.data = await call("GET", "/entries");
    // The folder being viewed may have been renamed / deleted meanwhile.
    let f = state.folder;
    while (f && !state.data.folders.includes(f)) f = parentOf(f);
    if (f === "" && !unfiled().length) f = null;
    if (f == null) {
      const first = childFolders("")[0];
      f = first != null ? first : (unfiled().length ? "" : null);
    }
    state.folder = f;
    return state.data;
  }

  async function reload() {
    await loadEntries().catch(() => {});
    renderPage();
  }

  function go(f) {
    state.folder = f;
    state.filter = "";
    renderPage();
  }

  function renderPage() {
    if (!root) return;
    const page = el("div", { class: "kb-page" });

    const recallBtn = el("button", { class: "kb-btn kb-btn-ghost", type: "button", onclick: openRecall },
      [svg("target", null, 15), t("btn.recall")]);
    // The report spans the whole base rather than one folder, so it lives next
    // to the other occasional actions instead of inside the folder navigation.
    const statsBtn = el("button", { class: "kb-btn kb-btn-ghost", type: "button", onclick: openStats },
      [svg("chart", null, 15), t("stats.entry")]);
    const settingsBtn = el("button", { class: "kb-btn kb-btn-ghost", type: "button", onclick: openSettings },
      [svg("settings", null, 15), t("btn.settings")]);
    page.appendChild(el("div", { class: "kb-head" }, [
      el("div", { class: "kb-head-text" }, [
        el("h2", { class: "kb-title", text: t("ws.title") }),
        el("p", { class: "kb-sub", text: t("ws.sub") }),
      ]),
      el("div", { class: "kb-head-actions" }, [statsBtn, recallBtn, addSourceButton(), settingsBtn]),
    ]));

    const data = state.data;
    if (data && data.switched_off) page.appendChild(el("div", { class: "kb-warn", text: t("off") }));

    if (!data) page.appendChild(el("div", { class: "kb-skeleton" }));
    else if (state.folder == null) page.appendChild(emptyState());
    else page.appendChild(el("div", { class: "kb-body" }, [rootNav(), docPane()]));

    root.replaceChildren(page);
  }

  function emptyState() {
    return el("div", { class: "kb-empty" }, [
      el("div", { class: "kb-empty-icon" }, [svg("book", null, 28)]),
      el("div", { class: "kb-empty-title", text: t("empty.title") }),
      el("div", { class: "kb-empty-desc", text: t("empty.desc") }),
      el("div", { class: "kb-empty-actions" }, [
        el("button", { class: "kb-btn kb-btn-primary", type: "button", onclick: () => createFolder("") }, [svg("folderPlus", null, 15), t("root.new")]),
      ]),
    ]);
  }

  // ── Folder reordering ──────────────────────────────────────────────────
  // Sibling folders are dragged to reorder; the order is saved per level in
  // order.json. A drop sends the whole level, and the panel applies the new
  // order right away so the list does not jump back while the write is out.
  let drag = null;
  let dragSettledAt = 0;

  // Some browsers still deliver a click on the dropped row; opening the folder
  // the owner just moved would undo the point of the drag.
  const dragJustEnded = () => Date.now() - dragSettledAt < 250;

  function reorderNames(names, from, to, after) {
    const rest = names.filter((n) => n !== from);
    const i = rest.indexOf(to);
    if (i < 0) return names.slice();
    rest.splice(after ? i + 1 : i, 0, from);
    return rest;
  }

  function dragEnd() {
    if (!drag) return;
    drag.row.classList.remove("kb-dragging");
    if (drag.over) drag.over.classList.remove("kb-drop-before", "kb-drop-after");
    drag = null;
  }

  function sortableRow(row, path, container) {
    const parent = parentOf(path);
    const name = nameOf(path);
    row.draggable = true;
    row.addEventListener("dragstart", (ev) => {
      dragEnd();
      drag = { row, path, parent, container, over: null, after: false };
      row.classList.add("kb-dragging");
      ev.dataTransfer.effectAllowed = "move";
      ev.dataTransfer.setData("text/plain", name);
    });
    row.addEventListener("dragend", dragEnd);
    row.addEventListener("dragover", (ev) => {
      if (!drag || drag.container !== container || drag.parent !== parent || drag.path === path) return;
      ev.preventDefault();
      ev.dataTransfer.dropEffect = "move";
      const box = row.getBoundingClientRect();
      drag.after = ev.clientY > box.top + box.height / 2;
      if (drag.over !== row) {
        if (drag.over) drag.over.classList.remove("kb-drop-before", "kb-drop-after");
        drag.over = row;
      }
      row.classList.toggle("kb-drop-after", drag.after);
      row.classList.toggle("kb-drop-before", !drag.after);
    });
    row.addEventListener("drop", (ev) => {
      if (!drag || drag.container !== container || drag.parent !== parent || drag.path === path) return;
      ev.preventDefault();
      const names = childFolders(parent).map(nameOf);
      const next = reorderNames(names, nameOf(drag.path), name, drag.after);
      dragEnd();
      dragSettledAt = Date.now();
      if (next.join("\n") !== names.join("\n")) saveOrder(parent, next);
    });
  }

  async function saveOrder(parent, names) {
    const map = state.data.folder_order || (state.data.folder_order = {});
    const key = orderKey(parent);
    const prev = map[key];
    map[key] = names;
    renderPage();
    try {
      await call("POST", "/order", { parent, order: names });
      await reload();
    } catch (err) {
      if (prev === undefined) delete map[key]; else map[key] = prev;
      renderPage();
      toast(errText(err.message), "error");
    }
  }

  // Left: a full-width "New folder" button on top, then the root folders as
  // plain rows (grey background on hover or when selected). Hover a root to
  // rename / delete it.
  function rootNav() {
    const nav = el("nav", { class: "kb-nav", "aria-label": t("roots.title") }, [
      el("button", { class: "kb-nav-new", type: "button", onclick: () => createFolder("") }, [svg("plus", null, 16), t("root.new")]),
    ]);
    const cur = state.folder ? rootOf(state.folder) : state.folder;
    const item = (f, label, actions) => {
      const active = cur === f;
      const row = el("div", { class: "kb-nav-item" + (active ? " active" : ""), role: "button", tabindex: "0" }, [
        el("span", { class: "kb-nav-name", text: label, "data-tooltip": label, "data-tooltip-overflow": true }),
        el("span", { class: "kb-nav-count", text: String(entriesIn(f).length) }),
        actions ? el("span", { class: "kb-nav-acts" }, actions) : null,
      ]);
      row.addEventListener("click", () => { if (!dragJustEnded()) go(f); });
      row.addEventListener("keydown", (ev) => { if (ev.key === "Enter" && ev.target === row) go(f); });
      if (f) sortableRow(row, f, nav);
      nav.appendChild(row);
    };
    childFolders("").forEach((f) => item(f, f, [
      actBtn("pencil", t("rename"), () => renameFolder(f)),
      actBtn("trash", t("delete"), () => removeFolder(f), "kb-row-del"),
    ]));
    if (unfiled().length) item("", t("unfiled"), null);
    return nav;
  }

  // Right: breadcrumb, then this folder's sub-folders and documents.
  // Typing in the search box searches the whole knowledge base; results are
  // listed flat and each row names the folder the document lives in.
  // The title / full-text switch picks where the query is looked for: names
  // (instant, client-side) or body text (the same BM25 index the agent uses).
  function docPane() {
    const input = el("input", { class: "kb-filter-input", type: "search", value: state.filter, placeholder: t("filter.placeholderAll") });
    const list = el("div", { class: "kb-list" });
    const crumbHost = el("div", { class: "kb-crumbs" });
    const clear = el("button", { class: "kb-filter-clear", type: "button", "aria-label": t("filter.clear"), "data-tooltip": t("filter.clear") }, [svg("x", null, 14)]);
    const newFolder = canAdd()
      ? el("button", { class: "kb-btn kb-btn-ghost kb-btn-sm", type: "button", onclick: () => createFolder(state.folder) },
        [svg("folderPlus", null, 15), t("folder.new")])
      : null;
    let fullTimer = 0;
    let fullSeq = 0;

    const modeText = (mode) => t(mode === "full" ? "search.mode.full" : "search.mode.title");
    const modeTip = (mode) => t(mode === "full" ? "search.mode.fullTip" : "search.mode.titleTip");
    const modeLabel = el("span", { text: modeText(state.searchMode) });
    const modeBtn = el("button", {
      class: "kb-filter-mode", type: "button", "aria-haspopup": "menu",
      "aria-label": t("search.mode.label"), "data-tooltip": modeTip(state.searchMode),
    }, [modeLabel, svg("chevron", "kb-filter-mode-chev", 14)]);
    const modeHolder = el("div", { class: "kb-filter-mode-holder" }, [modeBtn]);
    const setMode = (mode) => {
      if (state.searchMode === mode) return;
      state.searchMode = mode;
      saveSearchMode(mode);
      modeLabel.textContent = modeText(mode);
      modeBtn.setAttribute("data-tooltip", modeTip(mode));
      sync();
    };
    modeBtn.addEventListener("click", (ev) => {
      ev.stopPropagation();
      if (openMenu) { closeMenus(); return; }
      const item = (mode) => el("button", {
        type: "button", class: "kb-menu-item", "data-mode": mode,
        onclick: () => { closeMenus(); setMode(mode); },
      }, [
        el("span", { class: "kb-menu-text" }, [
          el("span", { class: "kb-menu-label", text: modeText(mode) }),
          el("span", { class: "kb-menu-desc", text: modeTip(mode) }),
        ]),
        state.searchMode === mode ? svg("check", "kb-sort-check", 15) : null,
      ]);
      openMenu = el("div", { class: "kb-menu kb-mode-menu" }, [item("title"), item("full")]);
      openMenu.addEventListener("click", (e) => e.stopPropagation());
      openMenuBtn = modeBtn;
      modeBtn.classList.add("is-open");
      modeHolder.appendChild(openMenu);
    });

    const runFull = async (q) => {
      const seq = ++fullSeq;
      if (state.full.q !== q) state.full = { q, items: null, terms: [], error: "" };
      drawCrumbs(crumbHost, q);
      drawRows(list);
      try {
        const data = await call("POST", "/search", { query: q, limit: 50, mode: "phrase" });
        if (seq !== fullSeq || state.filter.trim() !== q) return;
        state.full = { q, items: data.hits || [], terms: data.terms || [], error: "" };
      } catch (e) {
        if (seq !== fullSeq) return;
        state.full = { q, items: null, terms: [], error: e.message };
      }
      drawCrumbs(crumbHost, q);
      drawRows(list);
    };

    const sync = () => {
      state.filter = input.value;
      const q = state.filter.trim();
      clear.hidden = !input.value;
      // Disabled rather than hidden: taking the button out of the row would
      // shift the search box sideways while results are being typed into.
      if (newFolder) newFolder.disabled = !!q;
      clearTimeout(fullTimer);
      if (q && state.searchMode === "full") {
        if (state.full.q !== q) state.full = { q, items: null, terms: [], error: "" };
        fullTimer = setTimeout(() => { if (state.filter.trim() === q) runFull(q); }, 220);
      } else {
        fullSeq++;
        state.full = { q: "", items: null, terms: [], error: "" };
      }
      drawCrumbs(crumbHost, q);
      drawRows(list);
    };
    clear.addEventListener("click", () => {
      input.value = "";
      input.focus();
      sync();
    });
    input.addEventListener("input", sync);
    const pane = el("section", { class: "kb-main" }, [
      el("div", { class: "kb-toolbar" }, [
        crumbHost,
        el("div", { class: "kb-toolbar-right" }, [el("label", { class: "kb-filter" }, [modeHolder, el("span", { class: "kb-filter-sep" }), input, clear]), newFolder, sortButton()]),
      ]),
      list,
    ]);
    sync();
    return pane;
  }

  // Which order the rows are in; a compact dropdown so the toolbar stays one
  // line. Same menu mechanism (and single open menu) as "Add data source".
  function sortButton() {
    const cur = state.sort === "time" ? "sort.time" : "sort.name";
    const btn = el("button", { class: "kb-btn kb-btn-ghost kb-btn-sm", type: "button", "aria-label": t("sort.tip") },
      [svg("sort", null, 15), el("span", { text: t(cur) })]);
    const holder = el("div", { class: "kb-menu-holder" }, [btn]);
    btn.addEventListener("click", (ev) => {
      ev.stopPropagation();
      if (openMenu) { closeMenus(); return; }
      const item = (v, label) => el("button", { type: "button", class: "kb-sort-item", onclick: () => { closeMenus(); setSort(v); } }, [
        el("span", { class: "kb-sort-label", text: label }),
        state.sort === v ? svg("check", "kb-sort-check", 15) : null,
      ]);
      openMenu = el("div", { class: "kb-menu kb-sort-menu" }, [item("name", t("sort.name")), item("time", t("sort.time"))]);
      openMenu.addEventListener("click", (e) => e.stopPropagation());
      holder.appendChild(openMenu);
    });
    return holder;
  }

  // Breadcrumb: the open folder's path, or — while a search is running — the
  // scope and hit count, since the results span the whole base.
  function drawCrumbs(host, q) {
    host.replaceChildren();
    if (q) {
      host.appendChild(el("span", { class: "kb-crumb kb-crumb-cur", text: t("search.scope") }));
      host.appendChild(el("span", { class: "kb-crumb-sep" }, [svg("chevronRight", null, 14)]));
      host.appendChild(el("span", { class: "kb-crumb kb-crumb-cur", text: q, "data-tooltip": q, "data-tooltip-overflow": true }));
      const count = state.searchMode === "full"
        ? (state.full.q === q && state.full.items ? state.full.items.length : null)
        : searchMatches(q.toLowerCase()).length;
      if (count != null) host.appendChild(el("span", { class: "kb-search-count", text: t("search.results", { n: count }) }));
      return;
    }
    if (!state.folder) {
      host.appendChild(el("span", { class: "kb-crumb kb-crumb-cur", text: t("unfiled") }));
      return;
    }
    const parts = state.folder.split("/");
    parts.forEach((p, i) => {
      const f = parts.slice(0, i + 1).join("/");
      if (i) host.appendChild(el("span", { class: "kb-crumb-sep" }, [svg("chevronRight", null, 14)]));
      host.appendChild(i === parts.length - 1
        ? el("span", { class: "kb-crumb kb-crumb-cur", text: p, "data-tooltip": p, "data-tooltip-overflow": true })
        : el("button", { type: "button", class: "kb-crumb", text: p, "data-tooltip": p, "data-tooltip-overflow": true, onclick: () => go(f) }));
    });
  }

  function drawRows(list) {
    const raw = state.filter.trim();
    const f = raw.toLowerCase();
    if (f && state.searchMode === "full") return drawFullRows(list, raw);
    const here = state.folder;
    let folders = [];
    let docs;
    if (f) {
      docs = searchMatches(f);
    } else {
      folders = here ? childFolders(here) : [];
      docs = state.data.entries.filter((e) => e.folder === here);
    }
    if (state.sort === "time") {
      // Newest first. Folders carry the newest timestamp inside them, so an
      // untouched folder sinks; ties fall back to the natural name order.
      const newest = (ta, tb) => (ta === tb ? 0 : ta < tb ? 1 : -1);
      folders.sort((a, b) => newest(latest(entriesIn(a)), latest(entriesIn(b))) || byName(nameOf(a), nameOf(b)));
      docs.sort((a, b) => newest(a.updated_at || "", b.updated_at || "") || byName(a.title, b.title));
    } else {
      docs.sort((a, b) => byName(a.title, b.title)); // folders already come back sorted
    }
    list.replaceChildren();
    if (!folders.length && !docs.length) {
      list.appendChild(el("div", { class: "kb-list-empty", text: t(f ? "empty.filter" : "empty.folder") }));
      return;
    }
    folders.forEach((d) => {
      const row = folderRow(d);
      if (state.sort !== "time") sortableRow(row, d, list);
      list.appendChild(row);
    });
    docs.forEach((e) => list.appendChild(docRow(e, !!f)));
  }

  function drawFullRows(list, q) {
    list.replaceChildren();
    const h = state.full;
    if (h.q !== q || (!h.items && !h.error)) {
      list.appendChild(el("div", { class: "kb-list-empty", text: t("search.searching") }));
      return;
    }
    if (h.error) {
      list.appendChild(el("div", { class: "kb-list-empty", text: h.error }));
      return;
    }
    // "Default" keeps the relevance order the retriever returned.
    let docs = h.items.slice();
    if (state.sort === "time") {
      docs.sort((a, b) => (a.updated_at === b.updated_at ? 0 : a.updated_at < b.updated_at ? 1 : -1) || byName(a.title, b.title));
    }
    if (!docs.length) {
      list.appendChild(el("div", { class: "kb-list-empty", text: t("empty.filter") }));
      return;
    }
    docs.forEach((e) => list.appendChild(docRow(e, true, e.excerpt, (h.terms || [])[0])));
  }

  function actBtn(icon, label, fn, extra) {
    const b = el("button", { type: "button", class: "kb-row-act" + (extra ? " " + extra : ""), "aria-label": label, "data-tooltip": label }, [svg(icon, null, 15)]);
    b.addEventListener("click", (ev) => { ev.stopPropagation(); fn(); });
    return b;
  }

  // Right edge of a row: the timestamp sits flush right; on hover the row's
  // actions fade in on top of it (the time keeps its box, so nothing shifts).
  function rowEnd(timeText, actions) {
    return el("span", { class: "kb-row-end" }, [
      el("span", { class: "kb-row-time", text: timeText }),
      el("span", { class: "kb-row-acts" }, actions),
    ]);
  }

  function rowEl(children, onOpen) {
    const row = el("div", { class: "kb-row", role: "button", tabindex: "0" }, children);
    row.addEventListener("click", onOpen);
    row.addEventListener("keydown", (ev) => { if (ev.key === "Enter" && ev.target === row) onOpen(); });
    return row;
  }

  function folderRow(d) {
    const inside = entriesIn(d);
    return rowEl([
      svg("folder", "kb-row-icon", 18),
      el("div", { class: "kb-row-main" }, [el("div", { class: "kb-row-title", text: nameOf(d) })]),
      el("span", { class: "kb-row-num", text: t("docs", { n: inside.length }) }),
      rowEnd(fmtDate(latest(inside)), [
        actBtn("pencil", t("rename"), () => renameFolder(d)),
        actBtn("trash", t("delete"), () => removeFolder(d), "kb-row-del"),
      ]),
    ], () => { if (!dragJustEnded()) go(d); });
  }

  // Search results show where the document lives: "振成楼 / 振成楼林氏谱系（v1）.md".
  function pathLabel(e) {
    const rel = e.path || [e.folder, e.source].filter(Boolean).join("/");
    const parts = rel.split("/");
    if (!e.folder) parts.unshift(t("unfiled"));
    return parts.join(" / ");
  }

  // Marks the query phrase inside a full-text hit; text nodes only, no
  // innerHTML, so document text never becomes markup.
  function highlight(text, term) {
    const src = String(text || "").replace(/\s+/g, " ");
    const needle = String(term || "").toLowerCase();
    if (!needle) return [src];
    const low = src.toLowerCase();
    const out = [];
    let from = 0;
    let at = low.indexOf(needle);
    while (at >= 0) {
      if (at > from) out.push(src.slice(from, at));
      out.push(el("mark", { class: "kb-mark", text: src.slice(at, at + needle.length) }));
      from = at + needle.length;
      at = low.indexOf(needle, from);
    }
    if (from < src.length) out.push(src.slice(from));
    return out;
  }

  function docRow(e, showPath, snippet, term) {
    const line = showPath ? pathLabel(e) : e.source;
    return rowEl([
      svg("file", "kb-row-icon", 18),
      el("div", { class: "kb-row-main" }, [
        el("div", { class: "kb-row-title" }, term ? highlight(e.title, term) : [e.title]),
        snippet ? el("div", { class: "kb-row-snippet" }, highlight(snippet, term)) : null,
        line ? el("div", { class: "kb-row-source", text: line }) : null,
      ]),
      el("span", { class: "kb-row-num", text: t("chars", { n: e.chars.toLocaleString() }) }),
      rowEnd(fmtDate(e.updated_at), [
        actBtn("pencil", t("rename"), () => renameEntry(e)),
        actBtn("move", t("move.tip"), () => moveEntry(e)),
        actBtn("trash", t("delete"), () => removeEntry(e), "kb-row-del"),
      ]),
    ], () => openEntry(e.path));
  }

  // Row timestamp: "11月16日 17:24" (zh) / "Nov 16, 17:24" (en); the year is
  // only shown when it is not the current one.
  function fmtDate(iso) {
    const d = new Date(iso);
    if (!iso || isNaN(d)) return "";
    const pad = (n) => String(n).padStart(2, "0");
    const clock = `${pad(d.getHours())}:${pad(d.getMinutes())}`;
    const sameYear = d.getFullYear() === new Date().getFullYear();
    if (isZh()) {
      const day = `${d.getMonth() + 1}月${d.getDate()}日`;
      return `${sameYear ? "" : d.getFullYear() + "年"}${day} ${clock}`;
    }
    const MON = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
    const day = `${MON[d.getMonth()]} ${d.getDate()}`;
    return `${sameYear ? day : day + ", " + d.getFullYear()} ${clock}`;
  }

  // ── Statistics ─────────────────────────────────────────────────────────
  // Aggregated server-side from the question log; this side only lays it out.
  // The grouping unit is a conversation, so the same page works for IM
  // accounts (one bot per person) and for web-only installations.

  function openStats() {
    const { overlay, box, close } = modal("kb-modal-stats", () => {
      state.statsBox = null;
      state.statsClose = null;
      state.statsBody = null;
    });
    state.statsBox = box;
    state.statsClose = close;
    document.body.appendChild(overlay);
    // A new question may have been logged since the last look, so the cached
    // key must not satisfy this open; filters keep their values and the same
    // key is still reused while the dialog stays open.
    state.statsKey = "";
    drawStatsModal();
    loadStats();
  }

  // Rebuilt rather than redrawn when the filter set changes: both dependent
  // dropdowns are built from the payload they filter, so a body-only redraw
  // would leave them listing nothing.
  function drawStatsModal() {
    const box = state.statsBox;
    if (!box) return;
    const picker = (items, selected, onSelect) => selectBox(items, selected, onSelect).wrapper;
    const rangePicker = picker(
      RANGES.map((v) => ({ value: v, label: t("stats.range." + v) })),
      state.range,
      (v) => {
        if (v === state.range) return;
        state.range = v;
        state.statsSession = "";
        state.statsTheme = "";
        state.statsKey = "";
        try { localStorage.setItem(RANGE_KEY, v); } catch (_e) { /* private mode */ }
        drawStatsModal();
        loadStats();
      },
    );
    const known = state.stats || { filters: { sessions: [], themes: [] } };
    const sessionPicker = picker(
      [{ value: "", label: t("stats.allSessions") }].concat(known.filters.sessions.map((s) => ({ value: s.key, label: s.name }))),
      state.statsSession,
      (v) => { state.statsSession = v; state.statsKey = ""; loadStats(); },
    );
    const themePicker = picker(
      [{ value: "", label: t("stats.allThemes") }].concat(known.filters.themes.map((x) => ({ value: x.key, label: themeLabel(x.key) }))),
      state.statsTheme,
      (v) => { state.statsTheme = v; state.statsKey = ""; loadStats(); },
    );

    const body = el("div", { class: "kb-stats-body" });
    state.statsBody = body;
    box.replaceChildren(
      el("div", { class: "kb-modal-head" }, [
        el("div", {}, [
          el("h3", { class: "kb-modal-title", text: t("stats.title") }),
          el("p", { class: "kb-stats-sub", text: t("stats.sub") }),
        ]),
        el("button", {
          type: "button", class: "modal-close-btn", "aria-label": t("close"),
          onclick: () => { if (state.statsClose) state.statsClose(); },
        }),
      ]),
      el("div", { class: "kb-stats-bar" }, [rangePicker, sessionPicker, themePicker]),
      body,
    );
    drawStatsBody();
  }

  async function loadStats() {
    const key = `${state.range}|${state.statsSession}|${state.statsTheme}`;
    const seq = ++state.statsSeq;
    if (state.statsKey === key && state.stats) {
      // A newer request supersedes any answer still in flight.
      state.statsLoading = false;
      state.statsError = "";
      drawStatsBody();
      return;
    }
    state.statsLoading = true;
    state.statsError = "";
    drawStatsBody();
    try {
      const data = await call("GET", `/stats?range=${encodeURIComponent(state.range)}`
        + `&session=${encodeURIComponent(state.statsSession)}&theme=${encodeURIComponent(state.statsTheme)}`);
      if (seq !== state.statsSeq) return;
      state.stats = data;
      state.statsKey = key;
    } catch (e) {
      if (seq !== state.statsSeq) return;
      state.stats = null;
      state.statsError = t("loadFailed", { msg: e.message });
    }
    state.statsLoading = false;
    // Both dependent dropdowns are built from the payload they filter, and that
    // list depends on the range window (and on any conversation started since),
    // not on the current selection. Comparing it against what is already on
    // screen is what keeps the dropdowns in step with the range.
    const sig = state.stats ? JSON.stringify(state.stats.filters) : "";
    if (state.stats && sig !== state.statsFiltersSig) {
      state.statsFiltersSig = sig;
      drawStatsModal();
    } else {
      drawStatsBody();
    }
  }

  function drawStatsBody() {
    const body = state.statsBody;
    if (!body || !body.isConnected) return;
    if (state.statsError) { body.replaceChildren(el("div", { class: "kb-error", text: state.statsError })); return; }
    if (state.statsLoading || !state.stats) { body.replaceChildren(el("div", { class: "kb-skeleton" })); return; }

    const d = state.stats;
    if (!d.kpi.total) {
      body.replaceChildren(el("div", { class: "kb-empty" }, [
        el("div", { class: "kb-empty-icon" }, [svg("history", null, 28)]),
        el("div", { class: "kb-empty-title", text: t("stats.empty") }),
        el("div", { class: "kb-empty-desc", text: t("stats.empty.sub") }),
      ]));
      return;
    }
    body.replaceChildren(
      kpiGrid(d.kpi),
      trendBlock(d.trend),
      themesBlock(d.themes),
      topBlock(d.top),
      gapsBlock(d.gaps),
      hoursBlock(d.hours),
      sessionsBlock(d.sessions),
    );
  }

  const fmtNum = (n) => Number(n || 0).toLocaleString();
  const pctText = (v) => `${(Number(v || 0) * 100).toFixed(1)}%`;

  // The log stores "\u0000" for "nothing matched"; the panel never shows it.
  function themeLabel(key) {
    if (key === "\u0000") return t("stats.unmatched");
    return key ? key : t("unfiled");
  }

  function statSection(title, sub, content) {
    return el("section", { class: "kb-stat-section" }, [
      el("div", { class: "kb-stat-h" }, [
        el("span", { class: "kb-stat-h-title", text: title }),
        sub ? el("span", { class: "kb-stat-h-sub", text: sub }) : null,
      ]),
      content,
    ]);
  }

  function kpiGrid(k) {
    const card = (label, value, sub) => el("div", { class: "kb-stat-card" }, [
      el("div", { class: "kb-stat-label", text: label }),
      el("div", { class: "kb-stat-value", text: value }),
      el("div", { class: "kb-stat-sub", text: sub }),
    ]);
    return el("div", { class: "kb-stat-grid" }, [
      card(t("stats.kpi.total"), fmtNum(k.total), t("stats.kpi.total.sub")),
      card(t("stats.kpi.sessions"), fmtNum(k.sessions), t("stats.kpi.sessions.sub")),
      card(t("stats.kpi.hit"), pctText(k.hit_rate), t("stats.kpi.hit.sub", { n: fmtNum(k.hit), total: fmtNum(k.total) })),
      card(t("stats.kpi.gaps"), fmtNum(k.gaps), t("stats.kpi.gaps.sub")),
    ]);
  }

  function bucketLabel(bucket, key) {
    if (!key) return "";
    if (bucket === "month") return key;
    return key.slice(5).replace("-", "/");
  }

  function barChart(buckets, peakKey, label) {
    const max = Math.max(...buckets.map((b) => b.count), 1);
    const bars = el("div", { class: "kb-bars" }, buckets.map((b) => el("div", {
      class: "kb-bar" + (peakKey != null && b.key === peakKey ? " peak" : ""),
      "data-tooltip": `${label(b)} · ${b.count}`, "data-tooltip-pos": "top",
    }, [el("span", { style: `height:${Math.max(2, Math.round((b.count / max) * 100))}%` })])));
    return { bars, max };
  }

  function trendBlock(trend) {
    const buckets = trend.buckets || [];
    if (!buckets.length) return statSection(t("stats.trend", { unit: t("stats.unit." + trend.bucket) }), null,
      el("div", { class: "kb-stats-none", text: t("stats.empty") }));
    const label = (b) => bucketLabel(trend.bucket, b.key);
    const chart = barChart(buckets, null, label);
    if (buckets.length <= 3) chart.bars.classList.add("kb-bars-few");
    const axis = el("div", { class: "kb-chart-axis" }, [
      el("span", { text: label(buckets[0]) }),
      el("span", { text: label(buckets[buckets.length - 1]) }),
    ]);
    return statSection(t("stats.trend", { unit: t("stats.unit." + trend.bucket) }), null,
      el("div", { class: "kb-chart" }, [chart.bars, axis]));
  }

  function themesBlock(themes) {
    const list = (themes || []).slice(0, 8);
    if (!list.length) return statSection(t("stats.themes"), t("stats.themes.sub"), el("div", { class: "kb-stats-none", text: t("stats.empty") }));
    const max = Math.max(...list.map((x) => x.count), 1);
    const rows = list.map((x) => el("div", { class: "kb-theme-row" }, [
      el("span", { class: "kb-theme-name", text: themeLabel(x.key), "data-tooltip": themeLabel(x.key), "data-tooltip-overflow": true }),
      el("span", { class: "kb-theme-bar" }, [el("span", { style: `width:${Math.round((x.count / max) * 100)}%` })]),
      el("span", { class: "kb-theme-count", text: `${fmtNum(x.count)} · ${pctText(x.share)}` }),
    ]));
    return statSection(t("stats.themes"), t("stats.themes.sub"), el("div", { class: "kb-theme-list" }, rows));
  }

  function statsTable(kind, labels, rows, emptyText) {
    if (!rows.length) return el("div", { class: "kb-stats-none", text: emptyText });
    const table = el("div", { class: "kb-stats-table " + kind });
    table.appendChild(el("div", { class: "kb-stats-row kb-stats-thead" }, labels.map((l) => el("span", { text: l }))));
    rows.forEach((cells) => table.appendChild(el("div", { class: "kb-stats-row" }, cells)));
    return table;
  }

  function topBlock(top) {
    const rows = (top || []).map((x, i) => [
      el("span", { class: "kb-stats-q" }, [
        el("span", { class: "kb-stats-rank", text: String(i + 1) }),
        el("span", { class: "kb-stats-qtext", text: x.q, "data-tooltip": x.q, "data-tooltip-overflow": true }),
      ]),
      el("span", { class: "kb-stats-topic" }, [el("span", { class: "kb-tag" + (x.theme ? "" : " kb-tag-muted"), text: themeLabel(x.theme) })]),
      el("span", { class: "kb-stats-num", text: fmtNum(x.count) }),
      el("span", { class: "kb-stats-time", text: fmtDate(x.last) }),
    ]);
    return statSection(t("stats.top"), null, statsTable("top",
      [t("stats.col.question"), t("stats.col.topic"), t("stats.col.times"), t("stats.col.last")], rows, t("stats.empty")));
  }

  function gapsBlock(gaps) {
    const rows = (gaps || []).map((x) => [
      el("span", { class: "kb-stats-qtext", text: x.q, "data-tooltip": x.q, "data-tooltip-overflow": true }),
      el("span", { class: "kb-stats-num", text: fmtNum(x.count) }),
      el("span", { class: "kb-stats-time", text: fmtDate(x.last) }),
    ]);
    return statSection(t("stats.gaps"), t("stats.gaps.sub"), statsTable("gaps",
      [t("stats.col.question"), t("stats.col.times"), t("stats.col.last")], rows, t("stats.gaps.empty")));
  }

  function hoursBlock(hours) {
    const max = Math.max(...hours.buckets.map((b) => b.count), 1);
    const bars = el("div", { class: "kb-bars kb-bars-hours" }, hours.buckets.map((b) => el("div", {
      class: "kb-bar" + (hours.peak === b.hour ? " peak" : ""),
      "data-tooltip": `${b.hour}:00 · ${b.count}`, "data-tooltip-pos": "top",
    }, [el("span", { style: `height:${Math.max(2, Math.round((b.count / max) * 100))}%` })])));
    const axis = el("div", { class: "kb-chart-axis kb-chart-axis-hours" }, ["0:00", "6:00", "12:00", "18:00", "23:00"].map((h) => el("span", { text: h })));
    const sub = hours.peak == null ? null : t("stats.peak", { h: hours.peak });
    return statSection(t("stats.hours"), sub, el("div", { class: "kb-chart" }, [bars, axis]));
  }

  function sourceLabel(src) {
    if (src.src !== "channel") return t("stats.src.web");
    const dict = KB_I18N[isZh() ? "zh" : "en"];
    const key = "stats.pf." + src.platform;
    return dict[key] || src.platform || t("stats.src.web");
  }

  function sessionsBlock(list) {
    const rows = (list || []).map((s) => [
      el("span", { class: "kb-stats-session" }, [
        el("span", { class: "kb-stats-qtext", text: s.name, "data-tooltip": s.name, "data-tooltip-overflow": true }),
        el("span", { class: "kb-tag kb-tag-muted", text: sourceLabel(s) }),
      ]),
      el("span", { class: "kb-stats-num", text: fmtNum(s.count) }),
      el("span", { class: "kb-stats-num", text: fmtNum(s.days) }),
      el("span", { class: "kb-stats-time", text: fmtDate(s.last) }),
    ]);
    return statSection(t("stats.sessions"), null, statsTable("sessions",
      [t("stats.col.session"), t("stats.col.times"), t("stats.col.days"), t("stats.col.last")], rows, t("stats.empty")));
  }

  // ── Rename / move / folders ────────────────────────────────────────────
  // Small one-field dialog (host form styles); onSubmit throws to stay open.
  function promptBox({ title, label, value, okText, onSubmit }) {
    const { overlay, box, close } = modal("kb-modal-sm");
    const input = el("input", { class: "form-input", type: "text", value: value || "", maxlength: "200" });
    const ok = el("button", { class: "kb-btn kb-btn-primary", type: "submit", text: okText || t("save") });
    const form = el("form", { class: "kb-meta-form" }, [
      el("label", { class: "form-group" }, [el("span", { class: "form-label", text: label }), input]),
      el("div", { class: "kb-modal-foot kb-pick-foot" }, [
        el("button", { class: "kb-btn kb-btn-ghost", type: "button", text: t("cancel"), onclick: close }),
        ok,
      ]),
    ]);
    const sync = () => { ok.disabled = !input.value.trim(); };
    input.addEventListener("input", sync);
    sync();
    form.addEventListener("submit", async (ev) => {
      ev.preventDefault();
      const v = input.value.trim();
      if (!v) return;
      ok.disabled = true;
      try {
        await onSubmit(v);
        close();
      } catch (err) {
        ok.disabled = false;
        toast(errText(err.message), "error");
      }
    });
    box.append(modalHeader(title, close), form);
    document.body.appendChild(overlay);
    input.focus();
    input.select();
  }

  function renameEntry(e) {
    promptBox({
      title: t("rename"), label: t("title"), value: e.title,
      onSubmit: async (title) => {
        const cur = (await call("GET", `/entry?path=${q(e.path)}`)).entry;
        await call("POST", "/entry", { path: cur.path, title, source: cur.source, body: cur.body });
        toast(t("saved"), "success");
        await reload();
      },
    });
  }

  // parent "" = a new root folder (left column); otherwise a sub-folder.
  function createFolder(parent) {
    const isRoot = !parent;
    promptBox({
      title: t(isRoot ? "root.new" : "folder.new"), label: t("folder.name"), okText: t("create"),
      onSubmit: async (name) => {
        const res = await call("POST", "/folder", { parent, name });
        if (isRoot) state.folder = res.folder;
        await reload();
      },
    });
  }

  function renameFolder(d) {
    promptBox({
      title: t("rename"), label: t("folder.name"), value: nameOf(d),
      onSubmit: async (name) => {
        const res = await call("POST", "/folder/rename", { folder: d, name });
        if (state.folder && within(state.folder, d)) state.folder = res.folder + state.folder.slice(d.length);
        toast(t("saved"), "success");
        await reload();
      },
    });
  }

  async function removeFolder(d) {
    const n = entriesIn(d).length;
    const msg = n ? t("confirm.deleteFolder", { name: nameOf(d), n }) : t("confirm.deleteEmptyFolder", { name: nameOf(d) });
    if (!(await confirmBox(msg))) return;
    try {
      await call("DELETE", `/folder?folder=${q(d)}`);
      if (state.folder && within(state.folder, d)) state.folder = parentOf(d) || null;
      toast(t("deleted"), "success");
      await reload();
    } catch (err) { toast(errText(err.message), "error"); }
  }

  // Pick a destination in any root's folder tree; the current folder is
  // shown but can't be picked, and documents always go into some folder.
  function moveEntry(e) {
    const { overlay, box, close } = modal("kb-modal-sm");
    let target = null;
    const ok = el("button", { class: "kb-btn kb-btn-primary", type: "button", text: t("move.here"), disabled: true });
    const rows = folderOrder().map((f) => {
      const depth = f.split("/").length - 1;
      const here = f === e.folder;
      const row = el("button", {
        type: "button", class: "kb-pick-folder", disabled: here, title: loc(f),
        style: `padding-left:${10 + Math.min(depth, 6) * 18}px`,
      }, [
        svg(depth ? "folder" : "book", "kb-pick-icon", 15),
        el("span", { class: "kb-nav-name", text: nameOf(f) }),
        here ? el("span", { class: "kb-nav-count", text: t("move.current") }) : null,
      ]);
      row.addEventListener("click", () => {
        target = f;
        rows.forEach((r) => r.classList.toggle("active", r === row));
        ok.disabled = false;
      });
      return row;
    });
    ok.addEventListener("click", async () => {
      if (target == null) return;
      ok.disabled = true;
      try {
        await call("POST", "/move", { path: e.path, folder: target });
        close();
        toast(t("moved", { where: loc(target) }), "success");
        await reload();
      } catch (err) {
        ok.disabled = false;
        toast(errText(err.message), "error");
      }
    });
    box.append(
      modalHeader(t("move.title", { title: e.title }), close),
      el("div", { class: "kb-pick-list kb-move-list" }, rows),
      el("div", { class: "kb-modal-foot kb-pick-foot" }, [
        el("button", { class: "kb-btn kb-btn-ghost", type: "button", text: t("cancel"), onclick: close }),
        ok,
      ]),
    );
    document.body.appendChild(overlay);
  }

  async function removeEntry(e) {
    if (!(await confirmBox(t("confirm.delete", { title: e.title })))) return;
    try {
      await call("DELETE", `/entry?path=${q(e.path)}`);
      toast(t("deleted"), "success");
      await reload();
    } catch (err) { toast(err.message, "error"); }
  }

  // ── Add data source ────────────────────────────────────────────────────
  let openMenu = null;
  let openMenuBtn = null;
  function closeMenus() {
    if (openMenu) { openMenu.remove(); openMenu = null; }
    if (openMenuBtn) { openMenuBtn.classList.remove("is-open"); openMenuBtn = null; }
  }
  document.addEventListener("click", closeMenus);
  document.addEventListener("keydown", (e) => { if (e.key === "Escape") closeMenus(); });

  function addSourceButton() {
    // Busy state lives inside the button so the list below never shifts.
    // Disabled until a root folder is open: every document lives in one.
    const off = !!state.busy || !(state.data && canAdd());
    const btn = el("button", { class: "kb-btn kb-btn-primary", type: "button", disabled: off, "aria-busy": state.busy ? "true" : null,
      title: state.data && !canAdd() && !state.busy ? t("add.needRoot") : null },
      state.busy
        ? [el("span", { class: "kb-spinner kb-spinner-on-accent" }), state.busy]
        : [svg("plus", null, 15), t("btn.add"), svg("chevron", "kb-chevron", 14)]);
    const holder = el("div", { class: "kb-menu-holder" }, [btn]);
    btn.addEventListener("click", (ev) => {
      ev.stopPropagation();
      if (openMenu) { closeMenus(); return; }
      const item = (icon, label, desc, fn) => el("button", {
        type: "button", class: "kb-menu-item",
        onclick: () => { closeMenus(); fn(); },
      }, [
        el("span", { class: "kb-menu-icon" }, [svg(icon, null, 16)]),
        el("span", { class: "kb-menu-text" }, [
          el("span", { class: "kb-menu-label", text: label }),
          el("span", { class: "kb-menu-desc", text: desc }),
        ]),
      ]);
      openMenu = el("div", { class: "kb-menu" }, [
        item("upload", t("add.files"), t("add.files.desc"), pickFiles),
        item("folder", t("add.folder"), t("add.folder.desc"), pickFolder),
        item("mic", t("add.rec"), t("add.rec.desc"), startRecording),
      ]);
      openMenu.addEventListener("click", (e) => e.stopPropagation());
      openMenuBtn = btn;
      btn.classList.add("is-open");
      holder.appendChild(openMenu);
    });
    return holder;
  }

  function setBusy(text) {
    state.busy = text;
    renderPage();
  }

  function pickFiles() {
    const input = el("input", { type: "file", accept: ".md,.markdown,.txt,.pdf,.doc,.docx,.wps" });
    input.addEventListener("change", () => {
      const file = (input.files || [])[0];
      if (file) previewFile(file);
    });
    input.click();
  }

  // Single-file upload: convert first, let the user check / fix the text in
  // the host editor, and only save when they press Import. Cancel = discard.
  async function previewFile(file) {
    const folder = state.folder;
    setBusy(t("busy.preview"));
    const form = new FormData();
    form.append("file", file, file.name);
    let doc;
    try {
      doc = await call("POST", "/preview", form);
    } catch (e) {
      setBusy(null);
      showFailures([{ file: file.name, error: e.message }]);
      return;
    }
    setBusy(null);
    if (!window.CodeEditor) return;
    const aiAction = {
      label: t("preview.ai"),
      onClick: async ({ getContent, setContent, button }) => {
        const ov = document.getElementById("code-editor-overlay");
        const line = ov && ov.querySelector(".code-editor-status");
        const restore = line ? line.textContent : "";
        button.disabled = true;
        if (line) line.textContent = t("preview.aiBusy");
        try {
          const res = await call("POST", "/format", { text: getContent(), lang: isZh() ? "zh" : "en" });
          setContent(res.text);
          const msg = res.rewritten > 0 ? t("preview.aiDone", { n: res.rewritten })
            : res.failed > 0 ? t("preview.aiFailed")
            : res.rejected > 0 ? t("preview.aiRejected") : t("preview.aiKept");
          toast(msg, res.failed > 0 ? "error" : "success");
        } catch (e) {
          toast(errText(e.message), "error");
        } finally {
          button.disabled = false;
          if (line) line.textContent = restore;
        }
      },
    };
    window.CodeEditor.open({
      content: doc.body,
      title: t("preview.title", { title: doc.title }),
      filename: "entry.md",
      language: "markdown",
      actions: doc.parsed ? [aiAction] : [],
      onSave: async (body) => {
        await call("POST", "/entry", { folder, title: doc.title, source: doc.source, body });
        await reload();
        toast(t("done", { n: 1 }), "success");
      },
    });
    const overlay = document.getElementById("code-editor-overlay");
    const save = overlay && overlay.querySelector(".code-editor-save");
    if (save) save.textContent = t("preview.import");
    const status = overlay && overlay.querySelector(".code-editor-status");
    if (status) {
      const parts = [doc.parsed ? t("preview.parsed") : t("preview.hint")];
      if (doc.reflowed) parts.push(t("preview.reflowed"));
      parts.push(t("preview.where", { where: loc(folder) }));
      status.textContent = parts.join(" ");
    }
  }

  // Folder import: the browser's own folder picker reads the folder on the
  // user's machine (works for cloud deployments too). Supported files are
  // uploaded one by one and saved straight away, no per-file preview. The
  // picked folder lands inside the current one with its structure intact.
  const FOLDER_EXTS = /\.(md|markdown|txt|pdf|doc|docx|wps)$/i;
  const MAX_FOLDER_FILES = 500;

  function pickFolder() {
    const input = el("input", { type: "file", webkitdirectory: true, multiple: true });
    input.addEventListener("change", () => {
      const all = Array.from(input.files || []);
      if (all.length) previewFolder(all);
    });
    input.click();
  }

  // Path inside the picked folder (parts[0] is the folder itself) and the
  // knowledge-base folder the file goes to: <current>/<picked>/<sub>/….
  function folderItem(f, base) {
    const parts = (f.webkitRelativePath || f.name).split("/");
    return { file: f, rel: parts.join("/"), folder: [base, ...parts.slice(0, -1)].filter(Boolean).join("/") };
  }

  // Show what will be imported; nothing is uploaded until the user confirms.
  function previewFolder(all) {
    const base = state.folder;
    const items = all.filter((f) => {
      const parts = (f.webkitRelativePath || f.name).split("/");
      return FOLDER_EXTS.test(f.name) && !parts.some((p) => p.startsWith("."));
    }).map((f) => folderItem(f, base)).sort((a, b) => byName(a.rel, b.rel));
    if (!items.length) { toast(errText("no supported files in this folder"), "error"); return; }
    if (items.length > MAX_FOLDER_FILES) { toast(errText("too many files"), "error"); return; }

    const { overlay, box, close } = modal();
    const picked = new Set(items);
    const go = el("button", { class: "kb-btn kb-btn-primary", type: "button" });
    const sync = () => {
      go.textContent = t("folder.start", { n: picked.size });
      go.disabled = picked.size === 0;
    };
    const rows = items.map((it) => {
      const cb = el("input", { type: "checkbox", checked: true });
      cb.addEventListener("change", () => { if (cb.checked) picked.add(it); else picked.delete(it); sync(); });
      return el("label", { class: "kb-pick" }, [
        cb,
        el("span", { class: "kb-pick-name", text: it.rel, title: it.rel }),
      ]);
    });
    const skipped = all.length - items.length;
    go.addEventListener("click", () => {
      const chosen = items.filter((it) => picked.has(it));
      close();
      importFolder(chosen, [base, (all[0].webkitRelativePath || "").split("/")[0]].filter(Boolean).join("/"));
    });
    sync();
    box.append(
      modalHeader(t("folder.title"), close),
      el("p", { class: "kb-pick-hint", text: t("folder.hint", { n: items.length, where: loc(base) }) + (skipped ? " " + t("folder.skipped", { n: skipped }) : "") }),
      el("div", { class: "kb-pick-list" }, rows),
      el("div", { class: "kb-modal-foot kb-pick-foot" }, [
        el("button", { class: "kb-btn kb-btn-ghost", type: "button", text: t("cancel"), onclick: close }),
        go,
      ]),
    );
    document.body.appendChild(overlay);
  }

  // `top` = the imported folder's new location; shown once the import ends.
  async function importFolder(items, top) {
    let ok = 0;
    let parsed = false;
    const failed = [];
    for (let i = 0; i < items.length; i++) {
      const { file: f, rel, folder } = items[i];
      setBusy(t("busy.folder", { i: i + 1, n: items.length }));
      const form = new FormData();
      form.append("file", f, f.name);
      form.append("folder", folder);
      try {
        await call("POST", "/upload", form);
        ok += 1;
        if (!/\.(md|markdown|txt)$/i.test(f.name)) parsed = true;
      } catch (e) {
        failed.push({ file: rel, error: e.message });
      }
    }
    state.busy = null;
    if (ok && top) {
      state.folder = top;
      state.filter = "";
    }
    await reload();
    if (ok) toast(t("done", { n: ok }) + (parsed ? " " + t("done.parsed") : ""), "success");
    if (failed.length) showFailures(failed);
  }

  function showFailures(failed) {
    const { overlay, box, close } = modal("kb-modal-sm");
    const ok = el("button", { class: "kb-btn kb-btn-primary", type: "button", text: t("failed.ok"), onclick: close });
    box.append(
      modalHeader(t("failed.title", { n: failed.length }), close),
      el("div", { class: "kb-fail-list" }, failed.map((f) => el("div", { class: "kb-fail" }, [
        el("div", { class: "kb-fail-file", text: f.file }),
        el("div", { class: "kb-fail-err", text: errText(f.error) }),
      ]))),
      el("div", { class: "kb-modal-foot" }, [ok]),
    );
    document.body.appendChild(overlay);
  }

  // ── Record audio ───────────────────────────────────────────────────────
  // Speech is cut into sentences on the client (VAD in /lib/audio-recorder.js)
  // and each sentence is transcribed by the server while the user keeps
  // talking, so captions appear as they speak. Nothing is saved until the user
  // reviews the text, optionally has the model tidy it up, and picks a folder.
  const REC_SUMMARY_MAX = 20000;

  function startRecording() {
    const ar = window.Clacky && Clacky.AudioRecorder;
    if (!ar) { toast(t("rec.unsupported"), "error"); return; }
    if (!ar.secure()) { toast(t("rec.sec"), "error"); return; }
    if (!ar.supported()) { toast(t("rec.unsupported"), "error"); return; }
    openRecorder(ar);
  }

  function openRecorder(ar) {
    const base = state.folder || "";
    const startedAt = Date.now();
    const lines = [];
    let handle = null;
    let timer = null;
    let stopped = false;
    let closed = false;
    let fatal = false;
    let inFlight = 0;
    let rawText = null;

    const m = modal("kb-modal-rec", () => {
      closed = true;
      if (handle) handle.stop();
      if (timer) clearInterval(timer);
    }, { dismissable: false });
    const { box } = m;

    const dot = el("span", { class: "kb-rec-dot" });
    const statusEl = el("span", { class: "kb-rec-state", text: t("rec.starting") });
    const clock = el("span", { class: "kb-rec-time", text: "00:00" });
    const bar = el("span", { class: "kb-rec-bar" });
    const linesEl = el("div", { class: "kb-rec-lines" });
    const empty = el("div", { class: "kb-rec-empty", text: t("rec.empty") });
    linesEl.appendChild(empty);
    const stopBtn = el("button", { class: "kb-btn kb-btn-primary", type: "button", disabled: true, text: t("rec.stop") });

    box.replaceChildren(
      modalHeader(t("rec.title"), () => m.close()),
      el("div", { class: "kb-rec-status" }, [
        dot, statusEl, clock,
        el("span", { class: "kb-rec-meter" }, [bar]),
      ]),
      linesEl,
      el("p", { class: "kb-rec-hint", text: t("rec.hint") }),
      el("div", { class: "kb-modal-foot kb-pick-foot" }, [stopBtn]),
    );
    document.body.appendChild(m.overlay);

    stopBtn.addEventListener("click", stopRecording);

    ar.start({ onSegment: onSegment, onLevel: onLevel }).then((h) => {
      handle = h;
      if (stopped || closed) { h.stop(); return; }
      dot.classList.add("is-live");
      statusEl.textContent = t("rec.listening");
      stopBtn.disabled = false;
      timer = setInterval(() => {
        const s = Math.floor((Date.now() - startedAt) / 1000);
        clock.textContent = `${String(Math.floor(s / 60)).padStart(2, "0")}:${String(s % 60).padStart(2, "0")}`;
      }, 500);
    }).catch((err) => {
      m.close();
      if (err.code === "insecure_context") toast(t("rec.sec"), "error");
      else if (err.name === "NotAllowedError" || err.name === "SecurityError") toast(t("rec.denied"), "error");
      else if (err.name === "NotFoundError" || err.name === "DevicesNotFoundError") toast(t("rec.noDevice"), "error");
      else toast(t("rec.unsupported"), "error");
    });

    function onLevel(rms) {
      bar.style.transform = `scaleX(${Math.min(1, Math.sqrt(rms) * 3).toFixed(3)})`;
    }

    function stopRecording() {
      if (stopped) return;
      stopped = true;
      stopBtn.disabled = true;
      statusEl.textContent = t("rec.wait");
      dot.classList.remove("is-live");
      bar.style.transform = "scaleX(0)";
      if (timer) { clearInterval(timer); timer = null; }
      if (handle) handle.stop();
      if (inFlight === 0) showConfirm();
    }

    async function onSegment(blob) {
      if (closed || fatal) return;
      inFlight += 1;
      if (empty.parentNode) empty.remove();

      const row = el("div", { class: "kb-rec-line is-pending" }, [el("span", { class: "kb-spinner" })]);
      const item = { row: row, text: "" };
      lines.push(item);
      linesEl.appendChild(row);
      linesEl.scrollTop = linesEl.scrollHeight;

      try {
        const payload = await ar.encode(blob);
        if (!payload) { drop(item); return; }
        const res = await call("POST", "/transcribe", payload);
        const text = (res.text || "").trim();
        if (!text) { drop(item); return; }
        item.text = text;
        row.classList.remove("is-pending");
        row.textContent = text;
      } catch (err) {
        if (err.type === "stt_not_configured") {
          fatal = true;
          drop(item);
          toast(t("rec.sttMissing"), "error");
          if (!stopped) stopRecording();
          return;
        }
        row.classList.remove("is-pending");
        row.classList.add("is-error");
        row.textContent = t("rec.segFailed");
      } finally {
        inFlight -= 1;
        if (closed) return;
        linesEl.scrollTop = linesEl.scrollHeight;
        if (stopped && inFlight === 0) showConfirm();
      }
    }

    function drop(item) {
      const i = lines.indexOf(item);
      if (i >= 0) lines.splice(i, 1);
      item.row.remove();
    }

    function showConfirm() {
      if (closed || box.querySelector(".kb-rec-form")) return;
      const raw = lines.map((l) => l.text).filter(Boolean).join("\n").trim();
      if (!raw) { m.close(); toast(t("rec.nothing"), "error"); return; }
      rawText = raw;

      const titleInput = el("input", { class: "form-input", type: "text", maxlength: "200",
        value: t("rec.defaultTitle", { time: fmtDate(new Date().toISOString()) }) });
      const folderSel = selectBox(
        [""].concat(folderOrder()).map((f) => ({ value: f, label: loc(f) })),
        base,
      );
      const ta = el("textarea", { class: "kb-rec-text form-input", rows: "12", spellcheck: "false" });
      ta.value = raw;

      const sumLabel = el("span", { text: t("rec.summarize") });
      const sumBtn = el("button", { class: "kb-btn kb-btn-ghost kb-btn-sm", type: "button" }, [svg("zap", null, 15), sumLabel]);
      const restoreBtn = el("button", { class: "kb-btn kb-btn-ghost kb-btn-sm", type: "button", text: t("rec.restore"), hidden: true });
      const saveBtn = el("button", { class: "kb-btn kb-btn-primary", type: "button", text: t("rec.save") });

      sumBtn.addEventListener("click", async () => {
        const body = ta.value.trim();
        if (!body) return;
        if (body.length > REC_SUMMARY_MAX) { toast(t("rec.tooLong", { n: REC_SUMMARY_MAX.toLocaleString() }), "error"); return; }
        sumBtn.disabled = true;
        const original = sumLabel.textContent;
        sumLabel.textContent = t("rec.summarizing");
        try {
          const res = await call("POST", "/summarize", { text: body, lang: isZh() ? "zh" : "en" });
          if (!rawText) rawText = body;
          ta.value = res.text;
          restoreBtn.hidden = false;
          toast(t("rec.summarized"), "success");
        } catch (err) {
          toast(err.type === "llm_not_configured" ? t("rec.llmMissing") : t("rec.sumFailed", { msg: errText(err.message) }), "error");
        } finally {
          sumBtn.disabled = false;
          sumLabel.textContent = original;
        }
      });

      restoreBtn.addEventListener("click", () => {
        if (!rawText) return;
        ta.value = rawText;
        restoreBtn.hidden = true;
      });

      saveBtn.addEventListener("click", async () => {
        const body = ta.value.trim();
        if (!body) { toast(t("rec.nothing"), "error"); return; }
        saveBtn.disabled = true;
        try {
          await call("POST", "/entry", {
            folder: folderSel.select.value,
            title: titleInput.value.trim() || t("rec.defaultTitle", { time: fmtDate(new Date().toISOString()) }),
            source: t("rec.source"),
            body,
          });
          m.close();
          toast(t("done", { n: 1 }), "success");
          await reload();
        } catch (err) {
          saveBtn.disabled = false;
          toast(errText(err.message), "error");
        }
      });

      box.replaceChildren(
        modalHeader(t("rec.confirmTitle"), () => m.close()),
        el("div", { class: "kb-rec-form" }, [
          el("label", { class: "form-group" }, [el("span", { class: "form-label", text: t("rec.fieldTitle") }), titleInput]),
          el("label", { class: "form-group" }, [el("span", { class: "form-label", text: t("rec.fieldFolder") }), folderSel.wrapper]),
          el("label", { class: "form-group kb-rec-body" }, [el("span", { class: "form-label", text: t("rec.fieldBody") }), ta]),
          el("div", { class: "kb-rec-tools" }, [sumBtn, restoreBtn]),
        ]),
        el("div", { class: "kb-modal-foot kb-pick-foot" }, [
          el("button", { class: "kb-btn kb-btn-ghost", type: "button", text: t("cancel"), onclick: () => m.close() }),
          saveBtn,
        ]),
      );
      ta.focus();
    }
  }

  // ── Edit (host Markdown editor: source + live preview) ─────────────────
  async function openEntry(path) {
    let entry;
    try {
      entry = (await call("GET", `/entry?path=${q(path)}`)).entry;
    } catch (e) {
      toast(t("loadFailed", { msg: e.message }), "error");
      return;
    }
    if (!window.CodeEditor) return;
    window.CodeEditor.open({
      content: entry.body,
      title: entry.title,
      filename: "entry.md",
      language: "markdown",
      onSave: async (body) => {
        await call("POST", "/entry", {
          path: entry.path, title: entry.title, source: entry.source, body,
        });
        toast(t("saved"), "success");
        await reload();
      },
    });
  }

  // ── Modal helpers ──────────────────────────────────────────────────────
  // Dialogs in the order they were opened. Escape belongs to the top-most one
  // only: every dialog listens on document, and one keydown reaches all of
  // those listeners in registration order — the dialog underneath first — even
  // when a handler stops propagation, which does not mute the other listeners
  // on the same node.
  const dialogs = [];
  const isTopDialog = (close) => dialogs[dialogs.length - 1] === close;

  function modal(extraClass, onClose, options) {
    const dismissable = !(options && options.dismissable === false);
    const box = el("div", { class: "kb-modal " + (extraClass || ""), role: "dialog", "aria-modal": "true" });
    const overlay = el("div", { class: "modal-overlay kb-overlay" }, [box]);
    const onKey = (e) => { if (e.key === "Escape" && isTopDialog(close)) close(); };
    function close() {
      // Portalled dropdowns are children of <body>, so removing the overlay
      // does not take them with it.
      if (window.CustomSelect && window.CustomSelect.closeAll) window.CustomSelect.closeAll();
      overlay.remove();
      document.removeEventListener("keydown", onKey);
      const at = dialogs.indexOf(close);
      if (at >= 0) dialogs.splice(at, 1);
      if (onClose) onClose();
    }
    dialogs.push(close);
    if (dismissable) {
      overlay.addEventListener("mousedown", (e) => { if (e.target === overlay) close(); });
      document.addEventListener("keydown", onKey);
    }
    return { overlay, box, close };
  }

  function modalHeader(title, close) {
    return el("div", { class: "kb-modal-head" }, [
      el("h3", { class: "kb-modal-title", text: title }),
      el("button", { type: "button", class: "modal-close-btn", "aria-label": t("close"), onclick: close }),
    ]);
  }

  // Shared dropdown (components/custom-select.js): a native <select> cannot be
  // themed to match the panel. Lives under <body> while open so the modal's
  // own scroll container cannot clip it.
  function selectBox(items, selected, onSelect) {
    const wrapper = el("div", { class: "custom-select-wrapper kb-select" });
    const trigger = el("div", { class: "custom-select-trigger", tabindex: "0" }, [
      el("span", { class: "custom-select-value" }),
      svg("chevron", "custom-select-arrow", 14),
    ]);
    const dropdown = el("div", { class: "custom-select-dropdown" });
    items.forEach((item) => {
      dropdown.appendChild(el("div", {
        class: "custom-select-option" + (item.value === selected ? " selected" : ""),
        "data-value": item.value,
        "data-label": item.label,
        text: item.label,
      }));
    });
    wrapper.append(trigger, dropdown);
    const select = CustomSelect.init({ trigger, dropdown, portal: true, onSelect });
    // Pass the label explicitly: setValue otherwise looks the option up with an
    // attribute selector built from the raw value, which never matches the
    // "\u0000" key used for unanswered questions.
    const picked = items.find((item) => item.value === selected);
    select.setValue(selected, picked ? picked.label : selected);
    return { wrapper, select };
  }

  // ── Settings ───────────────────────────────────────────────────────────
  // Two switches: "Allow every tool" is on by default (full toolset);
  // turning it off pins the agent to kb_search / kb_read and, with the same
  // whitelist, drops memory, skills and base.md. "Suggest follow-up
  // questions" is off by default; turning it on lets the advisor extension
  // generate follow-up questions after each knowledge-base answer. That
  // extension does the work, so while it is disabled the switch is locked and
  // a hint links to its extension page. Stored as owner data on the server,
  // and applied to new sessions only.
  async function openSettings() {
    let allowAll;
    let followUp;
    let followUpAvailable;
    try {
      const settings = await call("GET", "/settings");
      allowAll = settings.allow_all_tools !== false;
      followUp = settings.follow_up_questions === true;
      followUpAvailable = settings.follow_up_available !== false;
    } catch (e) {
      toast(errText(e.message), "error");
      return;
    }

    const { overlay, box, close } = modal("kb-modal-sm");
    const desc = el("div", { class: "kb-set-desc", text: t("set.allTools.desc") });
    const followDesc = el("div", { class: "kb-set-desc", text: t("set.followUp.desc") });

    const switchButton = (checked, onChange, disabled) => {
      const btn = el("button", {
        type: "button", class: "kb-switch" + (checked ? " on" : "") + (disabled ? " disabled" : ""), role: "switch",
        "aria-checked": String(checked),
      }, [el("span", { class: "kb-switch-knob" })]);
      if (disabled) {
        btn.disabled = true;
        btn.setAttribute("aria-disabled", "true");
      }
      btn.addEventListener("click", () => {
        if (btn.disabled) return;
        const next = btn.getAttribute("aria-checked") !== "true";
        btn.classList.toggle("on", next);
        btn.setAttribute("aria-checked", String(next));
        onChange(next);
      });
      return btn;
    };

    const toggle = switchButton(allowAll, (v) => { allowAll = v; });
    const followToggle = switchButton(followUp, (v) => { followUp = v; }, !followUpAvailable);

    const save = el("button", { class: "kb-btn kb-btn-primary", type: "button", text: t("set.save") });
    save.addEventListener("click", async () => {
      save.disabled = true;
      try {
        await call("POST", "/settings", { allow_all_tools: allowAll, follow_up_questions: followUp });
        close();
        toast(t("set.saved"), "success");
      } catch (e) {
        save.disabled = false;
        toast(errText(e.message), "error");
      }
    });

    box.append(
      modalHeader(t("set.title"), close),
      el("div", { class: "kb-set-row" }, [
        el("div", { class: "kb-set-text" }, [
          el("div", { class: "kb-set-name", text: t("set.allTools") }),
          desc,
        ]),
        toggle,
      ]),
      el("div", { class: "kb-set-row" }, [
        el("div", { class: "kb-set-text" }, [
          el("div", { class: "kb-set-name", text: t("set.followUp") }),
          followDesc,
          ...(followUpAvailable ? [] : [
            el("div", { class: "kb-set-desc kb-set-disabled", text: t("set.followUp.unavailable") }),
            el("button", {
              type: "button", class: "kb-link-btn", text: t("set.followUp.goExt"),
              onclick: () => {
                close();
                location.hash = "#extensions/advisor";
              },
            }),
          ]),
        ]),
        followToggle,
      ]),
      el("div", { class: "kb-modal-foot" }, [save]),
    );
    document.body.appendChild(overlay);
  }

  // ── Recall test ────────────────────────────────────────────────────────
  function openRecall() {
    const { overlay, box, close } = modal("kb-modal-recall");
    const input = el("input", { class: "kb-recall-input", type: "search", placeholder: t("recall.ph"), value: state.lastQuery });
    const btn = el("button", { class: "kb-btn kb-btn-primary", type: "submit", disabled: !state.lastQuery.trim() },
      [svg("zap", null, 15), t("recall.btn")]);

    // Recent searches: dropped under the field, opened by the clock button or
    // by clicking into the field — not by the focus we do on open, which would
    // cover the results the user just asked for.
    const menu = el("div", { class: "kb-recall-history" });
    let open = false;
    const hide = () => { open = false; menu.classList.remove("open"); };
    const show = () => {
      const list = loadHistory();
      if (!list.length) return;
      menu.replaceChildren(
        el("div", { class: "kb-recall-hist-head" }, [
          el("span", { text: t("recall.history") }),
          el("button", {
            type: "button", class: "kb-recall-hist-clear", text: t("recall.history.clear"),
            onclick: (ev) => { ev.preventDefault(); saveHistory([]); hide(); },
          }),
        ]),
        ...list.map((q) => el("button", {
          type: "button", class: "kb-recall-hist-item",
          onclick: (ev) => {
            ev.preventDefault();
            input.value = q;
            input.dispatchEvent(new Event("input"));
            hide();
            run();
          },
        }, [svg("history", "kb-recall-hist-icon", 15), el("span", { class: "kb-recall-hist-text", text: q })])),
      );
      open = true;
      menu.classList.add("open");
    };
    const histBtn = el("button", {
      type: "button", class: "kb-recall-hist-btn", "aria-label": t("recall.history"),
      "data-tooltip": t("recall.history"), "data-tooltip-pos": "bottom",
      onclick: (ev) => { ev.preventDefault(); ev.stopPropagation(); if (open) hide(); else show(); },
    }, [svg("history", null, 16)]);

    const field = el("div", { class: "kb-recall-field" }, [svg("search", "kb-recall-icon", 16), input, histBtn, menu]);
    const form = el("form", { class: "kb-recall-form" }, [field, btn]);
    const results = el("div", { class: "kb-recall-results" });

    // The set stays visible next to the search field: picking a question there
    // is the fastest way to ask "is this one still found", and without it the
    // set looked like it had been deleted whenever the search tab was open.
    const sideCount = el("span", { class: "kb-recall-side-count", text: "" });
    const sideList = el("div", { class: "kb-recall-side-list" });
    const side = el("aside", { class: "kb-recall-side" }, [
      el("div", { class: "kb-recall-side-head" }, [
        el("span", { class: "kb-recall-side-title", text: t("recall.cases") }), sideCount,
      ]),
      sideList,
    ]);

    const searchCol = el("div", { class: "kb-recall-col" }, [form, results]);
    const searchPane = el("div", { class: "kb-recall-pane is-split" }, [searchCol, side]);
    const casesPane = el("div", { class: "kb-recall-pane" });
    const body = el("div", { class: "kb-recall-body" }, [searchPane, casesPane]);

    let tab = "cases";
    const tabs = el("div", { class: "kb-recall-tabs" }, [
      ["cases", t("recall.tab.cases")],
      ["search", t("recall.tab.search")],
    ].map(([id, label]) => el("button", {
      type: "button", class: "kb-recall-tab", "data-tab": id, onclick: () => setTab(id),
    }, [el("span", { text: label })])));
    const setTab = (next) => {
      tab = next;
      [...tabs.children].forEach((b) => b.classList.toggle("active", b.dataset.tab === tab));
      searchPane.hidden = tab !== "search";
      casesPane.hidden = tab !== "cases";
    };
    box.append(modalHeader(t("recall.title"), close), tabs, body);
    setTab(tab);

    // Test question list: stored server-side next to kb.yml, so it survives a
    // different browser and ships with the knowledge folder. A case is
    // { q, expect[], must[], forbid[], type }; only q is required, and a case
    // with no expect is reported as "not graded" rather than failing.
    let cases = [];
    let casesError = "";
    let report = null;
    // Answer-level check, keyed by question index: recall proves the document
    // came back, not that the reply got the facts right. Runs in batches
    // because every question costs two model calls.
    let answerChecks = {};
    let answerRunning = false;
    let answerDone = 0;
    // "" | "wrong" | "error" — clicking the failure counters narrows the list
    // to the rows they count; clicking again restores every row.
    let answerFilter = "";
    let checkLabel = null;
    let checkIcon = null;
    // list | loading | report — the run replaces the list in place instead of
    // opening a second sheet on top of this one.
    let casesView = "list";

    const statusOf = (i) => {
      if (!report) return "";
      const row = report.results.find((r) => r.index === i);
      return row ? row.status : "";
    };

    function drawSide() {
      sideCount.textContent = cases.length ? String(cases.length) : "";
      if (!cases.length) {
        sideList.replaceChildren(el("div", { class: "kb-recall-side-empty", text: t("recall.cases.empty") }));
        return;
      }
      sideList.replaceChildren(...cases.map((c, i) => {
        const status = statusOf(i);
        return el("button", {
          type: "button", class: "kb-recall-side-item", title: c.q,
          onclick: () => {
            input.value = c.q;
            input.dispatchEvent(new Event("input"));
            hide();
            run();
          },
        }, [
          el("span", { class: "kb-case-dot" + (status ? " kb-case-dot-" + status : "") }),
          el("span", { class: "kb-recall-side-text", text: c.q }),
        ]);
      }));
    }

    function drawCases() {
      drawSide();
      if (casesView === "loading") {
        casesPane.replaceChildren(el("div", { class: "kb-report-loading" }, [
          el("span", { class: "kb-spinner" }), el("span", { text: t("recall.cases.running") }),
        ]));
        return;
      }
      if (casesView === "report" && report) {
        casesPane.replaceChildren(reportView());
        return;
      }

      // This pane answers one question — "does the set still pass" — so it
      // holds the run button and the report, nothing else. The questions
      // themselves are edited in their own sheet, reached from here and from
      // the sidebar next to the search field.
      const tools = el("div", { class: "kb-cases-tools" }, [
        el("span", { class: "kb-spacer" }),
        el("button", { type: "button", class: "kb-btn kb-btn-sm kb-btn-ghost", onclick: openCases },
          [svg("file", null, 14), el("span", { text: t("recall.cases.manage") })]),
        cases.length ? el("button", { type: "button", class: "kb-btn kb-btn-sm kb-btn-primary", onclick: runAll },
          [svg("zap", null, 14), el("span", { text: t("recall.cases.run") })]) : null,
      ]);

      const nodes = [tools];
      if (casesError) nodes.push(el("div", { class: "kb-cases-err", text: casesError }));
      nodes.push(el("div", { class: "kb-cases-empty" }, [
        el("div", { class: "kb-cases-empty-icon" }, [svg("flask", null, 28)]),
        el("div", { class: "kb-cases-empty-title", text: cases.length ? t("recall.run.ready") : t("recall.cases.empty") }),
        el("div", { class: "kb-cases-empty-sub", text: cases.length ? t("recall.run.ready.sub", { n: cases.length }) : t("recall.cases.empty.sub") }),
      ]));
      casesPane.replaceChildren(...nodes);
    }

    // The questions are edited in their own sheet: a list you click to change,
    // with delete always visible, because on this screen deleting is a normal
    // thing to do rather than a hover-only surprise.
    let redrawCases = null;

    function caseRow(c, i) {
      return el("div", { class: "kb-case" }, [
        el("button", { type: "button", class: "kb-case-q", title: c.q, onclick: () => openEditor(i) }, [
          el("span", { class: "kb-case-text", text: c.q }),
          (c.expect || []).length ? null : el("span", { class: "kb-case-flag", text: t("recall.report.unchecked") }),
        ]),
        el("button", {
          type: "button", class: "kb-case-edit",
          "aria-label": t("recall.cases.edit"), "data-tooltip": t("recall.cases.edit"), "data-tooltip-pos": "bottom",
          onclick: () => openEditor(i),
        }, [svg("pencil", null, 13)]),
        el("button", {
          type: "button", class: "kb-case-del",
          "aria-label": t("recall.cases.del"), "data-tooltip": t("recall.cases.del"), "data-tooltip-pos": "bottom",
          onclick: () => removeCase(i),
        }, [svg("trash", null, 14)]),
      ]);
    }

    async function removeCase(i) {
      if (!(await confirmBox(t("recall.cases.confirmDel")))) return;
      persistCases(cases.filter((_, j) => j !== i), t("recall.cases.deleted"));
    }

    // 74 questions is past the point where scrolling finds the one you mean,
    // so the list filters as you type. Rows keep their original index, or a
    // filtered row would edit and delete the wrong question.
    const matchCases = (list, query) => {
      const q = String(query || "").trim().toLowerCase();
      const rows = list.map((c, i) => [c, i]);
      return q ? rows.filter(([c]) => String((c && c.q) || "").toLowerCase().includes(q)) : rows;
    };

    function openCases() {
      const { box, close } = overlaySheet("kb-modal-cases");
      const count = el("span", { class: "kb-cases-note" });
      const list = el("div", { class: "kb-cases-list" });
      const search = el("input", {
        type: "search", class: "kb-cases-search", placeholder: t("recall.cases.search.ph"),
        "aria-label": t("recall.cases.search.ph"),
      });
      const tools = el("div", { class: "kb-cases-tools" }, [
        count,
        el("span", { class: "kb-spacer" }),
        el("button", { type: "button", class: "kb-btn kb-btn-sm kb-btn-primary", onclick: () => openEditor(-1) },
          [svg("plus", null, 14), el("span", { text: t("recall.cases.add") })]),
      ]);

      let query = "";
      const draw = (opts) => {
        if (!list.isConnected) { redrawCases = null; return; }
        const keep = list.scrollTop;
        const rows = matchCases(cases, query);
        const filtering = query.trim() !== "";
        count.textContent = !cases.length ? ""
          : filtering ? t("recall.cases.found", { n: rows.length, total: cases.length })
            : t("recall.cases.count", { n: cases.length });
        list.replaceChildren(...(rows.length ? rows.map(([c, i]) => caseRow(c, i)) : [
          el("div", { class: "kb-cases-empty" }, [
            el("div", { class: "kb-cases-empty-icon" }, [svg("flask", null, 28)]),
            el("div", { class: "kb-cases-empty-title", text: filtering ? t("recall.cases.noMatch") : t("recall.cases.empty") }),
            filtering ? null : el("div", { class: "kb-cases-empty-sub", text: t("recall.cases.empty.sub") }),
          ]),
        ]));
        list.scrollTop = filtering ? 0 : (opts && opts.toEnd ? list.scrollHeight : keep);
      };
      search.addEventListener("input", () => { query = search.value; draw(); });
      redrawCases = draw;
      box.append(modalHeader(t("recall.cases"), close), tools, search, list);
      draw();
    }

    async function loadCases() {
      try {
        cases = (await call("GET", "/cases")).cases || [];
        casesError = "";
      } catch (e) {
        cases = [];
        casesError = e.message;
      }
      drawCases();
    }

    async function persistCases(next, okMsg) {
      const grew = next.length > cases.length;
      try {
        cases = (await call("POST", "/cases", { cases: next })).cases || [];
        casesError = "";
        report = null;
        answerChecks = {};
        casesView = "list";
        if (okMsg) toast(okMsg, "success");
        drawCases();
        // New questions are appended at the bottom, which is off-screen once
        // the list is long; a delete must not jump back to the top either.
        if (redrawCases) redrawCases({ toEnd: grew });
      } catch (e) {
        const cap = /at most (\d+) test questions/.exec(e.message);
        toast(cap ? t("recall.cases.full", { n: cap[1] }) : t("loadFailed", { msg: e.message }), "error");
        drawCases();
      }
    }

    // A nested sheet would fight the dialog underneath for Escape (all of them
    // listen on document), so this one listens in the capture phase and stops
    // the event before the outer modal sees it. Of stacked sheets only the top
    // one reacts.
    function overlaySheet(extraClass) {
      const overlay = el("div", { class: "modal-overlay kb-overlay" });
      const box = el("div", { class: "kb-modal " + extraClass, role: "dialog", "aria-modal": "true" });
      overlay.appendChild(box);
      const onKey = (ev) => {
        if (ev.key !== "Escape" || !isTopDialog(close)) return;
        ev.preventDefault();
        ev.stopPropagation();
        close();
      };
      const close = () => {
        overlay.remove();
        document.removeEventListener("keydown", onKey, true);
        const at = dialogs.indexOf(close);
        if (at >= 0) dialogs.splice(at, 1);
      };
      dialogs.push(close);
      document.addEventListener("keydown", onKey, true);
      overlay.addEventListener("mousedown", (ev) => { if (ev.target === overlay) close(); });
      document.body.appendChild(overlay);
      return { box, close };
    }

    const splitTerms = (raw) => String(raw || "").split(/[\n,，、;；]+/).map((s) => s.trim()).filter(Boolean);
    const splitLines = (raw) => String(raw || "").split("\n").map((s) => s.trim()).filter(Boolean);

    function openEditor(index) {
      const isNew = index < 0;
      const item = isNew ? { q: "" } : cases[index];
      const { box, close } = overlaySheet("kb-modal-case");

      const picked = (item.expect || []).slice();

      const qField = el("input", { type: "text", class: "kb-field-input", maxlength: 300 });
      qField.value = item.q || "";
      qField.placeholder = t("recall.edit.q.ph");

      const intro = el("div", { class: "kb-field-intro", text: t("recall.edit.intro") });

      // Documents are picked from the knowledge base by title: nobody knows
      // that the answer to a question lives at 振成楼/振成楼概况.md, and typing
      // a path by hand was the main reason this form read as gibberish.
      const pickedBox = el("div", { class: "kb-src-selected" });
      const searchField = el("input", { type: "search", class: "kb-src-search" });
      searchField.placeholder = t("recall.edit.expect.search");
      const listBox = el("div", { class: "kb-src-list" });
      const picker = el("div", { class: "kb-src" }, [pickedBox, searchField, listBox]);

      const entries = () => (state.data && state.data.entries) || [];
      const entryFor = (v) => entries().find((e) => e.path === v || e.id === v || e.title === v);

      const drawPicked = () => {
        if (!picked.length) {
          pickedBox.replaceChildren(el("span", { class: "kb-src-none", text: t("recall.edit.expect.none") }));
          return;
        }
        pickedBox.replaceChildren(...picked.map((v) => {
          const found = entryFor(v);
          return el("button", {
            type: "button", class: "kb-src-chip", title: found ? found.path : v,
            onclick: () => {
              picked.splice(picked.indexOf(v), 1);
              drawPicked();
              drawList();
            },
          }, [
            el("span", { class: "kb-src-chip-text", text: found ? found.title : v }),
            el("span", { class: "kb-src-chip-x", text: "×" }),
          ]);
        }));
      };

      // Long lists are capped at a couple hundred rows: the picker is a search
      // box first, and rendering thousands of buttons on every keystroke janks.
      const drawList = () => {
        const needle = searchField.value.trim().toLowerCase();
        const rows = entries().filter((e) => !needle
          || e.title.toLowerCase().includes(needle)
          || e.path.toLowerCase().includes(needle));
        if (!rows.length) {
          listBox.replaceChildren(el("div", { class: "kb-src-empty", text: t("recall.none") }));
          return;
        }
        listBox.replaceChildren(...rows.slice(0, 200).map((e) => {
          const on = picked.includes(e.path);
          return el("button", {
            type: "button", class: "kb-src-row" + (on ? " on" : ""),
            onclick: () => {
              const at = picked.indexOf(e.path);
              if (at >= 0) picked.splice(at, 1); else picked.push(e.path);
              drawPicked();
              drawList();
            },
          }, [
            el("span", { class: "kb-src-check" }, on ? [svg("check", null, 12)] : []),
            el("span", { class: "kb-src-title", text: e.title }),
            e.folder ? el("span", { class: "kb-src-folder", text: loc(e.folder) }) : null,
          ]);
        }));
      };

      searchField.addEventListener("input", drawList);

      const mustField = el("textarea", { class: "kb-field-area", rows: "2" });
      mustField.value = (item.must || []).join("\n");
      mustField.placeholder = t("recall.edit.must.ph");
      const forbidField = el("textarea", { class: "kb-field-area", rows: "2" });
      forbidField.value = (item.forbid || []).join("\n");
      forbidField.placeholder = t("recall.edit.forbid.ph");

      const fieldRow = (label, field, hint) => el("label", { class: "kb-field" }, [
        el("span", { class: "kb-field-label", text: label }),
        field,
        hint ? el("span", { class: "kb-field-hint", text: hint }) : null,
      ]);

      const advanced = el("details", { class: "kb-field-more" }, [
        el("summary", { class: "kb-field-more-sum", text: t("recall.edit.more") }),
        el("div", { class: "kb-field-more-body" }, [
          fieldRow(t("recall.edit.must"), mustField, t("recall.edit.must.hint")),
          fieldRow(t("recall.edit.forbid"), forbidField, t("recall.edit.forbid.hint")),
        ]),
      ]);
      // A saved question with grading rules opens expanded, so the rules cannot
      // be silently dropped by a user who never noticed they were folded away.
      if (mustField.value.trim() || forbidField.value.trim()) advanced.open = true;

      const save = el("button", { type: "button", class: "kb-btn kb-btn-primary", text: t("recall.edit.save") });
      save.addEventListener("click", () => {
        const q = qField.value.trim();
        if (!q) { qField.focus(); return; }
        if (cases.some((c, j) => j !== index && c.q === q)) { toast(t("recall.cases.dupe"), "info"); qField.focus(); return; }

        const next = { q };
        if (picked.length) next.expect = picked.slice();
        const must = splitTerms(mustField.value);
        if (must.length) next.must = must;
        const forbid = splitTerms(forbidField.value);
        if (forbid.length) next.forbid = forbid;

        close();
        const list = isNew ? [...cases, next] : cases.map((c, j) => (j === index ? next : c));
        persistCases(list, isNew ? t("recall.cases.added") : null);
      });

      box.append(
        modalHeader(isNew ? t("recall.edit.new") : t("recall.edit.title"), close),
        el("div", { class: "kb-modal-body" }, [
          intro,
          fieldRow(t("recall.edit.q"), qField),
          el("div", { class: "kb-field" }, [
            el("span", { class: "kb-field-label", text: t("recall.edit.expect") }),
            picker,
            el("span", { class: "kb-field-hint", text: t("recall.edit.expect.hint") }),
          ]),
          advanced,
        ]),
        el("div", { class: "kb-modal-foot" }, [save]),
      );

      drawPicked();
      if (entries().length) {
        drawList();
      } else {
        listBox.replaceChildren(el("div", { class: "kb-src-empty" }, [el("span", { class: "kb-spinner" })]));
        call("GET", "/entries")
          .then((data) => { state.data = data; drawPicked(); drawList(); })
          .catch((e) => listBox.replaceChildren(el("div", { class: "kb-src-empty", text: e.message })));
      }
      setTimeout(() => qField.focus(), 0);
    }


    function runAll() {
      if (!cases.length || casesView === "loading") return;
      exec();
    }

    async function exec() {
      if (casesView === "loading") return;
      casesView = "loading";
      answerChecks = {};
      answerDone = 0;
      drawCases();
      try {
        report = await call("POST", "/cases/run", {});
        casesView = "report";
      } catch (e) {
        casesView = report ? "report" : "list";
        toast(t("loadFailed", { msg: e.message }), "error");
      }
      drawCases();
    }

    // The report replaces the question list inside the same tab: opening a
    // second sheet on top of the panel made "run" and "see the result" feel
    // like two unrelated features.
    function reportView() {
      const back = el("button", {
        type: "button", class: "kb-btn kb-btn-sm kb-btn-ghost",
        onclick: () => { casesView = "list"; drawCases(); },
      }, [svg("arrowLeft", null, 14), el("span", { text: t("recall.report.back") })]);
      const rerun = el("button", { type: "button", class: "kb-btn kb-btn-sm kb-btn-ghost", onclick: () => exec() },
        [svg("zap", null, 14), el("span", { text: t("recall.report.rerun") })]);
      // Only offered when at least one question carries a rule — without one
      // the model call would just burn tokens to print prose nobody grades.
      const gradable = cases.some((c) => (c.must || []).length || (c.forbid || []).length);
      checkLabel = el("span", {
        text: answerRunning
          ? t("recall.answer.running", { done: answerDone, total: gradableCount() })
          : t("recall.answer.check"),
      });
      checkIcon = answerRunning ? el("span", { class: "kb-spinner" }) : svg("target", null, 14);
      const check = gradable
        ? el("button", {
            type: "button", class: "kb-btn kb-btn-sm kb-btn-ghost", title: t("recall.answer.hint"),
            onclick: () => runAnswerCheck(),
          }, [checkIcon, checkLabel])
        : null;
      return el("div", { class: "kb-report-view" }, [
        el("div", { class: "kb-cases-tools" }, [back, el("span", { class: "kb-spacer" }), check, rerun]),
        el("div", { class: "kb-report-scroll" }, [buildReport()]),
      ]);
    }

    const gradableIndexes = () => cases
      .map((c, i) => ((c.must || []).length || (c.forbid || []).length ? i : -1))
      .filter((i) => i >= 0);
    const gradableCount = () => gradableIndexes().length;

    // A target icon is radially symmetric, so rotating it would read as frozen.
    // Swap in the spinner while batches are in flight instead.
    function setCheckBusy(busy) {
      if (!checkIcon) return;
      const next = busy ? el("span", { class: "kb-spinner" }) : svg("target", null, 14);
      checkIcon.replaceWith(next);
      checkIcon = next;
    }

    // Two model calls per question, so the panel sends small batches: the reply
    // arrives before any proxy times the request out, and the counter moves
    // while the user is still watching.
    async function runAnswerCheck() {
      if (answerRunning || !report) return;
      const targets = gradableIndexes();
      if (!targets.length) return;
      answerRunning = true;
      answerDone = 0;
      answerChecks = {};
      setCheckBusy(true);
      if (checkLabel) checkLabel.textContent = t("recall.answer.running", { done: 0, total: targets.length });
      try {
        for (let p = 0; p < targets.length; p += 5) {
          const batch = targets.slice(p, p + 5);
          const data = await call("POST", "/cases/grade", { indexes: batch });
          (data.results || []).forEach((r) => { answerChecks[r.index] = r; });
          answerDone += batch.length;
          if (checkLabel) checkLabel.textContent = t("recall.answer.running", { done: answerDone, total: targets.length });
        }
      } catch (e) {
        toast(t("loadFailed", { msg: e.message }), "error");
      }
      answerRunning = false;
      drawCases();
    }

    // Truncating the ISO stamp to the minute keeps it readable without pulling
    // in the panel's locale machinery.
    function fmtTime(iso) {
      const d = new Date(iso);
      if (isNaN(d.getTime())) return String(iso || "");
      const p = (n) => (n < 10 ? "0" + n : String(n));
      return p(d.getFullYear()) + "-" + p(d.getMonth() + 1) + "-" + p(d.getDate()) + " " + p(d.getHours()) + ":" + p(d.getMinutes());
    }

    function buildReport() {
      const r = report;
      // Recall and grading answer two different questions — did anything come
      // back, and was it the right thing — so they read as two groups instead
      // of one flat strip of four numbers that could not be added up.
      const kv = (kind, n) => el("span", { class: "kb-report-kv kb-report-kv-" + kind + (n ? "" : " is-zero") }, [
        el("span", { class: "kb-report-kv-num", text: String(n) }),
        el("span", { class: "kb-report-kv-label", text: t("recall.report." + kind) }),
      ]);

      const visible = visibleResults(r.results);
      const rows = visible.map((row) => {
        const detail = el("div", { class: "kb-report-hits" });
        const check = answerChecks[row.index];
        let open = false;
        const line = el("button", {
          type: "button", class: "kb-report-row kb-report-row-" + row.status,
          onclick: () => {
            open = !open;
            line.classList.toggle("open", open);
            detail.classList.toggle("open", open);
            if (!open) { detail.replaceChildren(); return; }
            const hits = row.hits.length
              ? row.hits.map((h) => el("div", { class: "kb-report-hit" }, [
                  el("span", { class: "kb-report-hit-score", text: h.score.toFixed(2) }),
                  el("span", { class: "kb-report-hit-title", text: h.title }),
                  el("span", { class: "kb-report-hit-path", text: h.path }),
                ]))
              : [el("div", { class: "kb-report-hit", text: t("recall.none") })];
            detail.replaceChildren(...hits, ...(check && check.verdict !== "unchecked" ? [answerBlock(check)] : []));
          },
        }, [
          el("span", { class: "kb-case-dot kb-case-dot-" + (row.hits.length ? row.status : "nohit") }),
          el("span", { class: "kb-report-q", text: row.q, title: row.q }),
          row.hits.length === 0
            ? el("span", { class: "kb-report-tag", text: t("recall.report.nohit") })
            : row.status === "miss"
              ? el("span", { class: "kb-report-missing", text: t("recall.report.missing", { list: row.missing.join("、") }) })
              : row.status === "unchecked"
                ? el("span", { class: "kb-report-tag", text: t("recall.report.unchecked") })
                : null,
          check && check.verdict !== "unchecked"
            ? el("span", { class: "kb-report-tag kb-report-tag-" + check.verdict, text: t("recall.answer." + check.verdict) })
            : null,
          el("span", { class: "kb-report-toggle" }, [svg("chevron", null, 14)]),
        ]);
        return el("div", { class: "kb-report-item" }, [line, detail]);
      });

      return el("div", { class: "kb-report" }, [
        el("div", { class: "kb-report-sub", text: t("recall.report.at", { t: fmtTime(r.run_at), k: r.top_k }) }),
        el("div", { class: "kb-report-summary" }, [
          el("div", { class: "kb-report-group" }, [
            el("span", { class: "kb-report-group-head", text: t("recall.report.recall") }),
            kv("recalled", r.recalled),
            kv("nohit", r.no_hits),
          ]),
          r.recalled > 0
            ? el("div", { class: "kb-report-group" }, [
                el("span", { class: "kb-report-group-head", text: t("recall.report.grade") }),
                kv("pass", r.passed),
                kv("miss", r.missed),
                kv("unchecked", r.unchecked),
              ])
            : null,
        ]),
        // "Passed 0, no source 4" reads like a perfect score unless the gap is
        // spelled out, so the explanation sits above the list.
        r.unchecked > 0
          ? el("div", { class: "kb-report-note", text: t("recall.report.unchecked.tip", { n: r.unchecked }) })
          : null,
        answerSummary(),
        answerFilter
          ? el("button", {
              type: "button", class: "kb-report-filter",
              onclick: () => { answerFilter = ""; drawCases(); },
            }, [
              el("span", { text: t("recall.answer.filtered", { n: visible.length, list: t("recall.answer." + answerFilter) }) }),
              el("span", { class: "kb-report-filter-x", text: t("recall.answer.showAll") }),
            ])
          : null,
        // "All graded questions passed" has to cover the answer check too:
        // recall being clean says nothing about the four replies that missed.
        r.missed === 0 && r.passed > 0 && answerClean() ? el("div", { class: "kb-report-ok", text: t("recall.report.none") }) : null,
        el("div", { class: "kb-report-list" }, rows),
      ]);
    }

    // Rows the current filter keeps. A row only has a verdict once the answer
    // check has touched it, so filtered-out rows never become empty by accident.
    const visibleResults = (results) => !answerFilter
      ? results
      : results.filter((row) => {
          const c = answerChecks[row.index];
          return !!c && c.verdict === answerFilter;
        });

    // Every answer check that ran came back correct. An empty map counts as
    // clean, so a report with recall grading only keeps its old wording.
    const answerClean = () => Object.keys(answerChecks).every((k) => answerChecks[k].verdict === "correct");

    // Its own line rather than a third pill group: recall and grading each sum
    // over a different base, and a third column on that strip would invite
    // adding numbers that do not belong together.
    function answerSummary() {
      const all = Object.keys(answerChecks).map((k) => answerChecks[k]);
      const checked = all.filter((c) => c.verdict === "correct" || c.verdict === "wrong");
      const failed = all.filter((c) => c.verdict === "error").length;
      if (!checked.length && !failed) return null;
      const ok = checked.filter((c) => c.verdict === "correct").length;
      const bad = checked.length - ok;
      // With 74 rows on screen, "the four that failed" is the only thing anyone
      // wants to open, so the failure counters double as filters.
      const chip = (style, labelKey, n, filter) => {
        const body = [
          el("span", { class: "kb-report-kv-num", text: String(n) }),
          el("span", { class: "kb-report-kv-label", text: t("recall.answer." + labelKey) }),
        ];
        const cls = "kb-report-kv kb-report-kv-" + style + (n ? "" : " is-zero");
        if (!n || !filter) return el("span", { class: cls }, body);
        const on = answerFilter === filter;
        return el("button", {
          type: "button", class: cls + " kb-report-kv-btn" + (on ? " is-active" : ""),
          "aria-pressed": on ? "true" : "false",
          title: t("recall.answer.filter", { list: t("recall.answer." + labelKey) }),
          onclick: () => { answerFilter = on ? "" : filter; drawCases(); },
        }, body);
      };
      return el("div", { class: "kb-report-answer-sum" }, [
        el("span", { class: "kb-report-group-head", text: t("recall.report.answer") }),
        chip("ok", "correct", ok, ""),
        chip("bad", "wrong", bad, "wrong"),
        // A failed model call is neither right nor wrong; leaving it out would
        // silently shrink the total the two counters are read against.
        failed ? chip("fail", "error", failed, "error") : null,
        bad === 0 && !failed ? el("span", { class: "kb-report-answer-none", text: t("recall.answer.none") }) : null,
      ]);
    }

    // Long replies would push the hit list off-screen, so the reply is capped
    // and the rules that fired are spelled out on their own line.
    function answerBlock(check) {
      if (check.verdict === "error") {
        return el("div", { class: "kb-report-answer kb-report-answer-error" }, [
          el("div", { class: "kb-report-answer-head" }, [
            el("span", { class: "kb-report-answer-title", text: t("recall.answer.error") }),
          ]),
          el("div", { class: "kb-report-answer-text", text: t("recall.answer.errorHint") }),
        ]);
      }
      const rules = [];
      if ((check.missing || []).length) rules.push(t("recall.answer.missing", { list: check.missing.join("、") }));
      if ((check.violated || []).length) rules.push(t("recall.answer.violated", { list: check.violated.join("、") }));
      const reply = check.answer.length > 600 ? check.answer.slice(0, 600) + "…" : check.answer;
      return el("div", { class: "kb-report-answer kb-report-answer-" + check.verdict }, [
        el("div", { class: "kb-report-answer-head" }, [
          el("span", { class: "kb-report-answer-title", text: t("recall.answer.reply") }),
          el("span", { class: "kb-report-tag kb-report-tag-" + check.verdict, text: t("recall.answer." + check.verdict) }),
        ]),
        el("div", { class: "kb-report-answer-text", text: reply }),
        rules.length ? el("div", { class: "kb-report-answer-rule", text: rules.join(" · ") }) : null,
      ]);
    }

    // Clicking anywhere else closes the dropdown; it also unhooks itself once
    // the modal is gone.
    const onDocDown = (ev) => {
      if (!overlay.isConnected) { document.removeEventListener("mousedown", onDocDown); return; }
      if (!field.contains(ev.target)) hide();
    };
    document.addEventListener("mousedown", onDocDown);

    const placeholder = (title, sub) => results.replaceChildren(el("div", { class: "kb-recall-empty" }, [
      el("div", { class: "kb-recall-empty-icon" }, [svg("inbox", null, 36)]),
      el("div", { class: "kb-recall-empty-title", text: title }),
      sub ? el("div", { class: "kb-recall-empty-sub", text: sub }) : null,
    ]));

    async function run() {
      const query = input.value.trim();
      state.lastQuery = input.value;
      if (!query) return;
      rememberQuery(query);
      btn.disabled = true;
      results.replaceChildren(el("div", { class: "kb-recall-loading" }, [el("span", { class: "kb-spinner" })]));
      try {
        const data = await call("POST", "/search", { query, limit: 10 });
        if (!data.hits.length) placeholder(t("recall.none"));
        else drawHits(results, data);
      } catch (e) {
        results.replaceChildren(el("div", { class: "kb-error", text: e.message }));
      } finally {
        btn.disabled = !input.value.trim();
      }
    }

    input.addEventListener("input", () => { btn.disabled = !input.value.trim(); hide(); });
    input.addEventListener("click", () => { if (!open) show(); });
    input.addEventListener("keydown", (ev) => {
      // Escape closes just the dropdown; the modal's own Escape still applies.
      if (ev.key === "Escape" && open) { ev.preventDefault(); ev.stopPropagation(); hide(); }
    });
    form.addEventListener("submit", (ev) => { ev.preventDefault(); run(); });

    document.body.appendChild(overlay);
    setTab(tab);
    loadCases();
    if (state.lastQuery.trim()) run();
    else placeholder(t("recall.empty"), t("recall.empty.sub"));
    if (tab === "search") setTimeout(() => input.focus(), 30);
  }

  function drawHits(wrap, data) {
    wrap.replaceChildren(el("div", { class: "kb-recall-hint", text: t("recall.hint", { k: data.top_k }) }));
    const max = Math.max(...data.hits.map((h) => h.score), 0.0001);
    data.hits.forEach((h, i) => {
      const used = i < data.top_k;
      const score = h.score.toFixed(2);
      // Two views of the same chunk: the row shows a short window around the
      // match, expanding shows the whole passage it was cut from. Both arrive
      // with the response, so a row never loads the document — and so it can
      // never expand into one.
      const excerpt = h.excerpt.replace(/\n{2,}/g, "\n");
      const passage = h.snippet || h.excerpt;
      const hitText = el("div", { class: "kb-hit-text", text: excerpt });
      const card = el("div", {
        class: "kb-hit" + (used ? " used" : ""), role: "button", tabindex: "0", "aria-expanded": "false",
      }, [
        el("div", { class: "kb-hit-head" }, [
          el("span", { class: "kb-hit-rank", text: String(i + 1) }),
          el("span", { class: "kb-hit-title", text: h.title }),
          h.folder ? el("span", { class: "kb-tag kb-hit-folder", text: loc(h.folder), title: loc(h.folder) }) : null,
          used ? el("span", { class: "kb-tag kb-tag-accent", text: t("recall.injected") }) : null,
          el("span", { class: "kb-spacer" }),
          // The whole document is a separate destination: it opens in the editor
          // and leaves the results being compared in place behind it.
          actBtn("file", t("recall.open"), () => openEntry(h.path)),
          el("span", {
            class: "kb-hit-score",
            "data-tooltip": t("recall.score.tip", { score }),
            "data-tooltip-pos": "bottom",
          }, [
            el("span", { class: "kb-hit-bar" }, [el("span", { style: `width:${Math.round((h.score / max) * 100)}%` })]),
            el("span", { text: score }),
          ]),
          el("span", { class: "kb-hit-toggle" }, [svg("chevron", null, 14)]),
        ]),
        hitText,
      ]);
      // Expanding swaps the excerpt for the passage in place: the rows are being
      // compared against each other, so nothing may leave the modal.
      let expanded = false;
      const toggle = () => {
        expanded = !expanded;
        card.classList.toggle("expanded", expanded);
        card.setAttribute("aria-expanded", expanded ? "true" : "false");
        hitText.textContent = expanded ? passage : excerpt;
      };
      card.addEventListener("click", toggle);
      card.addEventListener("keydown", (ev) => { if (ev.key === "Enter" && ev.target === card) toggle(); });
      wrap.appendChild(card);
    });
  }

  // ── Sidebar entry + workspace registration ─────────────────────────────
  function navRow() {
    const item = el("div", { class: "task-item task-item-summary" });
    const row = el("div", { class: "task-row" });
    row.appendChild(svg("book", "task-icon"));
    const name = el("span", { class: "task-name", text: t("nav.entry") });
    row.appendChild(el("div", { class: "task-info" }, [name]));
    item.appendChild(row);
    document.addEventListener("langchange", () => { name.textContent = t("nav.entry"); });
    item.addEventListener("click", () => Clacky.ext.ui.openWorkspace(WS_ID));
    return item;
  }

  document.addEventListener("langchange", () => { if (root && root.isConnected) renderPage(); });

  Clacky.ext.ui.registerWorkspace(WS_ID, { title: t("ws.title"), render });
  // Lands at the end of the More group, after profile / data / billing.
  Clacky.ext.ui.mount("sidebar.nav.bottom", navRow, { workspace: WS_ID, order: 110 });

  const ACCENT = "var(--color-accent-primary)";
  const style = document.createElement("style");
  style.textContent = `
    .kb-page { width: 100%; max-width: 1120px; margin: 0 auto; padding: 8px 4px 32px; display: flex; flex-direction: column; }
    .kb-head { display: flex; align-items: flex-end; justify-content: space-between; gap: 16px; margin-bottom: 24px; }
    .kb-title { margin: 0; font-size: 1.375rem; font-weight: 600; letter-spacing: -0.01em; color: var(--color-text-primary); }
    .kb-sub { margin: 4px 0 0; font-size: 0.8125rem; color: var(--color-text-tertiary); }
    .kb-head-actions { display: flex; align-items: center; gap: 8px; flex-shrink: 0; }
    .kb-btn { display: inline-flex; align-items: center; gap: 6px; height: 34px; padding: 0 14px; border-radius: 8px; font-size: 0.8125rem; font-weight: 500; cursor: pointer; border: 1px solid transparent; transition: background .15s, border-color .15s, color .15s; white-space: nowrap; }
    .kb-btn:disabled { opacity: .5; cursor: default; }
    .kb-btn[aria-busy="true"]:disabled { opacity: .85; cursor: progress; }
    .kb-btn-primary { background: ${ACCENT}; color: #fff; }
    .kb-btn-primary:not(:disabled):hover { filter: brightness(1.06); }
    .kb-btn-ghost { background: var(--color-bg-primary); color: var(--color-text-secondary); border-color: var(--color-border-primary); }
    .kb-btn-ghost:hover { color: var(--color-text-primary); background: var(--color-bg-hover); }
    .kb-chevron { margin-left: 2px; opacity: .8; transition: transform .15s ease; }
    .kb-btn.is-open .kb-chevron { transform: rotate(180deg); }
    .kb-menu-holder { position: relative; }
    .kb-menu { position: absolute; right: 0; top: calc(100% + 6px); z-index: 50; width: 288px; padding: 6px; background: var(--color-bg-primary); border: 1px solid var(--color-border-primary); border-radius: 12px; box-shadow: var(--shadow-lg, 0 12px 32px rgba(0,0,0,.12)); animation: kb-pop .12s ease-out; }
    @keyframes kb-pop { from { opacity: 0; transform: translateY(-4px); } to { opacity: 1; transform: none; } }
    .kb-menu-item { display: flex; align-items: flex-start; gap: 10px; width: 100%; padding: 9px 10px; border: none; background: transparent; border-radius: 8px; cursor: pointer; text-align: left; color: inherit; font: inherit; }
    .kb-menu-item:hover { background: var(--color-bg-hover); }
    .kb-menu-icon { display: flex; align-items: center; justify-content: center; width: 30px; height: 30px; border-radius: 8px; flex-shrink: 0; color: ${ACCENT}; background: color-mix(in srgb, ${ACCENT} 10%, transparent); }
    .kb-menu-text { display: flex; flex-direction: column; gap: 2px; min-width: 0; }
    .kb-menu-label { font-size: 0.8125rem; font-weight: 500; color: var(--color-text-primary); }
    .kb-menu-desc { font-size: 0.75rem; color: var(--color-text-tertiary); }
    .kb-sort-menu { width: 168px; padding: 4px; }
    .kb-sort-item { display: flex; align-items: center; justify-content: space-between; gap: 8px; width: 100%; padding: 7px 9px; border: none; background: transparent; border-radius: 7px; cursor: pointer; text-align: left; color: var(--color-text-primary); font: inherit; font-size: 0.8125rem; }
    .kb-sort-item:hover { background: var(--color-bg-hover); }
    .kb-sort-check { color: ${ACCENT}; flex-shrink: 0; }
    .kb-spinner { width: 14px; height: 14px; border-radius: 50%; border: 2px solid var(--color-border-primary); border-top-color: ${ACCENT}; animation: kb-spin .7s linear infinite; flex-shrink: 0; }
    .kb-spinner-on-accent { border-color: rgba(255, 255, 255, 0.35); border-top-color: #fff; }
    @keyframes kb-spin { to { transform: rotate(360deg); } }
    .kb-warn { font-size: 0.8125rem; color: var(--color-warning, #b54708); background: color-mix(in srgb, var(--color-warning, #f79009) 10%, transparent); border-radius: 10px; padding: 10px 14px; margin-bottom: 16px; }
    .kb-error { color: var(--color-error); font-size: 0.8125rem; padding: 12px 0; }
    .kb-skeleton { height: 160px; border-radius: 12px; background: var(--color-bg-secondary); }
    .kb-empty { display: flex; flex-direction: column; align-items: center; text-align: center; padding: 72px 24px; border: 1px dashed var(--color-border-primary); border-radius: 14px; }
    .kb-empty-icon { display: flex; align-items: center; justify-content: center; width: 56px; height: 56px; border-radius: 14px; color: ${ACCENT}; background: color-mix(in srgb, ${ACCENT} 10%, transparent); margin-bottom: 16px; }
    .kb-empty-title { font-size: 0.9375rem; font-weight: 600; color: var(--color-text-primary); }
    .kb-empty-desc { font-size: 0.8125rem; color: var(--color-text-tertiary); margin-top: 6px; max-width: 360px; line-height: 1.6; }
    .kb-empty-actions { display: flex; gap: 8px; margin-top: 20px; }
    .kb-body { display: grid; grid-template-columns: 232px minmax(0, 1fr); gap: 20px; align-items: start; }
    .kb-main { min-width: 0; }
    .kb-nav { position: sticky; top: 8px; min-width: 0; max-height: calc(100vh - 180px); overflow: auto; display: flex; flex-direction: column; gap: 2px; }
    .kb-nav-new { display: flex; align-items: center; gap: 8px; width: 100%; height: 34px; padding: 0 12px; margin-bottom: 4px; border: none; border-radius: 10px; background: transparent; color: var(--color-text-secondary); font: inherit; font-size: 0.875rem; cursor: pointer; transition: background .12s, color .12s; }
    .kb-nav-new svg { color: var(--color-text-tertiary); }
    .kb-nav-new:hover { background: var(--color-bg-hover); color: var(--color-text-primary); }
    .kb-nav-item { position: relative; display: flex; align-items: center; gap: 8px; height: 34px; padding: 0 8px 0 12px; border-radius: 10px; color: var(--color-text-secondary); font-size: 0.875rem; cursor: pointer; outline: none; transition: background .12s, color .12s; }
    .kb-nav-item:hover, .kb-nav-item:focus-visible { background: var(--color-bg-hover); color: var(--color-text-primary); }
    .kb-nav-item.active { background: var(--color-bg-hover); color: var(--color-text-primary); font-weight: 500; }
    .kb-nav-item.kb-dragging, .kb-row.kb-dragging { opacity: .45; }
    /* A straight bar inset from the rounded corners — an inset shadow bends
       around the row's border-radius and reads as a hook. */
    .kb-drop-before::before, .kb-drop-after::after { content: ""; position: absolute; left: 8px; right: 8px; height: 2px; border-radius: 2px; background: ${ACCENT}; pointer-events: none; }
    .kb-drop-before::before { top: 0; }
    .kb-drop-after::after { bottom: 0; }
    .kb-nav-name { flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    .kb-nav-count { flex: none; font-size: 0.75rem; font-weight: 400; color: var(--color-text-tertiary); font-variant-numeric: tabular-nums; }
    .kb-nav-acts { display: none; flex: none; }
    .kb-nav-item:hover .kb-nav-count, .kb-nav-item:focus-within .kb-nav-count { display: none; }
    .kb-nav-item:hover .kb-nav-acts, .kb-nav-item:focus-within .kb-nav-acts { display: flex; }
    .kb-nav-acts .kb-row-act { width: 24px; height: 24px; opacity: 1; }
    .kb-toolbar { display: flex; align-items: center; justify-content: space-between; gap: 12px; min-height: 32px; margin-bottom: 8px; flex-wrap: wrap; }
    .kb-toolbar-right { display: flex; align-items: center; gap: 8px; }
    .kb-btn-sm { height: 32px; padding: 0 10px; }
    .kb-crumbs { display: flex; align-items: center; gap: 2px; flex: 1; min-width: 0; font-size: 0.9375rem; overflow: hidden; overflow: clip; overflow-clip-margin: 8px; }
    .kb-crumb { max-width: 220px; padding: 3px 6px; border: none; border-radius: 6px; background: none; font: inherit; color: var(--color-text-tertiary); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; cursor: pointer; flex-shrink: 1; }
    .kb-crumbs > .kb-crumb:first-child { margin-left: -6px; }
    button.kb-crumb:hover { color: var(--color-text-primary); background: var(--color-bg-hover); }
    .kb-crumb-cur { color: var(--color-text-primary); font-weight: 600; cursor: default; }
    .kb-crumb-sep { display: flex; color: var(--color-text-tertiary); opacity: .6; flex: none; }
    .kb-search-count { padding: 0 6px; font-size: 0.75rem; color: var(--color-text-tertiary); white-space: nowrap; flex: none; }
    .kb-filter { position: relative; display: flex; align-items: center; width: 19rem; height: 2rem; border: 1px solid var(--color-border-primary); border-radius: 8px; background: var(--color-bg-primary); }
    .kb-filter:focus-within { border-color: ${ACCENT}; box-shadow: 0 0 0 3px color-mix(in srgb, ${ACCENT} 15%, transparent); }
    .kb-filter-mode-holder { position: relative; display: flex; align-items: center; height: 100%; flex: none; }
    .kb-filter-mode { display: flex; align-items: center; gap: 1px; height: 100%; padding: 0 0.375rem 0 0.625rem; border: none; border-radius: 8px 0 0 8px; background: none; font: inherit; font-size: 0.8125rem; color: var(--color-text-secondary); white-space: nowrap; cursor: pointer; transition: color .15s; }
    .kb-filter-mode:hover, .kb-filter-mode.is-open { color: var(--color-text-primary); }
    .kb-filter-mode-chev { color: var(--color-text-tertiary); transition: transform .15s; }
    .kb-filter-mode.is-open .kb-filter-mode-chev { transform: rotate(180deg); }
    .kb-filter-sep { width: 1px; height: 1rem; flex: none; background: var(--color-border-primary); }
    .kb-filter-input { flex: 1; min-width: 0; height: 100%; padding: 0 1.75rem 0 0.5rem; border: none; border-radius: 0 8px 8px 0; background: none; color: var(--color-text-primary); font-size: 0.8125rem; outline: none; }
    .kb-filter-input::-webkit-search-cancel-button,
    .kb-filter-input::-webkit-search-decoration { -webkit-appearance: none; appearance: none; }
    .kb-filter-clear { position: absolute; right: 0.3125rem; display: flex; align-items: center; justify-content: center; width: 1.5rem; height: 1.5rem; padding: 0; border: none; border-radius: 6px; background: none; color: var(--color-text-secondary); cursor: pointer; transition: background .15s, color .15s; }
    .kb-filter-clear[hidden] { display: none; }
    .kb-filter-clear:hover { background: color-mix(in srgb, ${ACCENT} 8%, transparent); color: ${ACCENT}; }
    .kb-mode-menu { left: 0; right: auto; width: 16.5rem; padding: 4px; }
    .kb-mode-menu .kb-menu-item { align-items: center; justify-content: space-between; gap: 8px; padding: 7px 9px; }
    .kb-list { display: flex; flex-direction: column; border: 1px solid var(--color-border-primary); border-radius: 12px; overflow: hidden; background: var(--color-bg-primary); box-shadow: 0 1px 2px rgba(16, 24, 40, .04); }
    .kb-list-empty { padding: 56px 16px; text-align: center; font-size: 0.8125rem; color: var(--color-text-tertiary); }
    .kb-row { position: relative; display: grid; grid-template-columns: 20px minmax(0, 1fr) 64px auto; align-items: center; gap: 12px; min-height: 52px; padding: 8px 12px 8px 16px; cursor: pointer; transition: background .12s; outline: none; }
    .kb-row + .kb-row { border-top: 1px solid var(--color-border-primary); }
    .kb-row:hover, .kb-row:focus-visible { background: var(--color-bg-hover); }
    .kb-row-icon { color: var(--color-text-tertiary); }
    .kb-row-main { min-width: 0; }
    .kb-row-title { font-size: 0.875rem; color: var(--color-text-primary); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
    .kb-row-source { font-size: 0.75rem; color: var(--color-text-tertiary); margin-top: 1px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
    .kb-row-snippet { margin-top: 2px; font-size: 0.8125rem; color: var(--color-text-secondary); display: -webkit-box; -webkit-line-clamp: 2; -webkit-box-orient: vertical; overflow: hidden; }
    .kb-mark { background: #fde047; color: #1f2328; border-radius: 3px; padding: 0 1px; }
    [data-theme="dark"] .kb-mark, [data-theme="bluedark"] .kb-mark, [data-theme="dim"] .kb-mark { background: #facc15; color: #111; }
    .kb-row-num { font-size: 0.75rem; color: var(--color-text-tertiary); text-align: right; font-variant-numeric: tabular-nums; white-space: nowrap; }
    .kb-row-end { position: relative; display: flex; align-items: center; justify-content: flex-end; min-width: 82px; }
    .kb-row-time { font-size: 0.75rem; color: var(--color-text-tertiary); text-align: right; font-variant-numeric: tabular-nums; white-space: nowrap; }
    .kb-row-acts { position: absolute; right: 0; top: 50%; transform: translateY(-50%); display: flex; justify-content: flex-end; gap: 2px; opacity: 0; }
    .kb-row-act { display: flex; align-items: center; justify-content: center; width: 26px; height: 26px; border: none; border-radius: 7px; background: transparent; color: var(--color-text-tertiary); cursor: pointer; transition: background .12s, color .12s; }
    .kb-row:hover .kb-row-acts, .kb-row:focus-within .kb-row-acts { opacity: 1; }
    .kb-row:hover .kb-row-time, .kb-row:focus-within .kb-row-time { opacity: 0; }
    .kb-row-act:hover { color: var(--color-text-primary); background: color-mix(in srgb, var(--color-text-primary) 8%, transparent); }
    .kb-row-act.kb-row-del:hover { color: var(--color-error); background: var(--color-error-bg); }
    .kb-tag { font-size: 0.6875rem; line-height: 1; padding: 4px 7px; border-radius: 6px; background: var(--color-bg-secondary); color: var(--color-text-secondary); white-space: nowrap; }
    .kb-tag-accent { color: ${ACCENT}; background: color-mix(in srgb, ${ACCENT} 10%, transparent); }
    @media (max-width: 768px) {
      .kb-head { flex-direction: column; align-items: stretch; }
      .kb-body { grid-template-columns: minmax(0, 1fr); gap: 16px; }
      .kb-nav { position: static; flex-direction: row; overflow-x: auto; }
      .kb-nav-new, .kb-nav-item { flex: none; width: auto; margin: 0; }
      .kb-toolbar-right { width: 100%; }
      .kb-filter { flex: 1; width: auto; }
      .kb-row { grid-template-columns: 20px minmax(0, 1fr) auto; }
      .kb-row-num, .kb-row-time { display: none; }
      .kb-row-acts { position: static; transform: none; opacity: 1; }
      .kb-row-end { min-width: 0; }
    }
    .kb-stats-bar { align-items: flex-start; }
    .kb-stats-sub { margin: 4px 0 0; font-size: 0.75rem; color: var(--color-text-tertiary); }
    .kb-stats-bar { flex: none; display: flex; align-items: center; gap: 8px; flex-wrap: wrap; }
    .kb-stats-bar .custom-select-wrapper.kb-select { width: auto; }
    .kb-stats-bar .custom-select-trigger { min-width: 7.5rem; height: 32px; padding: 0 0.625rem; font-size: 0.8125rem; }
    .kb-stats-body { flex: 1; min-height: 0; overflow-y: auto; display: flex; flex-direction: column; gap: 20px; margin-top: 12px; padding-right: 4px; }
    .kb-stat-grid { display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 10px; }
    .kb-stat-card { min-width: 0; padding: 12px 14px; border: 1px solid var(--color-border-primary); border-radius: 12px; background: var(--color-bg-primary); }
    .kb-stat-label { font-size: 0.75rem; color: var(--color-text-tertiary); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
    .kb-stat-value { margin-top: 6px; font-size: 1.375rem; font-weight: 600; letter-spacing: -0.01em; color: var(--color-text-primary); font-variant-numeric: tabular-nums; }
    .kb-stat-sub { margin-top: 2px; font-size: 0.6875rem; color: var(--color-text-tertiary); }
    .kb-stat-section { min-width: 0; }
    .kb-stat-h { display: flex; align-items: baseline; gap: 8px; margin-bottom: 8px; min-width: 0; }
    .kb-stat-h-title { font-size: 0.8125rem; font-weight: 600; color: var(--color-text-primary); }
    .kb-stat-h-sub { min-width: 0; font-size: 0.6875rem; color: var(--color-text-tertiary); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    .kb-stats-none { padding: 20px 12px; text-align: center; font-size: 0.8125rem; color: var(--color-text-tertiary); border: 1px dashed var(--color-border-primary); border-radius: 10px; }
    .kb-chart { padding: 12px 14px 8px; border: 1px solid var(--color-border-primary); border-radius: 12px; background: var(--color-bg-primary); }
    .kb-bars { display: flex; align-items: flex-end; gap: 2px; height: 96px; }
    .kb-bar { flex: 1; min-width: 2px; display: flex; align-items: flex-end; height: 100%; }
    /* One or two buckets must not stretch into a slab. */
    .kb-bars-few .kb-bar { flex: 0 0 auto; width: 44px; }
    .kb-bar > span { width: 100%; border-radius: 3px 3px 0 0; background: color-mix(in srgb, ${ACCENT} 45%, transparent); transition: background .12s; }
    .kb-bar:hover > span, .kb-bar.peak > span { background: ${ACCENT}; }
    .kb-chart-axis { display: flex; justify-content: space-between; margin-top: 6px; font-size: 0.6875rem; color: var(--color-text-tertiary); font-variant-numeric: tabular-nums; }
    .kb-theme-list { display: flex; flex-direction: column; gap: 6px; padding: 12px 14px; border: 1px solid var(--color-border-primary); border-radius: 12px; background: var(--color-bg-primary); }
    .kb-theme-row { display: grid; grid-template-columns: 8.5rem minmax(0, 1fr) 6.5rem; align-items: center; gap: 10px; }
    .kb-theme-name { font-size: 0.8125rem; color: var(--color-text-secondary); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
    .kb-theme-bar { height: 8px; border-radius: 4px; background: var(--color-bg-secondary); overflow: hidden; }
    .kb-theme-bar > span { display: block; height: 100%; border-radius: 4px; background: color-mix(in srgb, ${ACCENT} 60%, transparent); }
    .kb-theme-count { text-align: right; font-size: 0.75rem; color: var(--color-text-tertiary); font-variant-numeric: tabular-nums; white-space: nowrap; }
    .kb-stats-table { border: 1px solid var(--color-border-primary); border-radius: 12px; overflow: hidden; background: var(--color-bg-primary); }
    .kb-stats-row { display: grid; align-items: center; gap: 10px; min-height: 38px; padding: 8px 14px; font-size: 0.8125rem; }
    .kb-stats-row + .kb-stats-row { border-top: 1px solid var(--color-border-primary); }
    .kb-stats-thead { min-height: 30px; font-size: 0.6875rem; color: var(--color-text-tertiary); background: var(--color-bg-secondary); }
    .kb-stats-table.top .kb-stats-row { grid-template-columns: minmax(0, 1fr) 8rem 3rem 7rem; }
    .kb-stats-table.gaps .kb-stats-row { grid-template-columns: minmax(0, 1fr) 3rem 7rem; }
    .kb-stats-table.sessions .kb-stats-row { grid-template-columns: minmax(0, 1fr) 3rem 4rem 7rem; }
    .kb-stats-q { display: flex; align-items: center; gap: 8px; min-width: 0; }
    .kb-stats-rank { flex: none; display: inline-flex; align-items: center; justify-content: center; width: 18px; height: 18px; border-radius: 5px; font-size: 0.625rem; font-weight: 600; color: var(--color-text-tertiary); background: var(--color-bg-secondary); font-variant-numeric: tabular-nums; }
    .kb-stats-qtext { min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; color: var(--color-text-primary); }
    .kb-stats-session { display: flex; align-items: center; gap: 8px; min-width: 0; }
    .kb-stats-num, .kb-stats-time { text-align: right; color: var(--color-text-secondary); white-space: nowrap; font-variant-numeric: tabular-nums; }
    .kb-stats-time { font-size: 0.75rem; color: var(--color-text-tertiary); }
    .kb-tag-muted { color: var(--color-text-tertiary); }
    .kb-stats-body .kb-tag { max-width: 100%; overflow: hidden; text-overflow: ellipsis; }
    @media (max-width: 900px) {
      .kb-stat-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); }
      .kb-stats-table.top .kb-stats-row { grid-template-columns: minmax(0, 1fr) 3rem; }
      .kb-stats-table.top .kb-stats-row > :nth-child(2),
      .kb-stats-table.top .kb-stats-row > :nth-child(4) { display: none; }
      .kb-stats-table.sessions .kb-stats-row { grid-template-columns: minmax(0, 1fr) 3rem 7rem; }
      .kb-stats-table.sessions .kb-stats-row > :nth-child(3) { display: none; }
      .kb-stats-bar { align-items: stretch; }
      .kb-stats-bar .custom-select-wrapper.kb-select { flex: 1; }
    }
    .kb-overlay { z-index: 120; }
    .kb-modal { width: min(92vw, 640px); max-height: 86vh; display: flex; flex-direction: column; overflow: hidden; background: var(--color-bg-primary); border: 1px solid var(--color-border-primary); border-radius: 16px; box-shadow: var(--shadow-lg, 0 24px 60px rgba(0,0,0,.18)); padding: 20px 24px 24px; animation: modal-box-in var(--transition-slow, .2s); }
    .kb-modal-stats { width: min(96vw, 1000px); height: min(90vh, 820px); }
    .kb-modal-stats .kb-modal-head { margin-bottom: 12px; }
    .kb-modal-sm { width: min(92vw, 440px); }
    .kb-set-row { display: flex; align-items: flex-start; justify-content: space-between; gap: 16px; padding: 12px 0 4px; }
    .kb-set-text { flex: 1; min-width: 0; }
    .kb-set-name { font-size: .875rem; font-weight: 600; color: var(--color-text-primary); }
    .kb-set-desc { margin-top: 6px; font-size: .8125rem; line-height: 1.55; color: var(--color-text-secondary); }
    .kb-switch { position: relative; flex: none; width: 40px; height: 24px; margin-top: 2px; padding: 0; border: 0; border-radius: 999px; background: var(--color-border-primary); cursor: pointer; transition: background .18s ease; }
    .kb-switch.on { background: var(--color-accent-primary); }
    .kb-switch.disabled { opacity: .45; cursor: not-allowed; }
    .kb-switch:focus-visible { outline: 2px solid var(--color-accent-primary); outline-offset: 2px; }
    .kb-switch-knob { position: absolute; top: 3px; left: 3px; width: 18px; height: 18px; border-radius: 50%; background: #fff; box-shadow: 0 1px 3px rgba(0, 0, 0, .25); transition: transform .18s ease; }
    .kb-switch.on .kb-switch-knob { transform: translateX(16px); }
    .kb-set-disabled { color: var(--color-text-tertiary); }
    .kb-link-btn { margin-top: 6px; padding: 0; border: 0; background: none; color: var(--color-accent-primary); font-size: .8125rem; cursor: pointer; }
    .kb-link-btn:hover { text-decoration: underline; }
    .kb-modal-rec { width: min(94vw, 720px); }
    .kb-rec-status { display: flex; align-items: center; gap: 10px; margin-bottom: 14px; }
    .kb-rec-dot { flex: none; width: 8px; height: 8px; border-radius: 50%; background: var(--color-text-tertiary); }
    .kb-rec-dot.is-live { background: var(--color-error); animation: kb-rec-pulse 1.3s ease-in-out infinite; }
    @keyframes kb-rec-pulse { 0%, 100% { opacity: 1; } 50% { opacity: .28; } }
    .kb-rec-state { font-size: 0.8125rem; color: var(--color-text-secondary); }
    .kb-rec-time { margin-left: auto; font-size: 0.8125rem; color: var(--color-text-tertiary); font-variant-numeric: tabular-nums; }
    .kb-rec-meter { flex: none; width: 4.5rem; height: 4px; border-radius: 2px; background: var(--color-bg-secondary); overflow: hidden; }
    .kb-rec-bar { display: block; width: 100%; height: 100%; border-radius: 2px; background: ${ACCENT}; transform: scaleX(0); transform-origin: left center; transition: transform .09s linear; }
    .kb-rec-lines { flex: 1; min-height: 12rem; max-height: 46vh; overflow-y: auto; display: flex; flex-direction: column; gap: 8px; padding: 14px 16px; border: 1px solid var(--color-border-primary); border-radius: 12px; background: var(--color-bg-secondary); }
    .kb-rec-line { font-size: 0.875rem; line-height: 1.7; color: var(--color-text-primary); white-space: pre-wrap; }
    .kb-rec-line.is-pending { display: flex; align-items: center; }
    .kb-rec-line.is-error { font-size: 0.8125rem; color: var(--color-error); }
    .kb-rec-empty { margin: auto; padding: 2rem 0; text-align: center; font-size: 0.8125rem; color: var(--color-text-tertiary); }
    .kb-rec-hint { margin: 10px 0 0; font-size: 0.75rem; color: var(--color-text-tertiary); }
    .kb-rec-form { flex: 1 1 auto; min-height: 0; overflow-y: auto; display: flex; flex-direction: column; gap: 12px; padding-right: 2px; }
    .kb-rec-body { flex: 1 1 auto; min-height: 0; display: flex; flex-direction: column; }
    .kb-select { width: 100%; }
    .kb-select .custom-select-trigger { height: 2.25rem; padding: 0 0.75rem; font-size: 0.8125rem; }
    .kb-rec-text { flex: 1 1 auto; min-height: 8rem; padding: 10px 12px; font-family: inherit; line-height: 1.65; resize: vertical; }
    .kb-rec-tools { display: flex; align-items: center; gap: 8px; }
    .kb-rec-tools [hidden] { display: none; }
    .kb-modal-recall { width: min(94vw, 960px); height: min(86vh, 720px); }
    .kb-recall-body { flex: 1; min-height: 0; display: flex; }
    .kb-recall-pane { flex: 1; min-width: 0; min-height: 0; display: flex; flex-direction: column; }
    .kb-recall-pane[hidden] { display: none; }
    .kb-recall-pane.is-split { flex-direction: row; gap: 22px; }
    .kb-recall-col { flex: 1; min-width: 0; min-height: 0; display: flex; flex-direction: column; }
    .kb-recall-tabs { flex: none; display: flex; gap: 4px; margin-bottom: 16px; border-bottom: 1px solid var(--color-border-primary); }
    .kb-recall-tab { position: relative; padding: 0 12px 10px; border: none; background: none; font: inherit; font-size: 0.9375rem; color: var(--color-text-tertiary); cursor: pointer; transition: color .12s; }
    .kb-recall-tab:hover { color: var(--color-text-primary); }
    .kb-recall-tab.active { color: ${ACCENT}; font-weight: 600; }
    .kb-recall-tab.active::after { content: ""; position: absolute; left: 0; right: 0; bottom: -1px; height: 2px; border-radius: 2px 2px 0 0; background: ${ACCENT}; }
    .kb-recall-side { flex: none; width: 232px; min-height: 0; display: flex; flex-direction: column; padding-left: 18px; border-left: 1px solid var(--color-border-primary); }
    .kb-recall-side-head { flex: none; display: flex; align-items: baseline; gap: 6px; padding: 2px 0 10px; }
    .kb-recall-side-title { font-size: 0.8125rem; font-weight: 600; color: var(--color-text-secondary); }
    .kb-recall-side-count { font-size: 0.75rem; color: var(--color-text-tertiary); font-variant-numeric: tabular-nums; }
    .kb-recall-side-list { flex: 1; min-height: 0; overflow: auto; display: flex; flex-direction: column; gap: 1px; margin: 0 -8px; padding: 0 8px 8px; }
    .kb-recall-side-item { flex: none; display: flex; align-items: center; gap: 7px; padding: 7px 8px; border: none; border-radius: 7px; background: none; font: inherit; font-size: 0.8125rem; color: var(--color-text-secondary); text-align: left; cursor: pointer; }
    .kb-recall-side-item:hover { background: var(--color-bg-hover); color: var(--color-text-primary); }
    .kb-recall-side-item .kb-case-dot { margin-right: 0; }
    .kb-recall-side-text { min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    .kb-recall-side-empty { padding: 6px 0; font-size: 0.75rem; color: var(--color-text-tertiary); }
    .kb-cases-tools { flex: none; display: flex; align-items: center; gap: 8px; padding-bottom: 12px; }
    .kb-cases-note { font-size: 0.75rem; color: var(--color-text-tertiary); font-variant-numeric: tabular-nums; }
    .kb-cases-search { flex: none; width: 100%; box-sizing: border-box; height: 1.875rem; margin-bottom: 8px; padding: 0 9px; border: 1px solid var(--color-border-primary); border-radius: 8px; background: var(--color-bg-primary); color: var(--color-text-primary); font: inherit; font-size: 0.8125rem; outline: none; -webkit-appearance: none; }
    .kb-cases-search:focus { border-color: ${ACCENT}; }
    .kb-cases-search::placeholder { color: var(--color-text-tertiary); }
    .kb-cases-list { flex: 1; min-height: 0; overflow: auto; display: flex; flex-direction: column; gap: 1px; margin: 0 -6px; padding: 2px 6px; }
    .kb-case { display: flex; flex: none; align-items: center; border-bottom: 1px solid var(--color-border-primary); transition: background .12s; }
    .kb-case:last-child { border-bottom: none; }
    .kb-case:hover { background: var(--color-bg-hover); }
    .kb-case-q { flex: 1; min-width: 0; display: flex; align-items: center; padding: 11px 8px; border: none; background: none; font: inherit; font-size: 0.875rem; color: var(--color-text-primary); text-align: left; cursor: pointer; }
    .kb-case-text { min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    .kb-case-flag { flex: none; margin-left: auto; padding-left: 12px; font-size: 0.75rem; color: var(--color-text-tertiary); white-space: nowrap; }
    .kb-case-del { flex: none; display: flex; align-items: center; justify-content: center; width: 1.5rem; height: 1.5rem; margin-right: 3px; border: none; border-radius: 6px; background: none; color: var(--color-text-tertiary); cursor: pointer; transition: color .12s, background .12s; }
    .kb-case-del:hover { color: var(--color-error); background: var(--color-error-bg); }
    .kb-cases-empty { flex: 1; display: flex; flex-direction: column; align-items: center; justify-content: center; text-align: center; padding: 24px 8px; color: var(--color-text-tertiary); }
    .kb-cases-empty-icon { opacity: .4; margin-bottom: 10px; }
    .kb-cases-empty-title { font-size: 0.8125rem; color: var(--color-text-secondary); }
    .kb-cases-empty-sub { font-size: 0.75rem; margin-top: 6px; line-height: 1.6; }
    .kb-cases-err { font-size: 0.75rem; color: var(--color-error); padding: 4px 2px; }
    .kb-case-dot { flex: none; width: 7px; height: 7px; margin-right: 7px; border-radius: 50%; background: var(--color-text-tertiary); }
    .kb-case-dot-pass { background: var(--kb-ok); }
    .kb-case-dot-miss { background: var(--color-error); }
    .kb-case-dot-nohit { background: var(--color-error); opacity: .55; }
    .kb-case-dot-unchecked { background: var(--color-text-tertiary); opacity: .55; }
    .kb-case-edit { flex: none; display: flex; align-items: center; justify-content: center; width: 1.5rem; height: 1.5rem; border: none; border-radius: 6px; background: none; color: var(--color-text-tertiary); cursor: pointer; transition: color .12s, background .12s; }
    .kb-case-edit:hover { color: ${ACCENT}; background: color-mix(in srgb, ${ACCENT} 8%, transparent); }
    .kb-modal-case { width: min(92vw, 560px); max-height: min(86vh, 680px); display: flex; flex-direction: column; }
    .kb-field-intro { font-size: 0.75rem; line-height: 1.6; color: var(--color-text-secondary); padding: 9px 11px; border-radius: 9px; background: var(--color-bg-secondary); }
    .kb-src { display: flex; flex-direction: column; gap: 6px; padding: 8px; border: 1px solid var(--color-border-primary); border-radius: 10px; background: var(--color-bg-secondary); }
    .kb-src-selected { display: flex; flex-wrap: wrap; gap: 6px; }
    .kb-src-none { font-size: 0.7rem; line-height: 1.5; color: var(--color-text-tertiary); }
    .kb-src-chip { display: inline-flex; align-items: center; gap: 5px; max-width: 100%; padding: 3px 8px; border: none; border-radius: 999px; background: color-mix(in srgb, ${ACCENT} 12%, transparent); color: ${ACCENT}; font: inherit; font-size: 0.7rem; cursor: pointer; }
    .kb-src-chip-text { min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    .kb-src-chip-x { flex: none; font-size: 0.8125rem; line-height: 1; opacity: .65; }
    .kb-src-search { width: 100%; box-sizing: border-box; height: 1.875rem; padding: 0 9px; border: 1px solid var(--color-border-primary); border-radius: 8px; background: var(--color-bg-primary); color: var(--color-text-primary); font: inherit; font-size: 0.75rem; outline: none; }
    .kb-src-search:focus { border-color: ${ACCENT}; }
    .kb-src-list { max-height: 10.5rem; overflow: auto; display: flex; flex-direction: column; gap: 1px; }
    .kb-src-row { display: flex; align-items: center; gap: 7px; width: 100%; padding: 5px 6px; border: none; border-radius: 6px; background: none; font: inherit; font-size: 0.75rem; color: var(--color-text-primary); text-align: left; cursor: pointer; }
    .kb-src-row:hover { background: var(--color-bg-hover); }
    .kb-src-row.on { color: ${ACCENT}; }
    .kb-src-check { flex: none; display: flex; align-items: center; justify-content: center; width: 0.9375rem; height: 0.9375rem; border: 1px solid color-mix(in srgb, var(--color-text-tertiary) 55%, transparent); border-radius: 4px; background: var(--color-bg-primary); }
    .kb-src-row.on .kb-src-check { border-color: ${ACCENT}; background: ${ACCENT}; color: #fff; }
    .kb-src-title { flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    .kb-src-folder { flex: none; max-width: 42%; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; font-size: 0.65rem; color: var(--color-text-tertiary); }
    .kb-src-empty { display: flex; align-items: center; justify-content: center; min-height: 2.5rem; padding: 6px; font-size: 0.7rem; color: var(--color-text-tertiary); }
    .kb-field-more { padding-top: 10px; border-top: 1px solid var(--color-border-primary); }
    .kb-field-more-sum { font-size: 0.75rem; font-weight: 600; color: var(--color-text-secondary); list-style: none; cursor: pointer; user-select: none; }
    .kb-field-more-sum::-webkit-details-marker { display: none; }
    .kb-field-more-sum::before { content: "▸"; display: inline-block; width: 0.9em; color: var(--color-text-tertiary); }
    .kb-field-more[open] .kb-field-more-sum::before { content: "▾"; }
    .kb-field-more-body { display: flex; flex-direction: column; gap: 12px; padding-top: 10px; }
    .kb-report-loading { flex: 1; display: flex; align-items: center; justify-content: center; gap: 8px; font-size: 0.8125rem; color: var(--color-text-tertiary); }
    .kb-modal-cases { width: min(92vw, 560px); height: auto; max-height: min(80vh, 620px); }
    .kb-modal-body { flex: 1; min-height: 0; overflow: auto; display: flex; flex-direction: column; gap: 12px; }
    .kb-field { display: flex; flex-direction: column; gap: 4px; }
    .kb-field-label { font-size: 0.75rem; font-weight: 600; color: var(--color-text-secondary); }
    .kb-field-hint { font-size: 0.7rem; line-height: 1.5; color: var(--color-text-tertiary); }
    .kb-field-input { height: 2.125rem; padding: 0 10px; border-radius: 8px; border: 1px solid var(--color-border-primary); background: var(--color-bg-primary); color: var(--color-text-primary); font: inherit; font-size: 0.8125rem; outline: none; }
    .kb-field-area { padding: 8px 10px; border-radius: 8px; border: 1px solid var(--color-border-primary); background: var(--color-bg-primary); color: var(--color-text-primary); font: inherit; font-size: 0.8125rem; line-height: 1.6; resize: vertical; outline: none; }
    .kb-field-input:focus, .kb-field-area:focus { border-color: ${ACCENT}; }
    .kb-report-view { flex: 1; min-height: 0; display: flex; flex-direction: column; }
    .kb-report-scroll { flex: 1; min-height: 0; overflow: auto; margin: 0 -4px; padding: 0 4px 4px; }
    :root { --kb-ok: #0d9b6c; --kb-warn: #b8760c; }
    [data-theme="dark"], [data-theme="bluedark"], [data-theme="dim"] { --kb-ok: var(--color-success); --kb-warn: var(--color-warning); }
    .kb-report { display: flex; flex-direction: column; gap: 10px; }
    .kb-report-sub { font-size: 0.7rem; color: var(--color-text-tertiary); }
    .kb-report-note { padding: 9px 11px; border-radius: 9px; background: color-mix(in srgb, ${ACCENT} 7%, transparent); font-size: 0.7rem; line-height: 1.6; color: var(--color-text-secondary); }
    .kb-report-summary { display: flex; align-items: center; padding: 9px 12px; border-radius: 9px; background: var(--color-bg-secondary); }
    .kb-report-group { flex: 1; min-width: 0; display: flex; align-items: baseline; gap: 12px; }
    .kb-report-group + .kb-report-group { margin-left: 14px; padding-left: 14px; border-left: 1px solid var(--color-border-primary); justify-content: flex-end; }
    .kb-report-group-head { flex: none; font-size: 0.7rem; font-weight: 600; color: var(--color-text-secondary); }
    .kb-report-kv { display: inline-flex; align-items: baseline; gap: 5px; padding: 2px 9px; border-radius: 999px; font-size: 0.7rem; white-space: nowrap; }
    .kb-report-kv-num { font-size: 0.95rem; font-weight: 700; font-variant-numeric: tabular-nums; }
    .kb-report-kv-label { opacity: .8; }
    .kb-report-kv-recalled, .kb-report-kv-pass { background: rgba(16, 185, 129, .13); }
    .kb-report-kv-recalled .kb-report-kv-num, .kb-report-kv-pass .kb-report-kv-num,
    .kb-report-kv-recalled .kb-report-kv-label, .kb-report-kv-pass .kb-report-kv-label { color: var(--kb-ok); }
    .kb-report-kv-nohit, .kb-report-kv-miss { background: rgba(239, 68, 68, .12); }
    .kb-report-kv-nohit .kb-report-kv-num, .kb-report-kv-miss .kb-report-kv-num,
    .kb-report-kv-nohit .kb-report-kv-label, .kb-report-kv-miss .kb-report-kv-label { color: var(--color-error); }
    .kb-report-kv-unchecked { background: rgba(245, 158, 11, .15); }
    .kb-report-kv-unchecked .kb-report-kv-num, .kb-report-kv-unchecked .kb-report-kv-label { color: var(--kb-warn); }
    .kb-report-kv.is-zero { background: transparent; }
    .kb-report-kv.is-zero .kb-report-kv-num, .kb-report-kv.is-zero .kb-report-kv-label { color: var(--color-text-tertiary); }
    .kb-report-ok { font-size: 0.75rem; color: var(--kb-ok); }
    /* Two classes, not one: a bare .kb-report-tag-correct ties with the plain
       .kb-report-tag rule and loses to it, which painted every verdict grey.
       Each verdict carries its own tint so a row reads at a glance. */
    .kb-report-tag.kb-report-tag-correct { background: rgba(16, 185, 129, .13); color: var(--kb-ok); }
    /* A wrong verdict is the one people scan for, so it also gets weight. */
    .kb-report-tag.kb-report-tag-wrong {
      background: rgba(239, 68, 68, .12);
      color: var(--color-error); font-weight: 600;
    }
    .kb-report-tag.kb-report-tag-error { background: rgba(245, 158, 11, .15); color: var(--kb-warn); }
    .kb-report-answer-sum { display: flex; align-items: baseline; gap: 10px; flex-wrap: wrap; padding: 8px 12px; border-radius: 9px; background: var(--color-bg-secondary); font-size: 0.7rem; }
    .kb-report-kv-ok { background: rgba(16, 185, 129, .13); }
    .kb-report-kv-ok .kb-report-kv-num, .kb-report-kv-ok .kb-report-kv-label { color: var(--kb-ok); }
    .kb-report-kv-bad { background: rgba(239, 68, 68, .12); }
    .kb-report-kv-bad .kb-report-kv-num, .kb-report-kv-bad .kb-report-kv-label { color: var(--color-error); }
    .kb-report-kv-bad.is-zero { background: transparent; }
    .kb-report-kv-fail { background: rgba(245, 158, 11, .15); }
    .kb-report-kv-fail .kb-report-kv-num, .kb-report-kv-fail .kb-report-kv-label { color: var(--kb-warn); }
    .kb-report-answer-none { color: var(--kb-ok); }
    .kb-report-kv-btn { border: none; font: inherit; cursor: pointer; }
    .kb-report-kv-btn:hover { filter: brightness(.95); }
    .kb-report-kv-btn.is-active { box-shadow: inset 0 0 0 1px currentColor; }
    .kb-report-filter { display: inline-flex; align-items: center; gap: 8px; align-self: flex-start; margin-top: 2px; padding: 5px 11px; border: 1px solid var(--color-border-primary); border-radius: 999px; background: transparent; color: var(--color-text-secondary); font: inherit; font-size: 0.75rem; cursor: pointer; }
    .kb-report-filter:hover { background: var(--color-bg-hover); }
    .kb-report-filter-x { color: var(--color-accent-primary); }
    .kb-report-answer { margin-top: 8px; padding: 10px 12px; border-radius: 9px; background: var(--color-bg-secondary); border-left: 3px solid var(--color-border-primary); }
    .kb-report-answer-correct { border-left-color: var(--kb-ok); }
    .kb-report-answer-wrong { border-left-color: var(--color-error); }
    .kb-report-answer-error { border-left-color: var(--kb-warn); }
    .kb-report-answer-head { display: flex; align-items: center; gap: 8px; margin-bottom: 6px; }
    .kb-report-answer-title { font-size: 0.7rem; font-weight: 600; color: var(--color-text-secondary); }
    .kb-report-answer-head .kb-report-tag { margin-left: 0; }
    .kb-report-answer-text { font-size: 0.75rem; line-height: 1.7; color: var(--color-text-primary); white-space: pre-wrap; }
    .kb-report-answer-rule { margin-top: 6px; font-size: 0.7rem; color: var(--color-error); }
    .kb-report-list { flex: 1; min-height: 0; overflow: auto; display: flex; flex-direction: column; gap: 1px; }
    .kb-report-row { display: flex; align-items: center; width: 100%; padding: 7px 8px; border: none; border-radius: 8px; background: none; font: inherit; font-size: 0.8125rem; color: var(--color-text-primary); text-align: left; cursor: pointer; }
    .kb-report-row:hover { background: var(--color-bg-hover); }
    .kb-report-q { flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    .kb-report-missing { flex: none; max-width: 45%; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; margin-left: 8px; font-size: 0.7rem; color: var(--color-error); }
    .kb-report-tag { flex: none; margin-left: 8px; padding: 1px 7px; border-radius: 999px; font-size: 0.7rem; color: var(--color-text-tertiary); }
    /* Rows expand into their hits and reply, so each one has to look openable. */
    .kb-report-toggle { flex: none; display: flex; margin-left: 8px; color: var(--color-text-tertiary); transition: transform .18s ease, color .15s; }
    .kb-report-row:hover .kb-report-toggle { color: var(--color-text-secondary); }
    .kb-report-row.open .kb-report-toggle { transform: rotate(180deg); }
    .kb-report-hits { display: none; flex-direction: column; gap: 2px; padding: 2px 8px 8px 21px; }
    .kb-report-hits.open { display: flex; }
    .kb-report-hit { display: flex; align-items: baseline; gap: 8px; font-size: 0.7rem; color: var(--color-text-tertiary); }
    .kb-report-hit-score { flex: none; width: 2.4rem; font-variant-numeric: tabular-nums; }
    .kb-report-hit-title { flex: none; max-width: 45%; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; color: var(--color-text-secondary); }
    .kb-report-hit-path { min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    .kb-modal-head { flex: none; display: flex; align-items: center; justify-content: space-between; margin-bottom: 16px; }
    .kb-modal-title { margin: 0; font-size: 1.0625rem; font-weight: 600; color: var(--color-text-primary); }
    .kb-modal-foot { flex: none; display: flex; justify-content: flex-end; margin-top: 16px; }
    .kb-fail-list { display: flex; flex-direction: column; gap: 8px; overflow: auto; }
    .kb-fail { padding: 10px 12px; border-radius: 10px; background: var(--color-bg-secondary); }
    .kb-fail-file { font-size: 0.8125rem; font-weight: 500; color: var(--color-text-primary); word-break: break-all; }
    .kb-fail-err { font-size: 0.75rem; color: var(--color-error); margin-top: 2px; }
    .kb-pick-hint { margin: 0 0 12px; font-size: 0.8125rem; color: var(--color-text-secondary); }
    .kb-pick-list { display: flex; flex-direction: column; overflow: auto; border: 1px solid var(--color-border-primary); border-radius: 10px; }
    .kb-pick-icon { flex: none; opacity: .7; }
    .kb-pick { display: flex; align-items: center; gap: 10px; padding: 8px 12px; cursor: pointer; font-size: 0.8125rem; }
    .kb-pick + .kb-pick { border-top: 1px solid var(--color-border-primary); }
    .kb-pick:hover { background: var(--color-bg-secondary); }
    .kb-pick input { margin: 0; accent-color: ${ACCENT}; flex: none; }
    .kb-pick-name { flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; color: var(--color-text-primary); }
    .kb-move-list { max-height: 50vh; padding: 4px; gap: 1px; }
    .kb-pick-folder { display: flex; align-items: center; gap: 8px; width: 100%; min-height: 34px; padding-right: 12px; border: none; border-radius: 7px; background: transparent; font: inherit; font-size: 0.8125rem; color: var(--color-text-primary); text-align: left; cursor: pointer; }
    .kb-pick-folder:not(:disabled):hover { background: var(--color-bg-hover); }
    .kb-pick-folder.active { background: color-mix(in srgb, ${ACCENT} 10%, transparent); color: ${ACCENT}; }
    .kb-pick-folder:disabled { cursor: default; color: var(--color-text-tertiary); }
    .kb-pick-foot { gap: 8px; }
    .kb-pick-foot .kb-btn:disabled { opacity: .5; cursor: not-allowed; }
    .kb-recall-form { display: flex; gap: 10px; }
    .kb-recall-field { position: relative; flex: 1; display: flex; align-items: center; }
    .kb-recall-icon { position: absolute; left: 12px; color: var(--color-text-tertiary); pointer-events: none; }
    .kb-recall-input { width: 100%; height: 40px; padding: 0 2.5rem 0 38px; border-radius: 10px; border: 1px solid var(--color-border-primary); background: var(--color-bg-primary); color: var(--color-text-primary); font-size: 0.875rem; outline: none; }
    .kb-recall-input::-webkit-search-cancel-button,
    .kb-recall-input::-webkit-search-decoration { -webkit-appearance: none; appearance: none; }
    .kb-recall-input:focus { border-color: ${ACCENT}; box-shadow: 0 0 0 3px color-mix(in srgb, ${ACCENT} 15%, transparent); }
    .kb-recall-form .kb-btn { height: 40px; padding: 0 16px; border-radius: 8px; }
    .kb-recall-hist-btn { position: absolute; right: 6px; z-index: 1; display: flex; align-items: center; justify-content: center; width: 1.75rem; height: 1.75rem; border: none; border-radius: 7px; background: none; color: var(--color-text-secondary); cursor: pointer; transition: background .15s, color .15s; }
    .kb-recall-hist-btn:hover { background: color-mix(in srgb, var(--color-accent-primary) 8%, transparent); color: var(--color-accent-primary); }
    .kb-recall-history { position: absolute; left: 0; right: 0; top: calc(100% + 6px); z-index: 8; display: none; flex-direction: column; padding: 6px; background: var(--color-bg-primary); border: 1px solid var(--color-border-primary); border-radius: 10px; box-shadow: 0 12px 28px rgba(0, 0, 0, .14); }
    .kb-recall-history.open { display: flex; }
    .kb-recall-hist-head { display: flex; align-items: center; justify-content: space-between; padding: 2px 8px 6px; font-size: 0.75rem; color: var(--color-text-tertiary); }
    .kb-recall-hist-clear { border: none; padding: 0; background: none; font: inherit; color: var(--color-text-tertiary); cursor: pointer; }
    .kb-recall-hist-clear:hover { color: var(--color-accent-primary); }
    .kb-recall-hist-item { display: flex; align-items: center; gap: 10px; height: 2.125rem; padding: 0 8px; border: none; border-radius: 7px; background: none; font: inherit; font-size: 0.875rem; color: var(--color-text-primary); text-align: left; cursor: pointer; }
    .kb-recall-hist-item:hover { background: color-mix(in srgb, var(--color-accent-primary) 8%, transparent); }
    .kb-recall-hist-icon { flex: none; color: var(--color-text-tertiary); }
    .kb-recall-hist-text { min-width: 0; overflow: hidden; white-space: nowrap; text-overflow: ellipsis; }
    .kb-recall-results { flex: 1; min-height: 0; overflow: auto; margin: 16px -4px 0; padding: 0 4px; display: flex; flex-direction: column; gap: 10px; }
    .kb-recall-empty { flex: 1; display: flex; flex-direction: column; align-items: center; justify-content: center; text-align: center; padding: 32px 16px; color: var(--color-text-tertiary); }
    .kb-recall-empty-icon { opacity: .45; margin-bottom: 14px; }
    .kb-recall-empty-title { font-size: 0.9375rem; color: var(--color-text-secondary); }
    .kb-recall-empty-sub { font-size: 0.8125rem; margin-top: 6px; }
    .kb-recall-loading { flex: 1; display: flex; align-items: center; justify-content: center; }
    .kb-recall-hint { font-size: 0.75rem; color: var(--color-text-tertiary); }
    .kb-hit { display: block; width: 100%; text-align: left; font: inherit; color: inherit; background: var(--color-bg-primary); border: 1px solid var(--color-border-primary); border-radius: 12px; padding: 12px 14px; cursor: pointer; transition: border-color .12s, background .12s; }
    .kb-hit:hover { background: var(--color-bg-hover); }
    .kb-hit:not(.used) { opacity: .7; }
    .kb-hit-head { display: flex; align-items: center; gap: 8px; margin-bottom: 6px; min-width: 0; }
    .kb-hit-rank { display: inline-flex; align-items: center; justify-content: center; width: 20px; height: 20px; border-radius: 6px; font-size: 0.6875rem; font-weight: 600; background: var(--color-bg-secondary); color: var(--color-text-tertiary); flex-shrink: 0; }
    .kb-hit.used .kb-hit-rank { background: color-mix(in srgb, ${ACCENT} 12%, transparent); color: ${ACCENT}; }
    .kb-hit-title { font-size: 0.875rem; font-weight: 500; color: var(--color-text-primary); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; min-width: 0; }
    .kb-hit-folder { max-width: 220px; overflow: hidden; text-overflow: ellipsis; flex-shrink: 1; }
    .kb-spacer { flex: 1; }
    .kb-hit-score { display: inline-flex; align-items: center; gap: 6px; font-size: 0.75rem; color: var(--color-text-tertiary); font-variant-numeric: tabular-nums; flex-shrink: 0; }
    .kb-hit-bar { width: 48px; height: 4px; border-radius: 2px; background: var(--color-bg-secondary); overflow: hidden; }
    .kb-hit-bar > span { display: block; height: 100%; background: ${ACCENT}; border-radius: 2px; }
    .kb-hit-text { font-size: 0.8125rem; color: var(--color-text-secondary); line-height: 1.65; white-space: pre-wrap; display: -webkit-box; -webkit-line-clamp: 3; -webkit-box-orient: vertical; overflow: hidden; }
    .kb-hit.expanded .kb-hit-text { display: block; -webkit-line-clamp: unset; overflow: visible; }
    .kb-hit-toggle { display: flex; flex: none; color: var(--color-text-tertiary); transition: transform .18s ease, color .15s; }
    .kb-hit:hover .kb-hit-toggle { color: var(--color-text-secondary); }
    .kb-hit.expanded .kb-hit-toggle { transform: rotate(180deg); }
  `;
  document.head.appendChild(style);
})();
