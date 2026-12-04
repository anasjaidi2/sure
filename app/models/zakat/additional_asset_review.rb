module Zakat
  class AdditionalAssetReview
    Result = Data.define(:status, :required_evidence)
    REQUIRED_EVIDENCE = {
      mixed_property: %i[title verified_share dated_purpose allocation],
      accrued_rent: %i[contract due_on collectible_amount collection_status],
      mortgage: %i[contract debtor outstanding_balance debt_policy],
      gold: %i[ownership purpose weight purity dated_price hawl_evidence]
    }.transform_values(&:freeze).freeze

    def self.call(kind:, evidence:, credited_cash_account_id: nil)
      if kind == :collected_rent
        # The underlying receipt is assessed only through an eligible cash snapshot.
        return Result.new(:represented_in_cash, []) if credited_cash_account_id

        return Result.new(:needs_review, [ :receipt, :cash_account ])
      end

      fields = REQUIRED_EVIDENCE[kind]
      return Result.new(:unsupported, []) unless fields

      missing = fields.reject { |field| evidence.key?(field) && !evidence[field].nil? }
      Result.new(:needs_review, missing)
    end
  end
end
