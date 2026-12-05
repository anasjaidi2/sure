require "json"
require "minitest/autorun"

%w[civil_hijri cash_assessment dated_exchange assessment_v1].each do |name|
  require_relative "../../../app/models/zakat/#{name}"
end

class ZakatAssessmentV1Test < Minitest::Test
  def setup
    @start = Date.new(2025, 12, 14)
    @finish = Date.new(2026, 12, 4)
    @request = { assessment_date: @finish.iso8601, time_zone: "Asia/Gaza", base_currency: "ILS",
      policy_id: Zakat::CashAssessment::POLICY,
      attestation: { hawl_started_on: @start.iso8601, no_material_debt: true, no_total_loss_during_hawl: true } }
    @prices = [ @start, @finish ].to_h do |date|
      [ date, Zakat::CashAssessment::SilverPrice.new(date, "ILS", 5, "fixture-silver", true) ]
    end
    @rates = [ @start, @finish ].to_h do |date|
      [ [ "USD", "ILS", date ], Zakat::DatedExchange::Rate.new("USD", "ILS", date, 4, "fixture-fx") ]
    end
    @accounts = { "ils" => account("ILS", 28_000), "usd" => account("USD", 1000) }
  end

  def test_published_sample_amount_and_retrospective_correction
    initial = evaluate
    assert_equal :calculated, initial[:assessment_status]
    assert_equal "800.00", initial[:display_amount]
    assert_equal @finish.iso8601, initial.dig(:hawl, :anniversary_on)
    assert_equal "fixture-fx", initial[:exchange_rates].last[:source_id]
    @accounts["ils"] = account("ILS", 24_000)
    assert_equal "700.00", evaluate[:display_amount]
  end

  def test_result_matches_the_published_contract_shape_and_sample_amount
    fixture = File.expand_path("../../../docs/zakat/examples/assessment-v1.json", __dir__)
    expected = JSON.parse(File.read(fixture)).fetch("cases").fetch("calculated")
    actual = JSON.parse(JSON.generate(evaluate))

    assert_equal expected.keys.sort, actual.keys.sort
    assert_equal expected.values_at("contract_version", "assessment_status", "display_amount"),
      actual.values_at("contract_version", "assessment_status", "display_amount")
    assert_equal expected.fetch("hawl"), actual.fetch("hawl").reject { |key, _| key == "timeline" }
  end

  def test_timeline_distinguishes_a_gap_from_a_confirmed_depletion_and_return
    @request[:account_ids] = [ "ils" ]
    dip = @start + 2
    recovery = @start + 3
    balances = @accounts.fetch("ils").fetch(:balances)
    balances[dip] = { amount: 0, source_id: "depleted" }
    balances[recovery] = { amount: 2500, source_id: "restored" }

    result = evaluate
    assert_nil result[:display_amount]
    assert_equal [
      { kind: :start, date: @start.iso8601 },
      { kind: :missing_day, date: (@start + 1).iso8601 },
      { kind: :depleted, date: dip.iso8601 },
      { kind: :balance_returned, date: recovery.iso8601 }
    ], result.dig(:hawl, :timeline)
  end

  def test_a_positive_dip_needs_a_silver_quote_for_that_day
    @request[:account_ids] = [ "ils" ]
    dip = @start + 2
    @accounts.fetch("ils").fetch(:balances)[dip] = { amount: 2500, source_id: "dip" }
    refute_includes evaluate.dig(:hawl, :timeline).map { |point| point[:kind] }, :below_nisab

    @prices[dip] = Zakat::CashAssessment::SilverPrice.new(dip, "ILS", 5, "dated-silver", true)
    points = evaluate.dig(:hawl, :timeline)
    assert_includes points, { kind: :below_nisab, date: dip.iso8601 }
    assert_includes points, { kind: :balance_returned, date: @finish.iso8601 }
    assert_equal "700.00", evaluate[:display_amount]
  end

  def test_shows_the_effective_exchange_rate_for_an_authorized_closing_balance
    rate = evaluate.fetch(:items).find { |entry| entry[:id] == "usd" }.fetch(:balance_exchange_rate)
    assert_equal [ "USD", "ILS", "4", @finish.iso8601, "fixture-fx" ],
      rate.values_at(:from_currency, :to_currency, :rate, :as_of, :source_id)

    @request[:account_ids] = [ "ils" ]
    restricted = evaluate
    assert_equal [ "ils" ], restricted.fetch(:items).map { |entry| entry[:id] }
    assert_empty restricted[:exchange_rates]
  end

  def test_currency_gap_is_incomplete_even_with_continuity_attestation
    @rates.delete([ "USD", "ILS", @finish ])
    result = evaluate
    assert_equal :incomplete, result[:assessment_status]
    assert_nil result[:amount]
    assert_nil result[:eligible_amount]
    assert_equal :review_exchange_rate, result[:missing_fields].first[:action]
  end

  def test_scope_is_explicit_and_unauthorized_selections_are_rejected
    @request[:account_ids] = [ "ils" ]
    result = evaluate
    assert_equal :selected_accounts, result[:scope]
    assert_equal [ "ils" ], result[:items].map { |item| item[:id] }
    @request[:account_ids] = [ "not-authorized" ]
    assert_raises(ArgumentError) { evaluate }
  end

  def test_confirmed_loss_overrides_an_attestation
    result = evaluate(total_loss: :confirmed)
    assert_equal :needs_review, result[:assessment_status]
    assert_equal [ :wealth_depleted ], result[:reason_codes]
    assert_nil result[:amount]
  end

  private

    def account(currency, amount)
      balances = [ @start, @finish ].to_h do |date|
        [ date, { amount:, source_id: "cash-fixture" } ]
      end
      { currency:, label: currency, ownership_share: 1, balances: }
    end

    def evaluate(total_loss: :unknown)
      Zakat::AssessmentV1.new(request: @request, assessment_id: "fixture",
        snapshot: { revision: "fixture-1", source: "demo", captured_at: "2026-12-04T08:00:00Z" },
        accounts: @accounts, rates: @rates, silver_prices: @prices, precision: 2,
        eligible_owner: true, total_loss_status: total_loss).call
    end
end
