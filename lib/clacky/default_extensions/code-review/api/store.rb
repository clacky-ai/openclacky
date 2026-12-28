# frozen_string_literal: true

require "json"
require "fileutils"

module Clacky
  module CodeReview
    # The shipped GitHub App client ID is public; development can override it via the environment.
    DEFAULT_GITHUB_CLIENT_ID = "Iv23liOieTQbTGh579af" unless defined?(DEFAULT_GITHUB_CLIENT_ID)

    # Owner-level state under ~/.clacky/ext-data/code-review/ so an extension
    # upgrade never wipes the GitHub login.
    class Store
      SETTINGS_FILE = "settings.json"
      TOKEN_FILE = "github_token.json"
      REVIEWS_FILE = "reviews.json"
      MAX_REVIEW_RECORDS = 5000

      class << self
        def reviews_mutex
          @reviews_mutex ||= Mutex.new
        end
      end

      def initialize(dir: nil)
        @dir = dir || Clacky::ExtensionLoader.data_dir_for("code-review")
      end

      attr_reader :dir

      def settings
        data = read_json(File.join(@dir, SETTINGS_FILE))
        data.is_a?(Hash) ? data : {}
      end

      def update_settings(changes)
        merged = settings.dup
        changes.each { |key, value| merged[key.to_s] = value }
        write_private_json(File.join(@dir, SETTINGS_FILE), merged)
        merged
      end

      def github_client_id
        env_value("CLACKY_GITHUB_CLIENT_ID") ||
          settings_value("github_client_id") ||
          DEFAULT_GITHUB_CLIENT_ID.to_s.strip
      end

      # Full token payload: access_token, token_type, scope, account
      # ({ login, name, avatar_url }) so /status does not need a round trip.
      def github_token
        data = read_json(File.join(@dir, TOKEN_FILE))
        data.is_a?(Hash) && !data["access_token"].to_s.empty? ? data : nil
      end

      def save_github_token(payload)
        write_private_json(File.join(@dir, TOKEN_FILE), payload)
      end

      def clear_github_token
        FileUtils.rm_f(File.join(@dir, TOKEN_FILE))
      end

      # Review records keyed by "owner/repo#number".
      def reviews
        data = read_json(File.join(@dir, REVIEWS_FILE))
        data.is_a?(Hash) ? data : {}
      end

      def review(key)
        reviews[key]
      end

      def save_review(key, payload)
        self.class.reviews_mutex.synchronize do
          data = reviews
          data[key] = payload
          write_private_json(File.join(@dir, REVIEWS_FILE), prune_reviews(data))
        end
        payload
      end

      def update_review(key)
        self.class.reviews_mutex.synchronize do
          data = reviews
          record = data[key]
          return nil unless record.is_a?(Hash)

          updated = yield(record)
          data[key] = updated
          write_private_json(File.join(@dir, REVIEWS_FILE), prune_reviews(data))
          updated
        end
      end

      private def settings_value(key)
        value = settings[key].to_s.strip
        value.empty? ? nil : value
      end

      private def env_value(name)
        value = ENV[name].to_s.strip
        value.empty? ? nil : value
      end

      # Running records always survive (their status drives the panel and the
      # session can still be resumed); finished ones keep only the newest.
      private def prune_reviews(data)
        return data if data.size <= MAX_REVIEW_RECORDS

        running, finished = data.partition do |_key, record|
          record.is_a?(Hash) && record["status"] == "running"
        end
        budget = MAX_REVIEW_RECORDS - running.size
        kept = budget > 0 ? finished.sort_by { |_key, record| review_stamp(record) }.last(budget) : []
        (running + kept).to_h
      end

      private def review_stamp(record)
        return "" unless record.is_a?(Hash)
        (record["finished_at"] || record["started_at"]).to_s
      end

      private def read_json(path)
        return nil unless File.file?(path)
        JSON.parse(File.read(path))
      rescue JSON::ParserError
        nil
      end

      private def write_private_json(path, payload)
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, JSON.pretty_generate(payload) + "\n")
        File.chmod(0o600, path)
      end
    end
  end
end
