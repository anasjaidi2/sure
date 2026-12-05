require "bigdecimal"
require "date"

module Zakat
  class AssetCalculator
    Result = Data.define(:status, :reason, :basis, :amount, :unit, :rule_ids)
    Scenario = Data.define(:mode, :rule_ids)
    CHOICES = {
      external_cash: { cash_available: Scenario.new(:cash, %w[R01 R03 R04 R05 R06 R08]) },
      gold: {
        owned_weight: Scenario.new(:gold_weight, %w[R01 R11 R12 R13 R14]),
        owned_value: Scenario.new(:gold_value, %w[R01 R11 R12 R13 R14]),
        trader: Scenario.new(:trade, %w[R01 R04 R07 R16])
      },
      silver: {
        owned_weight: Scenario.new(:silver_weight, %w[R01 R11 R12 R13 R14]),
        silver_value: Scenario.new(:silver_value, %w[R01 R11 R12 R13 R14])
      },
      vehicle: {
        personal: Scenario.new(:excluded, %w[R17]),
        work: Scenario.new(:recurring_receipt, %w[R17 R19]),
        rental: Scenario.new(:recurring_receipt, %w[R17 R19]),
        sold: Scenario.new(:receipt, %w[R06 R24]),
        sold_trade: Scenario.new(:receipt, %w[R07 R16 R23]),
        trading: Scenario.new(:trade, %w[R01 R07 R16 R18]),
        mixed: Scenario.new(:review, %w[R17 R18])
      },
      property: {
        personal: Scenario.new(:excluded, %w[R17]),
        rental: Scenario.new(:recurring_receipt, %w[R17 R19 R25]),
        trading: Scenario.new(:trade, %w[R01 R07 R16 R18]),
        mixed: Scenario.new(:review, %w[R01 R17 R18])
      },
      receivables: {
        received: Scenario.new(:receipt, %w[R19 R22 R24]),
        unpaid: Scenario.new(:review, %w[R23 R24 R25 R26]),
        mortgage: Scenario.new(:review, %w[R20 R21 R22])
      },
      investments: {
        trade_shares: Scenario.new(:trade, %w[R01 R27]),
        trade_fund: Scenario.new(:review, %w[R31]),
        income: Scenario.new(:review, %w[R28 R29 R30 R31]),
        digital: Scenario.new(:unsupported, %w[R34])
      },
      inventory: { trading: Scenario.new(:trade, %w[R01 R07 R16]) },
      other: {
        crops: Scenario.new(:unsupported, %w[R36 R37 R38]),
        livestock: Scenario.new(:unsupported, %w[R39 R40]),
        extracts: Scenario.new(:unsupported, %w[R41 R42]),
        other: Scenario.new(:unsupported, %w[R32 R35 R43])
      }
    }.transform_values(&:freeze).freeze

    COMMON_FIELDS = %i[started_on assessed_on share_percent continuity debt].freeze
    MONEY_FIELDS = %i[opening_amount closing_amount opening_price closing_price price_source].freeze
    METAL_FIELDS = %i[opening_weight closing_weight purity].freeze
    RECEIPT_MODES = %i[receipt recurring_receipt].freeze
    INSTANT_MODES = %i[excluded review unsupported].freeze

    def self.fields(mode, receipt_recorded: nil)
      case mode
      when :gold_weight, :silver_weight then METAL_FIELDS + COMMON_FIELDS
      when :gold_value, :silver_value, :cash, :trade then MONEY_FIELDS + COMMON_FIELDS
      when *RECEIPT_MODES
        return [ :receipt_recorded ] unless receipt_recorded == "no"

        receipt_fields = mode == :receipt ? %i[receipt_recorded received_on] : [ :receipt_recorded ]
        receipt_fields + MONEY_FIELDS + COMMON_FIELDS
      else []
      end
    end

    def initialize(scenario:, inputs:, today:, currency:, precision:)
      @scenario = scenario
      @inputs = inputs
      @today = today
      @currency = currency
      @precision = precision
    end

    def call
      mode = @scenario.mode
      return result(:excluded, :principal_exempt) if mode == :excluded
      return result(:needs_review, :policy_review) if mode == :review
      return result(:unsupported, :policy_unavailable) if mode == :unsupported

      if RECEIPT_MODES.include?(mode)
        return result(:represented_in_cash, :receipt_in_sure) if @inputs[:receipt_recorded] == "yes"
        return result(:incomplete, :receipt_recorded) unless @inputs[:receipt_recorded] == "no"
      end

      date_range = confirmed_cycle
      return date_range if date_range.is_a?(Result)
      if mode == :receipt
        received = date(:received_on)
        return result(:incomplete, :received_on) unless received && received <= date_range.last
      end
      return result(:needs_review, :debt_review) if @inputs[:debt] == "yes"
      return result(:incomplete, :debt) unless @inputs[:debt] == "no"
      return result(:needs_review, :continuity_review) if @inputs[:continuity] == "no"
      return result(:incomplete, :continuity) unless @inputs[:continuity] == "yes"

      share = decimal(:share_percent)
      return result(:incomplete, :share_percent) unless share&.positive? && share <= 100

      if %i[gold_weight silver_weight].include?(mode)
        assess_weight(mode, share)
      else
        assess_value(mode, share)
      end
    end

    private

      def confirmed_cycle
        start = date(:started_on)
        return result(:incomplete, :started_on) unless start

        finish = date(:assessed_on)
        return result(:incomplete, :assessed_on) unless finish && finish.between?(start, @today)

        anniversary = CivilHijri.anniversary(start)
        return result(:needs_review, :anniversary_uncertain) unless anniversary
        return result(:not_due, :hawl_incomplete, amount: 0) if finish < anniversary
        return result(:needs_review, :use_anniversary) if finish > anniversary

        [ start, finish ]
      end

      def assess_weight(mode, share)
        opening = decimal(:opening_weight)
        return result(:incomplete, :opening_weight) unless opening
        closing = decimal(:closing_weight)
        return result(:incomplete, :closing_weight) unless closing

        purity = decimal(:purity)
        maximum = mode == :gold_weight ? 24 : 1_000
        return result(:incomplete, :purity) unless purity&.positive? && purity <= maximum

        factor = purity * share
        divisor = maximum * 100
        threshold = (mode == :gold_weight ? 85 : 595) * divisor
        evaluate(opening * factor, closing * factor, threshold, threshold, unit: :grams, decimals: 4, divisor:)
      end

      def assess_value(mode, share)
        opening = decimal(:opening_amount)
        return result(:incomplete, :opening_amount) unless opening
        closing = decimal(:closing_amount)
        return result(:incomplete, :closing_amount) unless closing

        reference = mode == :gold_value ? 85 : 595
        opening_price = decimal(:opening_price)
        return result(:incomplete, :opening_price) unless opening_price&.positive?
        closing_price = decimal(:closing_price)
        return result(:incomplete, :closing_price) unless closing_price&.positive?
        return result(:incomplete, :price_source) unless @inputs[:price_source].is_a?(String) && @inputs[:price_source].strip.length.between?(2, 120)

        evaluate(opening * share / 100, closing * share / 100, opening_price * reference,
          closing_price * reference, unit: @currency, decimals: @precision)
      end

      def evaluate(opening, closing, opening_threshold, closing_threshold, unit:, decimals:, divisor: 1)
        return result(:needs_review, :opening_below_nisab, unit:) if opening < opening_threshold

        basis = closing / divisor
        if closing < closing_threshold
          # This is only the selected asset group. Other assets may satisfy a combined nisab.
          return result(:needs_review, :combined_nisab_review, basis:, unit:)
        end

        amount = (closing * CashAssessment::RATE / divisor).round(decimals, BigDecimal::ROUND_HALF_UP)
        result(:calculated, :eligible_basis, basis:, amount:, unit:)
      end

      def date(field)
        raw = @inputs[field]
        return unless raw.is_a?(String) && raw.match?(/\A\d{4}-\d{2}-\d{2}\z/)

        Date.iso8601(raw) if raw >= "1900-01-01"
      rescue Date::Error
        nil
      end

      def decimal(field)
        raw = @inputs[field]
        return unless raw.is_a?(String)

        normalized = raw.tr("٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹٫", "01234567890123456789.").strip
        if normalized.match?(/\A\d{1,3}(?:[,٬]\d{3})+(?:\.\d{1,6})?\z/)
          normalized = normalized.delete(",٬")
        end
        BigDecimal(normalized) if normalized.match?(/\A\d{1,12}(?:\.\d{1,6})?\z/)
      end

      def result(status, reason, basis: nil, amount: nil, unit: @currency)
        Result.new(status, reason, basis, amount, unit, @scenario.rule_ids)
      end
  end
end
