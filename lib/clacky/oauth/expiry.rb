# frozen_string_literal: true

module Clacky
  module OAuth
    # Normalizes token lifetime fields across OAuth backends.
    #
    # Standard OAuth returns `expires_in` as a relative number of seconds.
    # MiniMax returns `expired_in` as an absolute Unix timestamp in
    # milliseconds; some gateways return a seconds-epoch instead. Resolve any
    # of those shapes to a relative number of seconds from `now`.
    module Expiry
      RELATIVE_SECONDS_LIMIT = 1_000_000_000
      ABSOLUTE_MILLISECONDS_LIMIT = 1_000_000_000_000

      module_function

      def seconds(data, now: Time.now.to_i)
        return nil unless data.is_a?(Hash)

        raw = data.key?("expired_in") ? data["expired_in"] : data["expires_in"]
        return nil if raw.nil?

        value = raw.to_i
        return nil if value <= 0

        relative = if value >= ABSOLUTE_MILLISECONDS_LIMIT
                     (value / 1000) - now
                   elsif value >= RELATIVE_SECONDS_LIMIT
                     value - now
                   else
                     value
                   end
        relative.positive? ? relative : nil
      end
    end
  end
end
