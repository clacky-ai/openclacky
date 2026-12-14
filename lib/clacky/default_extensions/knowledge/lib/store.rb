# frozen_string_literal: true

require "yaml"
require "json"
require "date"
require "time"
require "fileutils"

module Clacky
  module Knowledge
    # Reads a knowledge pack from disk:
    #
    #   <root>/kb.yml            version / enabled / tuning
    #   <root>/entries/**/*.md   one document per file, optional YAML frontmatter
    #
    # Sub-folders of entries/ are the user-facing structure (book → chapter →
    # …, any depth); `folder` is an entry's folder relative to entries/ ("" =
    # top level). Retrieval ignores folders and always covers everything.
    #
    # Frontmatter keys: id, title, source. Missing id falls back to the path
    # relative to entries/ (without .md); missing title to the file name. A
    # legacy `category` key is ignored.
    class Store
      Entry = Struct.new(:id, :title, :folder, :source, :path, :body, keyword_init: true)

      # Key for the top level in order.json; folders use their relative path.
      ROOT_ORDER_KEY = "/"

      attr_reader :root

      def initialize(root)
        @root = File.expand_path(root)
      end

      def config_path
        File.join(@root, "kb.yml")
      end

      def entries_dir
        File.join(@root, "entries")
      end

      # Question log for the statistics page, one file per month. Kept out of
      # entries/ so it is never indexed as a document, and so a monthly file
      # stays small enough to parse in milliseconds.
      def stats_dir
        File.join(@root, "stats")
      end

      def stats_path(time = Time.now)
        File.join(stats_dir, "#{time.strftime('%Y-%m')}.jsonl")
      end

      def config
        return {} unless File.file?(config_path)
        data = YAML.safe_load(File.read(config_path, encoding: "UTF-8"), permitted_classes: [Date, Time])
        data.is_a?(Hash) ? data : {}
      end

      # On as soon as entries/ holds a .md file; kb.yml is optional and only
      # needed to switch it off (enabled: false) or tune it.
      def enabled?
        config["enabled"] != false && entry_paths.any?
      end

      # Create entries/ so users have an obvious place to drop files.
      def ensure_dirs!
        FileUtils.mkdir_p(entries_dir)
      rescue SystemCallError
        nil
      end

      def entry_paths
        Dir.glob(File.join(entries_dir, "**", "*.md")).sort
      end

      # Every folder under entries/ (empty ones included), relative, in the
      # order the owner dragged them; folders never dragged stay in name order.
      # Parents always come before their children (depth-first).
      def folders
        order = folder_order
        children = Hash.new { |h, k| h[k] = [] }
        Dir.glob(File.join(entries_dir, "**", "*/")).each do |d|
          rel = relative(d.chomp("/"))
          next if rel.split("/").any? { |s| s.start_with?(".") }
          children[folder_parent(rel)] << rel
        end
        out = []
        walk = lambda do |parent|
          names = order[folder_order_key(parent)] || []
          children[parent]
            .sort_by { |rel| [names.index(folder_name(rel)) || names.size, rel] }
            .each do |rel|
              out << rel
              walk.call(rel)
            end
        end
        walk.call("")
        out
      end

      # ── Folder order (management panel) ────────────────────────────────
      # Dragging folders in the panel saves their order beside recall_cases.json:
      #   { "/": ["top-level folder", …], "客家文化": ["chapter", …] }
      # The key is the parent folder's relative path ("/" for the top level) and
      # the value is that level's children in display order. Only the levels the
      # owner rearranged appear; anything unlisted keeps the name order, so a
      # new or hand-made folder needs no entry.
      def order_path
        File.join(@root, "order.json")
      end

      def folder_order
        return {} unless File.file?(order_path)

        data = JSON.parse(File.read(order_path, encoding: "UTF-8"))
        return {} unless data.is_a?(Hash)

        data.each_with_object({}) do |(parent, names), out|
          list = clean_folder_names(names)
          next if list.empty?

          # "" was the top-level key in earlier versions; "/" wins if both exist.
          key = folder_order_key(parent)
          out[key] = list if !out.key?(key) || parent.to_s == ROOT_ORDER_KEY
        end
      rescue JSON::ParserError, SystemCallError
        {}
      end

      # Whole-list replace for one level. The panel sends every child it shows,
      # so a renamed / deleted folder drops out of the file on its own. Written
      # atomically: a half-written order.json would silently fall back to name
      # order on every reload.
      def save_folder_order(parent, names)
        map = folder_order
        key = folder_order_key(parent)
        list = clean_folder_names(names)
        if list.empty?
          map.delete(key)
        else
          map[key] = list
        end
        write_order(map)
        map
      end

      private def clean_folder_names(names)
        Array(names).map { |n| n.to_s.strip }.reject(&:empty?).uniq
      end

      private def folder_order_key(parent)
        rel = parent.to_s
        rel.empty? ? ROOT_ORDER_KEY : rel
      end

      private def write_order(map)
        FileUtils.mkdir_p(@root)
        tmp = "#{order_path}.tmp-#{Process.pid}"
        File.write(tmp, JSON.pretty_generate(map))
        File.rename(tmp, order_path)
      ensure
        File.delete(tmp) if tmp && File.exist?(tmp)
      end

      private def folder_name(rel)
        i = rel.rindex("/")
        i ? rel[(i + 1)..] : rel
      end

      private def folder_parent(rel)
        i = rel.rindex("/")
        i ? rel[0...i] : ""
      end

      # Cheap fingerprint used to decide whether the index must be rebuilt.
      def signature
        [config_path, *entry_paths].map { |p| File.file?(p) ? [p, File.mtime(p).to_f, File.size(p)] : [p] }
      end

      def entries
        entry_paths.map { |path| load_entry(path) }
      end

      # ── Recall test case list ──────────────────────────────────────────
      # Questions the owner re-runs after editing documents. Kept beside
      # kb.yml rather than inside entries/ so it is never indexed as a
      # document, and so it travels with the knowledge folder (backups too).
      #
      # A case is a hash with "q" plus optional grading fields:
      #   expect  entry paths / ids / titles that must appear in the top-k hits
      #   must    facts the answer has to contain (checked at answer level)
      #   forbid  phrases that must never appear (hard failure)
      #   type    free-form label, e.g. 直答 / 易混淆 / 无答案
      # A bare string is still accepted and stored as a question-only case.
      MAX_CASES = 500
      MAX_CASE_CHARS = 300
      MAX_CASE_TERMS = 20

      def cases_path
        File.join(@root, "recall_cases.json")
      end

      def recall_cases
        return [] unless File.file?(cases_path)

        data = JSON.parse(File.read(cases_path, encoding: "UTF-8"))
        data = data["cases"] if data.is_a?(Hash)
        return [] unless data.is_a?(Array)

        normalize_cases(data)
      rescue JSON::ParserError, SystemCallError
        []
      end

      # Over the cap raises rather than truncating: a question that silently
      # vanishes from the list looks saved and is gone for good.
      def save_recall_cases(list)
        cleaned = normalize_cases(list)
        if cleaned.size > MAX_CASES
          raise ArgumentError, "at most #{MAX_CASES} test questions (got #{cleaned.size})"
        end

        FileUtils.mkdir_p(@root)
        File.write(cases_path, JSON.pretty_generate(cleaned))
        cleaned
      end

      private def normalize_cases(list)
        Array(list).map { |item| normalize_case(item) }.compact.uniq { |c| c["q"] }
      end

      private def normalize_case(item)
        case item
        when Hash
          src = item.each_with_object({}) { |(key, value), out| out[key.to_s] = value }
          q = clean_text(src["q"])
          return nil if q.empty?

          out = { "q" => q }
          expect = clean_lines(src["expect"])
          out["expect"] = expect unless expect.empty?
          %w[must forbid].each do |key|
            terms = clean_terms(src[key])
            out[key] = terms unless terms.empty?
          end
          type = clean_text(src["type"])
          out["type"] = type unless type.empty?
          out
        else
          q = clean_text(item)
          q.empty? ? nil : { "q" => q }
        end
      end

      private def clean_text(value)
        value.to_s.strip[0, MAX_CASE_CHARS].to_s.strip
      end

      # Entry references may contain "/" (and a title may contain a comma), so
      # expect is split on newlines only.
      private def clean_lines(value)
        list = value.is_a?(String) ? value.split(/\r?\n/) : Array(value)
        list.map { |v| clean_text(v) }.reject(&:empty?).uniq.first(MAX_CASE_TERMS)
      end

      private def clean_terms(value)
        list = value.is_a?(String) ? value.split(/[\r\n,，、;；]+/) : Array(value)
        list.map { |v| clean_text(v) }.reject(&:empty?).uniq.first(MAX_CASE_TERMS)
      end

      def find(id)
        entries.find { |e| e.id == id.to_s }
      end

      # ── Writes (management panel) ──────────────────────────────────────
      # Entries are addressed by their path relative to entries/ ("a/b.md"),
      # not by id: ids come from user-editable frontmatter and may collide.

      class PathError < StandardError; end

      # Absolute path for a relative entry path; raises PathError unless it is
      # a .md file strictly inside entries/ (no "..", no absolute paths).
      def resolve(rel)
        rel = rel.to_s.strip
        raise PathError, "path required" if rel.empty?
        raise PathError, "must be a .md file" unless rel.end_with?(".md")
        base = File.expand_path(entries_dir)
        abs = File.expand_path(rel, base)
        raise PathError, "path escapes entries/" unless abs.start_with?(base + File::SEPARATOR)
        abs
      end

      def relative(abs)
        abs.delete_prefix(File.expand_path(entries_dir) + File::SEPARATOR)
      end

      # Absolute path for a relative folder ("" / nil = entries/ itself);
      # raises PathError if it escapes entries/.
      def resolve_folder(rel)
        rel = rel.to_s.strip.delete_prefix("/").chomp("/")
        base = File.expand_path(entries_dir)
        return base if rel.empty?
        abs = File.expand_path(rel, base)
        raise PathError, "path escapes entries/" unless abs.start_with?(base + File::SEPARATOR)
        abs
      end

      # Folder of an entry relative to entries/, "" for the top level.
      def folder_of(abs)
        dir = File.dirname(abs)
        dir == File.expand_path(entries_dir) ? "" : relative(dir)
      end

      def load(rel)
        abs = resolve(rel)
        File.file?(abs) ? load_entry(abs) : nil
      end

      # Create (rel nil) or overwrite (rel given) an entry. Frontmatter keys the
      # panel does not edit (e.g. a hand-written id) are preserved on update.
      # New entries go to entries/<folder>/<title>.md, de-duplicated; the
      # folder path is sanitised segment by segment and created as needed.
      # Returns the relative path written.
      def save(rel: nil, folder: nil, title:, source: nil, body: "")
        title = title.to_s.strip
        raise PathError, "title required" if title.empty?

        if rel.to_s.strip.empty?
          abs = unique_path(File.join(*[safe_folder(folder), "#{safe_segment(title) || 'untitled'}.md"].reject(&:empty?)))
          meta = {}
        else
          abs = resolve(rel)
          meta = File.file?(abs) ? split_frontmatter(File.read(abs, encoding: "UTF-8").scrub(""))[0] : {}
        end

        meta = meta.reject { |k, _v| k == "category" }.merge("title" => title, "source" => blank_to_nil(source))
        meta.delete_if { |_k, v| v.nil? }
        FileUtils.mkdir_p(File.dirname(abs))
        front = meta.empty? ? "" : "#{YAML.dump(meta)}---\n\n"
        File.write(abs, "#{front}#{body.to_s.strip}\n")
        relative(abs)
      end

      # Soft delete: move into the shared ~/.clacky/trash with the same
      # metadata sidecar safe_rm writes, so the file stays recoverable. The
      # folder is kept even when it becomes empty — folders are user-made.
      def trash(rel, trash_dir:)
        abs = resolve(rel)
        raise PathError, "not found" unless File.file?(abs)
        FileUtils.mkdir_p(trash_dir)
        dest = File.join(trash_dir, "#{File.basename(abs)}_deleted_#{Time.now.strftime('%Y%m%d_%H%M%S_%N')}")
        size = File.size(abs)
        FileUtils.mv(abs, dest)
        File.write("#{dest}.metadata.json", JSON.generate(
          original_path: abs, trash_directory: trash_dir, deleted_at: Time.now.utc.iso8601,
          deleted_by: "knowledge_panel", file_size: size, file_type: ".md", file_mode: "644"
        ))
        dest
      end

      # Move an entry into another folder (same file name, de-duplicated).
      # Returns the new relative path.
      def move(rel, folder)
        abs = resolve(rel)
        raise PathError, "not found" unless File.file?(abs)
        dir = resolve_folder(safe_folder(folder))
        return rel if File.dirname(abs) == dir
        dest = unique_path(File.join(*[safe_folder(folder), File.basename(abs)].reject(&:empty?)))
        FileUtils.mkdir_p(File.dirname(dest))
        FileUtils.mv(abs, dest)
        relative(dest)
      end

      # ── Folders ────────────────────────────────────────────────────────

      # Create <parent>/<name>. Returns its relative path.
      def create_folder(parent, name)
        seg = safe_segment(name)
        raise PathError, "name required" unless seg
        abs = File.join(resolve_folder(parent), seg)
        raise PathError, "already exists" if File.exist?(abs)
        FileUtils.mkdir_p(abs)
        relative(abs)
      end

      # Rename a folder in place. Returns its new relative path.
      def rename_folder(rel, name)
        abs = existing_folder(rel)
        seg = safe_segment(name)
        raise PathError, "name required" unless seg
        dest = File.join(File.dirname(abs), seg)
        return relative(abs) if dest == abs
        raise PathError, "already exists" if File.exist?(dest)
        File.rename(abs, dest)
        relative(dest)
      end

      # Soft-delete a folder and everything in it (same trash as entries).
      def trash_folder(rel, trash_dir:)
        abs = existing_folder(rel)
        FileUtils.mkdir_p(trash_dir)
        dest = File.join(trash_dir, "#{File.basename(abs)}_deleted_#{Time.now.strftime('%Y%m%d_%H%M%S_%N')}")
        FileUtils.mv(abs, dest)
        File.write("#{dest}.metadata.json", JSON.generate(
          original_path: abs, trash_directory: trash_dir, deleted_at: Time.now.utc.iso8601,
          deleted_by: "knowledge_panel", file_size: 0, file_type: "directory", file_mode: "755"
        ))
        dest
      end

      # Split a "---" frontmatter block off raw markdown → [meta, body].
      def parse_markdown(raw)
        split_frontmatter(raw.to_s)
      end

      # File/dir-name safe version of a user label; keeps CJK, drops path
      # separators and characters Windows/macOS reject. nil when blank.
      private def safe_segment(name)
        s = name.to_s.strip.gsub(%r{[/\\:*?"<>|\x00-\x1f]}, "-").gsub(/\A\.+/, "").strip
        s = s[0, 80]
        s.empty? ? nil : s
      end

      # "a / b:c/../d" → "a/b-c/d": each segment made safe, blanks and dot
      # segments dropped. "" for the top level.
      private def safe_folder(path)
        path.to_s.split(%r{[/\\]}).filter_map { |s| safe_segment(s) }.join("/")
      end

      private def existing_folder(rel)
        raise PathError, "folder required" if rel.to_s.strip.delete_prefix("/").chomp("/").empty?
        abs = resolve_folder(rel)
        raise PathError, "not found" unless File.directory?(abs)
        abs
      end

      private def unique_path(rel)
        abs = resolve(rel)
        stem = abs.delete_suffix(".md")
        n = 1
        abs = "#{stem}-#{n += 1}.md" while File.exist?(abs)
        abs
      end

      private def blank_to_nil(v)
        s = v.to_s.strip
        s.empty? ? nil : s
      end

      private def load_entry(path)
        raw = File.read(path, encoding: "UTF-8").scrub("")
        meta, body = split_frontmatter(raw)
        rel = path.delete_prefix(entries_dir + "/").delete_suffix(".md")
        Entry.new(
          id: (meta["id"] || rel).to_s,
          title: (meta["title"] || File.basename(rel)).to_s,
          folder: folder_of(path),
          source: meta["source"]&.to_s,
          path: path,
          body: body
        )
      end

      private def split_frontmatter(raw)
        match = raw.match(/\A---\s*\n(.*?)\n---\s*(?:\n|\z)/m)
        return [{}, raw] unless match
        meta = YAML.safe_load(match[1], permitted_classes: [Date, Time])
        [meta.is_a?(Hash) ? meta : {}, match.post_match]
      rescue Psych::Exception
        [{}, raw]
      end
    end
  end
end
