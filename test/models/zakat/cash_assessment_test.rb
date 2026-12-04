require "minitest/autorun"
require_relative "../../../app/models/zakat/civil_hijri"
require_relative "../../../app/models/zakat/cash_assessment"

class ZakatCashAssessmentTest < Minitest::Test
  def setup
    @start = Date.new(2023, 7, 19) # 1 Muharram 1445
    @end = Date.new(2024, 7, 8) # 1 Muharram 1446 in the tabular calendar
  end

  def test_calendar_anniversary_and_missing_thirtieth
    assert_equal @end, Zakat::CivilHijri.anniversary(@start)
    assert_nil Zakat::CivilHijri.anniversary(@end - 1)
  end

  def test_decimal_threshold_and_half_up_rounding
    assert_equal :below_nisab, assess("2974.999").reason
    assert_equal BigDecimal("74.375"), assess("2975").raw_amount
    assert_equal BigDecimal("74.38"), assess("2975").amount
    assert_equal BigDecimal("74.40"), assess("2976").amount
  end

  def test_acceptance_examples
    assert_equal BigDecimal("800"), assess("32000").amount
    assert_equal BigDecimal("700"), assess("28000").amount
  end

  def test_day_before_hawl
    assert_equal :hawl_incomplete, assess("32000", as_of: @end - 1).reason
  end

  def test_positive_middle_drop_does_not_reset_the_hawl
    assert_equal :calculated, assess("32000", middle: "100").status
  end

  def test_attestation_cannot_override_known_depletion
    result = assess("32000", middle: "0", attested: true)
    assert_equal :wealth_depleted, result.reason
    assert_nil result.amount
  end

  def test_history_gap_is_not_a_confirmed_zero
    result = assess("32000", middle: nil)
    assert_equal :balance_history_gap, result.reason
    assert_nil result.amount
    assert_equal :calculated, assess("32000", middle: nil, attested: true).status
  end

  def test_missing_debt_confirmation_and_price_leave_amount_unavailable
    assert_nil assess("32000", no_material_debt: nil).amount
    assert_nil assess("32000", source: nil).amount
  end

  private

    def assess(closing, middle: "3000", as_of: @end, attested: false, no_material_debt: true, source: :synthetic)
      totals = (@start..as_of).to_h { |date| [ date, BigDecimal("3000") ] }
      totals[@start + 10] = middle && BigDecimal(middle)
      totals[as_of] = BigDecimal(closing)
      prices = [ @start, as_of ].to_h do |date|
        [ date, Zakat::CashAssessment::SilverPrice.new(date:, currency: "ILS", per_gram: 5, source:, pure: true) ]
      end
      Zakat::CashAssessment.new(start_on: @start, as_of:, currency: "ILS", precision: 2,
        daily_totals: totals, silver_prices: prices, eligible_owner: true, no_material_debt:,
        continuity_attested: attested).call
    end
end
