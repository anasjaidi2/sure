require "bigdecimal"
require "csv"
require "json"

module Zakat
  class MarketPrices
    METALS_URL = "https://api.metals.dev/v1/timeseries"
    USD_ILS_URL = "https://edge.boi.org.il/FusionEdgeServer/sdmx/v2/data/dataflow/BOI.STATISTICS/EXR/1.0/RER_USD_ILS"
    TROY_OUNCE_GRAMS = BigDecimal("31.1034768")

    class InvalidResponse < StandardError; end

    Result = Data.define(:date, :gold, :silver, :usd_ils, :metals_status, :fx_status) do
      def ils_per_gram(usd_per_ounce)
        usd_per_ounce * usd_ils / MarketPrices::TROY_OUNCE_GRAMS if usd_per_ounce && usd_ils
      end
    end

    def initialize(date:, metals_api_key: ENV["ZAKAT_METALS_API_KEY"])
      @date = date
      @metals_api_key = metals_api_key.presence
    end

    def call
      metals, metals_status = if @metals_api_key
        lookup(:metals_dev) { metal_prices }
      else
        [ nil, :unconfigured ]
      end
      fx, fx_status = lookup(:bank_of_israel) { usd_ils_rate }
      Result.new(date: @date, gold: metals&.fetch(:gold), silver: metals&.fetch(:silver), usd_ils: fx, metals_status:, fx_status:)
    end

    private

      def lookup(provider)
        expiry = @date == Date.current ? 15.minutes : 12.hours
        value = Rails.cache.fetch([ "zakat-market-prices-v1", provider, @date.iso8601 ], expires_in: expiry) { yield }
        [ value, value.nil? ? :missing : :available ]
      rescue Faraday::Error, JSON::ParserError, CSV::MalformedCSVError, InvalidResponse => error
        DebugLogEntry.capture(category: "exchange_rates", level: "warn", message: "Zakat market quote lookup failed",
          source: "zakat_market_prices", provider_key: provider, family: Current.family,
          metadata: { date: @date.iso8601, error_type: error.class.name })
        [ nil, :unavailable ]
      end

      def metal_prices
        body = get(METALS_URL, api_key: @metals_api_key, start_date: (@date - 1).iso8601, end_date: @date.iso8601)
        payload = JSON.parse(body, decimal_class: BigDecimal)
        unless payload.is_a?(Hash) && payload.values_at("status", "currency", "unit") == %w[success USD toz] && payload["rates"].is_a?(Hash)
          raise InvalidResponse
        end

        row = payload["rates"][@date.iso8601]
        return unless row.is_a?(Hash) && row["date"] == @date.iso8601 && row["metals"].is_a?(Hash)

        gold = positive_decimal(row["metals"]["gold"])
        silver = positive_decimal(row["metals"]["silver"])
        { gold:, silver: } if gold || silver
      end

      def usd_ils_rate
        date = @date.iso8601
        body = get(USD_ILS_URL, startPeriod: date, endPeriod: date, format: "csv", missing_on_404: true)
        return unless body

        table = CSV.parse(body, headers: true)
        columns = %w[SERIES_CODE BASE_CURRENCY COUNTER_CURRENCY DATA_TYPE TIME_PERIOD OBS_VALUE]
        raise InvalidResponse unless (columns - table.headers).empty?

        row = table.find do |record|
          record.values_at(*columns.first(5)) == [ "RER_USD_ILS", "USD", "ILS", "OF00", date ]
        end
        positive_decimal(row&.[]("OBS_VALUE"))
      end

      def get(url, missing_on_404: false, **params)
        response = Faraday.get(url, params) do |request|
          request.options.open_timeout = 2
          request.options.timeout = 4
        end
        return if missing_on_404 && response.status == 404
        raise InvalidResponse unless response.success?

        response.body
      end

      def positive_decimal(value)
        decimal = BigDecimal(value.to_s, exception: false)
        decimal if decimal&.finite? && decimal.positive?
      end
  end
end
