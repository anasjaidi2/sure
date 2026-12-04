require "bigdecimal"

module Zakat
  class DatedExchange
    Rate = Data.define(:from, :to, :date, :value, :source)
    Conversion = Data.define(:amount, :rate, :direction)

    def initialize(rates:)
      @rates = rates
    end

    def call(amount:, from:, to:, date:, allow_inverse: false)
      return if from.to_s.empty? || to.to_s.empty?
      return unless (amount.is_a?(BigDecimal) || amount.is_a?(Integer)) && amount.finite?

      if from == to
        rate = Rate.new(from:, to:, date:, value: 1, source: :same_currency)
        return Conversion.new(amount:, rate:, direction: :identity)
      end

      rate = verified_rate(from, to, date)
      return Conversion.new(amount: amount * rate.value, rate:, direction: :direct) if rate
      return unless allow_inverse

      rate = verified_rate(to, from, date)
      Conversion.new(amount: BigDecimal(amount.to_s) / rate.value, rate:, direction: :inverse) if rate
    end

    private

      def verified_rate(from, to, date)
        rate = @rates[[ from, to, date ]]
        return unless rate && rate.from == from && rate.to == to && rate.date == date
        return if rate.source.to_s.strip.empty?

        rate if (rate.value.is_a?(BigDecimal) || rate.value.is_a?(Integer)) && rate.value.finite? && rate.value.positive?
      end
  end
end
