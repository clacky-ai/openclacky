# frozen_string_literal: true

require "tty-markdown"

# tty-markdown calls URI.parse on every link href, only to detect mailto:
# links. A file:// link whose path holds Chinese characters is not ASCII, so
# URI.parse raises URI::InvalidURIError and the renderer falls back to raw
# text for the whole message. A non-ASCII href can never be a mailto: link,
# so render it as a plain link instead of aborting the parse.
module Clacky
  module UI2
    module TTYMarkdownLinkPatch
      private def convert_a(el, opts)
        super
      rescue URI::InvalidURIError
        render_link_without_uri(el, opts)
      end

      private def render_link_without_uri(el, opts)
        href = el.attr["href"].to_s
        result = []

        if el.children.size == 1 && el.children[0].type == :text &&
           el.children[0].value == href
          result << @pastel.decorate(href, *@theme[:link])
        elsif el.children.size > 0 &&
              (el.children[0].type != :text || !el.children[0].value.strip.empty?)
          result << inner(el, opts).join
          result << " #{@symbols[:arrow]} "
          result << @pastel.decorate(href, *@theme[:link])
        end

        result
      end
    end
  end
end

TTY::Markdown::Converter.prepend(Clacky::UI2::TTYMarkdownLinkPatch)
