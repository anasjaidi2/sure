require "bigdecimal"

module Zakat
  class HistoricalEvidence
    Observation = Data.define(:account_id, :date, :currency, :amount, :source, :reference)
    Selection = Data.define(:status, :observation)

    def self.select(observations, account_id:, date:, currency:)
      candidates = observations.select do |item|
        item.account_id == account_id && item.date == date && item.currency == currency &&
          %i[statement manual attestation].include?(item.source) && !item.reference.to_s.strip.empty?
      end
      return Selection.new(:missing_data, nil) if candidates.empty?

      if candidates.any? { |item| !((item.amount.is_a?(BigDecimal) || item.amount.is_a?(Integer)) && item.amount.finite?) }
        return Selection.new(:invalid_evidence, nil)
      end
      return Selection.new(:conflicting_evidence, nil) unless candidates.map { |item| BigDecimal(item.amount) }.uniq.one?

      Selection.new(:verified, candidates.find { |item| item.source == :statement } || candidates.first)
    end

    # Statement observations are evidence for review, not replacements for
    # materialized daily balances. A closing value describes its end date only.
    def self.statement_observations(user:, account_id:, date:, currency:)
      statement_observations_for(user:, account_ids: [ account_id ], date:).select { |item| item.currency == currency }
    end

    def self.statement_observations_for(user:, account_ids:, date:)
      return [] unless user && account_ids.any?

      AccountStatement.viewable_by(user).joins(:account)
        .where(account_id: account_ids, period_end_on: date, upload_status: "stored", review_status: "linked")
        .where(accounts: { accountable_type: "Depository", owner_id: user.id })
        .where.not(closing_balance: nil).where.not(currency: nil).order(:id).map do |statement|
          edited = Array(statement.sanitized_parser_output.to_h["pdf"].to_h["edited_balances"])
          source = edited.include?("closing_balance") ? :manual : :statement
          Observation.new(account_id: statement.account_id, date:, currency: statement.currency,
            amount: statement.closing_balance, source:, reference: statement.id)
        end
    end

    def self.transfer_status(outflow_date:, inflow_date:, confirmed:)
      return :unverified unless confirmed
      return :missing_leg unless outflow_date && inflow_date

      outflow_date == inflow_date ? :same_day : :requires_reconciliation
    end
  end
end
