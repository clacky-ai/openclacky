# frozen_string_literal: true

module Clacky
  module Utils
    # Renders elapsed seconds the way a reader expects: `45.2s`, `30m 25s`, `2h 5m`.
    #
    # A bare second count stops being readable once a task runs for minutes
    # (`1825.5s` takes a moment to decode), so anything past a minute switches
    # to the bigger units and drops an empty remainder (`30m`, not `30m 0s`).
    # The WebUI mirrors this table in web/utils.js (`Duration.format`); both
    # sides are pinned by the same expectation list in the specs.
    module Duration
      def self.format(seconds, decimals: 1)
        return "" if seconds.nil?

        # Round before picking a unit so 59.96 renders as `1m`, not `60.0s`.
        total = [seconds.to_f, 0.0].max.round(decimals)
        return "#{total == total.to_i ? total.to_i : total}s" if total < 60

        whole = total.round
        if whole >= 3600
          hours, rest = whole.divmod(3600)
          minutes = rest / 60
          return minutes.zero? ? "#{hours}h" : "#{hours}h #{minutes}m"
        end

        minutes, secs = whole.divmod(60)
        secs.zero? ? "#{minutes}m" : "#{minutes}m #{secs}s"
      end
    end
  end
end
