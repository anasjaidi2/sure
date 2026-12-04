require "bigdecimal"

module Zakat
  class CashAssessment
    POLICY = "cash_hanafi_silver_595_v1"
    RATE = BigDecimal("0.025")
    SILVER_GRAMS = 595
    Result = Data.define(:status, :reason, :basis, :nisab, :raw_amount, :amount, :anniversary)
    SilverPrice = Data.define(:date, :currency, :per_gram, :source, :pure)

    def initialize(start_on:, as_of:, currency:, precision:, daily_totals:, silver_prices:,
                   eligible_owner:, no_material_debt:, continuity_attested: false)
      @start_on = start_on
      @as_of = as_of
      @currency = currency
      @precision = precision
      @daily_totals = daily_totals
      @silver_prices = silver_prices
      @eligible_owner = eligible_owner
      @no_material_debt = no_material_debt
      @continuity_attested = continuity_attested
    end

    def call
      return result(:needs_review, :owner_not_confirmed) unless @eligible_owner == true
      return result(:needs_review, :material_debt_not_ruled_out) unless @no_material_debt == true
      return result(:missing_data, :missing_start_date) unless @start_on && @as_of && @start_on <= @as_of

      anniversary = CivilHijri.anniversary(@start_on)
      return result(:needs_review, :unconfirmed_anniversary) unless anniversary

      close_on = [ @as_of, anniversary ].min
      days = @start_on..close_on
      if @daily_totals.any? { |date, total| days.cover?(date) && total && !nonnegative?(total) }
        return result(:needs_review, :invalid_daily_total, anniversary:)
      end

      opening = @daily_totals[@start_on]
      closing = @daily_totals[close_on]
      return result(:missing_data, :missing_endpoint_balance, anniversary:) unless nonnegative?(opening) && nonnegative?(closing)

      opening_nisab = nisab_on(@start_on)
      closing_nisab = nisab_on(close_on)
      return result(:missing_data, :missing_silver_price, anniversary:) unless opening_nisab && closing_nisab

      if opening < opening_nisab
        return result(:needs_review, :unproven_starting_nisab, basis: closing, nisab: closing_nisab, anniversary:)
      end

      if @daily_totals.any? { |date, total| days.cover?(date) && total&.zero? }
        return result(:needs_review, :wealth_depleted, basis: closing, nisab: closing_nisab, anniversary:)
      end

      unless @continuity_attested == true || days.all? { |date| nonnegative?(@daily_totals[date]) }
        return result(:missing_data, :balance_history_gap, basis: closing, nisab: closing_nisab, anniversary:)
      end

      if @as_of < anniversary
        return result(:not_due, :hawl_incomplete, basis: closing, nisab: closing_nisab, raw_amount: 0, amount: 0, anniversary:)
      end

      if closing < closing_nisab
        return result(:not_due, :below_nisab, basis: closing, nisab: closing_nisab, raw_amount: 0, amount: 0, anniversary:)
      end

      raw_amount = closing * RATE
      result(:calculated, :nisab_and_hawl_met, basis: closing, nisab: closing_nisab, raw_amount:,
        amount: raw_amount.round(@precision, BigDecimal::ROUND_HALF_UP), anniversary:)
    end

    private

      def nonnegative?(value)
        (value.is_a?(BigDecimal) || value.is_a?(Integer)) && value.finite? && value >= 0
      end

      def nisab_on(date)
        price = @silver_prices[date]
        return unless price && price.date == date && price.currency == @currency && price.pure == true
        return if price.source.to_s.strip.empty? || !nonnegative?(price.per_gram) || price.per_gram.zero?

        price.per_gram * SILVER_GRAMS
      end

      def result(status, reason, basis: nil, nisab: nil, raw_amount: nil, amount: nil, anniversary: nil)
        Result.new(status:, reason:, basis:, nisab:, raw_amount:, amount:, anniversary:)
      end
  end
end
