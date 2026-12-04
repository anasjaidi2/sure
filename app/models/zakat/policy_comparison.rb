module Zakat
  class PolicyComparison
    Outcome = Data.define(:status, :reason, :amount)
    Result = Data.define(:hanafi, :shafii)

    # The sample is deliberately separate from production policy registration.
    def self.evaluate_sample(days:, daily_totals:, nisab:)
      opening = daily_totals[days.begin]
      closing = daily_totals[days.end]
      unless opening && closing && opening >= nisab && closing >= nisab
        unavailable = Outcome.new(:needs_review, :unverified_sample_endpoints, nil)
        return Result.new(unavailable, unavailable)
      end

      observations = days.map { |day| daily_totals[day] }
      amount = closing * CashAssessment::RATE
      hanafi = if observations.any? { |balance| balance && balance <= 0 }
        Outcome.new(:needs_review, :wealth_depleted, nil)
      elsif observations.any?(&:nil?)
        Outcome.new(:missing_data, :balance_history_gap, nil)
      else
        Outcome.new(:calculated, :endpoints_met, amount)
      end

      shafii = if observations.compact.any? { |balance| balance < nisab }
        Outcome.new(:not_due, :below_nisab_during_hawl, 0)
      elsif observations.any?(&:nil?)
        Outcome.new(:missing_data, :balance_history_gap, nil)
      else
        Outcome.new(:calculated, :continuous_nisab_met, amount)
      end

      Result.new(hanafi, shafii)
    end
  end
end
