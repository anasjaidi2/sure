require "test_helper"

class ZakatMarketPricesTest < ActiveSupport::TestCase
  setup do
    @date = Date.new(2025, 1, 2)
    @day = @date.iso8601
    @metals = stub_request(:get, Zakat::MarketPrices::METALS_URL)
      .with(query: { api_key: "test-key", start_date: (@date - 1).iso8601, end_date: @day })
    @fx = stub_request(:get, Zakat::MarketPrices::USD_ILS_URL)
      .with(query: { startPeriod: @day, endPeriod: @day, format: "csv" })
  end

  test "uses quotes and exchange rates for the requested date and converts ounces to grams" do
    @metals.to_return(body: metal_response)
    @fx.to_return(body: fx_response)

    result = prices

    assert_equal @date, result.date
    assert_equal BigDecimal("2332.12"), result.gold
    assert_equal BigDecimal("27.53"), result.silver
    assert_equal BigDecimal("3.65"), result.usd_ils
    assert_in_delta 273.68, result.ils_per_gram(result.gold), 0.01
    assert_equal :available, result.metals_status
    assert_equal :available, result.fx_status
  end

  test "rejects neighboring dates and rates in the wrong direction" do
    @metals.to_return(body: metal_response(date: (@date - 1).iso8601))
    @fx.to_return(body: fx_response(base: "ILS", counter: "USD"))

    result = prices

    assert_nil result.gold
    assert_nil result.usd_ils
    assert_equal :missing, result.metals_status
    assert_equal :missing, result.fx_status
  end

  test "keeps metal prices available on a day with no published exchange rate" do
    @metals.to_return(body: metal_response)
    @fx.to_return(status: 404)

    result = prices

    assert_equal BigDecimal("27.53"), result.silver
    assert_nil result.ils_per_gram(result.silver)
    assert_equal :missing, result.fx_status
  end

  test "makes no metals request when the key is absent" do
    @fx.to_return(body: fx_response)

    result = Zakat::MarketPrices.new(date: @date, metals_api_key: nil).call

    assert_equal :unconfigured, result.metals_status
    assert_equal BigDecimal("3.65"), result.usd_ils
    assert_not_requested @metals
  end

  test "reports a provider failure while retaining prices from the other provider" do
    @metals.to_return(status: 503, body: "test-key")
    @fx.to_return(body: fx_response)

    assert_difference "DebugLogEntry.count", 1 do
      result = prices
      assert_equal :unavailable, result.metals_status
      assert_equal :available, result.fx_status
    end
    entry = DebugLogEntry.find_by!(source: "zakat_market_prices", provider_key: "metals_dev")
    assert_not_includes entry.attributes.to_s, "test-key"
  end

  private

    def prices
      Zakat::MarketPrices.new(date: @date, metals_api_key: "test-key").call
    end

    def metal_response(date: @day)
      { status: "success", currency: "USD", unit: "toz",
        rates: { date => { date:, metals: { gold: 2332.12, silver: 27.53 } } } }.to_json
    end

    def fx_response(base: "USD", counter: "ILS")
      "SERIES_CODE,BASE_CURRENCY,COUNTER_CURRENCY,DATA_TYPE,TIME_PERIOD,OBS_VALUE\nRER_USD_ILS,#{base},#{counter},OF00,#{@day},3.65\n"
    end
end
