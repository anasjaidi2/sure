require "test_helper"

class ZakatAssetCalculatorTest < ActiveSupport::TestCase
  test "T11 and T12 use only the pure gold weight, including personal jewelry" do
    assessment = calculate(:gold, :owned_weight, opening_weight: "١٢٠", closing_weight: "120", purity: "18")

    assert_equal :calculated, assessment.status
    assert_equal BigDecimal("90"), assessment.basis
    assert_equal BigDecimal("2.25"), assessment.amount
    assert_equal :grams, assessment.unit
    assert_includes assessment.rule_ids, "R12"
  end

  test "the gold value path reproduces the researched proportional 135 amount" do
    assessment = calculate(:gold, :owned_value, prices.merge(opening_amount: "5400", closing_amount: "5400",
      opening_price: "60", closing_price: "60"))

    assert_equal :calculated, assessment.status
    assert_equal BigDecimal("135"), assessment.amount
    assert_equal "ILS", assessment.unit
  end

  test "threshold is checked before rounding, and combined assets are referred for review" do
    at_threshold = calculate(:gold, :owned_weight, opening_weight: "85", closing_weight: "85", purity: "24")
    assert_equal BigDecimal("2.125"), at_threshold.amount

    recurring_purity = calculate(:gold, :owned_weight, opening_weight: "102", closing_weight: "102", purity: "20")
    assert_equal BigDecimal("85"), recurring_purity.basis
    assert_equal BigDecimal("2.125"), recurring_purity.amount

    below = calculate(:gold, :owned_weight, opening_weight: "85", closing_weight: "84.999999", purity: "24")
    assert_equal :combined_nisab_review, below.reason
    assert_nil below.amount

    silver = calculate(:silver, :owned_weight, opening_weight: "595", closing_weight: "595", purity: "1000")
    assert_equal BigDecimal("14.875"), silver.amount
  end

  test "trade values the owner's inventory share rather than the full valuation" do
    inputs = prices.merge(opening_amount: "50000", closing_amount: "50000", share_percent: "25")
    result = calculate(:inventory, :trading, inputs)

    assert_equal BigDecimal("12500"), result.basis
    assert_equal BigDecimal("312.50"), result.amount
    assert_includes result.rule_ids, "R16"
    assert_equal result.amount, calculate(:gold, :trader, inputs).amount
  end

  test "missing price, malformed ownership, debt and a lost hawl withhold the amount" do
    inputs = prices.merge(opening_amount: "10000", closing_amount: "10000")
    {
      closing_price: [ "0", :closing_price ],
      price_source: [ " ", :price_source ],
      share_percent: [ "101", :share_percent ],
      debt: [ "yes", :debt_review ],
      continuity: [ "no", :continuity_review ],
      assessed_on: [ "2026-12-05", :use_anniversary ],
      started_on: [ "2025-02-30", :started_on ]
    }.each do |field, (value, reason)|
      result = calculate(:vehicle, :trading, inputs.merge(field => value))
      assert_equal reason, result.reason
      assert_nil result.amount
    end

    incomplete = calculate(:gold, :owned_weight, assessed_on: "2026-12-03")
    assert_equal :hawl_incomplete, incomplete.reason
    assert_equal 0, incomplete.amount
  end

  test "cash outside Sure uses dated silver prices without forcing a receipt date" do
    result = calculate(:external_cash, :cash_available, prices.merge(opening_amount: "8000", closing_amount: "10000"))
    assert_equal :calculated, result.status
    assert_equal BigDecimal("250"), result.amount
  end

  test "a payment already in Sure is never added a second time" do
    result = calculate(:vehicle, :sold, receipt_recorded: "yes", closing_amount: "999999")
    assert_equal :represented_in_cash, result.status
    assert_nil result.amount

    inputs = prices.merge(receipt_recorded: "no", received_on: "2026-10-01",
      opening_amount: "٨٬٠٠٠", closing_amount: "10,000")
    assert_equal BigDecimal("250"), calculate(:vehicle, :sold, inputs).amount
    assert_nil calculate(:vehicle, :sold, inputs.merge(received_on: "2026-12-05")).amount
  end

  test "recurring vehicle income and property rent can use dated retained balances" do
    inputs = prices.merge(receipt_recorded: "no", opening_amount: "8000", closing_amount: "10000")
    assert_equal BigDecimal("250"), calculate(:vehicle, :work, inputs).amount
    assert_equal BigDecimal("250"), calculate(:property, :rental, inputs).amount
    assert_equal :represented_in_cash, calculate(:vehicle, :rental, receipt_recorded: "yes").status
  end

  test "approved exclusions and unapproved policies remain distinct" do
    assert_equal :excluded, calculate(:vehicle, :personal).status
    assert_equal :excluded, calculate(:property, :personal).status
    assert_equal :needs_review, calculate(:property, :mixed).status
    assert_equal :needs_review, calculate(:receivables, :unpaid).status
    assert_equal :needs_review, calculate(:receivables, :mortgage).status
    assert_equal :needs_review, calculate(:investments, :income).status
    assert_equal :needs_review, calculate(:investments, :trade_fund).status
    assert_equal :unsupported, calculate(:investments, :digital).status
    assert_nil calculate(:other, :other).amount
  end

  private

    def calculate(asset, situation, overrides = {})
      inputs = { started_on: "2025-12-14", assessed_on: "2026-12-04", share_percent: "100",
        debt: "no", continuity: "yes" }.merge(overrides)
      scenario = Zakat::AssetCalculator::CHOICES.fetch(asset).fetch(situation)
      Zakat::AssetCalculator.new(scenario:, inputs:, today: Date.new(2026, 12, 5), currency: "ILS", precision: 2).call
    end

    def prices
      { opening_price: "5", closing_price: "5", price_source: "Test price record" }
    end
end
