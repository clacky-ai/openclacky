# frozen_string_literal: true

require_relative "../../oauth/credential_store"

module Clacky
  module Mcp
    module OAuth
      # MCP servers keep their credentials in their own namespace so that a
      # revoked server credential is not confused with a model-provider one.
      class CredentialStore < Clacky::OAuth::CredentialStore
        class Error < Clacky::OAuth::CredentialStore::Error; end

        def initialize(server_name:, home: Dir.home)
          super(
            key:         server_name,
            dir:         File.join(File.expand_path(home), ".clacky", "mcp", "oauth"),
            error_class: Error
          )
        end
      end
    end
  end
end
