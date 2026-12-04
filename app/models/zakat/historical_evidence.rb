module Zakat
  class HistoricalEvidence
    Observation = Data.define(:account_id, :date, :currency, :amount, :source, :reference)
    Selection = Data.define(:status, :observation)

    def self.select(observations, account_id:, date:, currency:)
      candidates = observations.select do |item|
        item.account_id == account_id && item.date == date && item.currency == currency &&
          %i[statement manual].include?(item.source) && !item.reference.to_s.strip.empty?
      end
      return Selection.new(:missing_data, nil) if candidates.empty?
      return Selection.new(:conflicting_evidence, nil) unless candidates.map(&:amount).uniq.one?

      Selection.new(:verified, candidates.find { |item| item.source == :statement } || candidates.first)
    end

    def self.transfer_status(outflow_date:, inflow_date:, confirmed:)
      return :unverified unless confirmed
      return :missing_leg unless outflow_date && inflow_date

      outflow_date == inflow_date ? :same_day : :requires_reconciliation
    end
  end
end
