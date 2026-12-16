# frozen_string_literal: true

module Clacky
  module Computer
    # Turns the accessibility tree a backend read into the numbered, compact text
    # the model looks at. No OS APIs here: every method takes plain hashes so the
    # formatting and numbering rules stay testable on any platform.
    #
    # A node is a hash with symbolized keys:
    #   { role:, title:, value:, description:, placeholder:, enabled:, focused:,
    #     actions:, rect: [x, y, w, h], children: [...] }
    module AXTree
      # Containers that carry no meaning of their own: their line is dropped and
      # their children move up a level, unless they have something to say.
      QUIET_ROLES = %w[
        AXApplication AXGroup AXScrollArea AXSplitGroup AXLayoutArea AXLayoutItem
        AXUnknown AXGenericElement AXList AXOutline AXTable AXRow AXColumn AXBrowser
        AXMenu AXMenuBar AXToolbar AXSidebar AXGrowArea AXSplitter AXRevealIndicator
      ].freeze

      TEXT_LIMIT = 60
      DEFAULT_MAX_DEPTH = 10
      DEFAULT_MAX_ELEMENTS = 200

      module_function

      def show?(node)
        return true unless QUIET_ROLES.include?(node[:role].to_s)

        %i[title value description placeholder].any? { |key| !node[key].to_s.empty? } ||
          !Array(node[:actions]).empty?
      end

      # Walks the nested tree depth-first, numbering every node that will be
      # printed. `path` is the index chain of AXChildren from the app element —
      # the only handle that survives between processes.
      def flatten(root, max_depth: DEFAULT_MAX_DEPTH, max_elements: DEFAULT_MAX_ELEMENTS)
        nodes = []
        visit = lambda do |node, path, depth|
          return if nodes.length >= max_elements

          shown = show?(node)
          if shown
            nodes << node.reject { |key, _| key == :children }
                        .merge(id: nodes.length + 1, depth: depth, path: path)
          end
          return if depth >= max_depth

          Array(node[:children]).each_with_index do |child, index|
            break if nodes.length >= max_elements

            visit.call(child, path + [index], shown ? depth + 1 : depth)
          end
        end
        visit.call(root, [], 0)
        nodes
      end

      def render(nodes)
        nodes.map { |node| render_node(node) }.join("\n")
      end

      def render_node(node)
        parts = [+"#{node[:id]} #{role_label(node[:role])}"]
        parts << quote(node[:title]) unless blank?(node[:title])
        parts << "value=#{quote(node[:value])}" unless blank?(node[:value])
        parts << "desc=#{quote(node[:description])}" unless blank?(node[:description])
        parts << "hint=#{quote(node[:placeholder])}" unless blank?(node[:placeholder])
        parts << rect_label(node[:rect]) if node[:rect]
        parts << "focused" if node[:focused]
        parts << "disabled" if node[:enabled] == false
        actions = Array(node[:actions])
        parts << "{#{actions.join(',')}}" unless actions.empty?
        "#{'  ' * node[:depth].to_i}#{parts.compact.join(' ')}"
      end

      # The slice of a node that has to survive in the state file so a later
      # process can find the same element again and check it is still the same.
      # `name` is the label the user would call the element by: title, or the
      # description icon-only buttons use (Calculator labels every key that way).
      def index(nodes)
        nodes.each_with_object({}) do |node, result|
          result[node[:id].to_s] = {
            "path" => node[:path],
            "role" => node[:role].to_s,
            "name" => (node[:title] || node[:description]).to_s,
            "rect" => node[:rect]
          }
        end
      end

      def role_label(role)
        role.to_s.sub(/\AAX/, "").downcase
      end

      def rect_label(rect)
        x, y, w, h = rect
        "(#{x.round},#{y.round} #{w.round}x#{h.round})"
      end

      def quote(text)
        cleaned = text.to_s.gsub(/\s+/, " ").strip.gsub('"', "'")
        cleaned = "#{cleaned[0, TEXT_LIMIT]}…" if cleaned.length > TEXT_LIMIT
        "\"#{cleaned}\""
      end

      def blank?(value)
        value.nil? || value.to_s.empty?
      end
    end
  end
end
