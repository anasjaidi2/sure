module Zakat
  class TransferEvidence
    Result = Data.define(:status, :transfer_id, :leg_ids, :fee_entry_ids)

    def self.call(transfer, authorized_owned_account_ids:)
      return Result.new(:unverified, nil, [], []) unless transfer&.confirmed?

      outgoing = transfer.outflow_transaction&.entry
      incoming = transfer.inflow_transaction&.entry
      return Result.new(:missing_leg, nil, [], []) unless outgoing && incoming

      account_ids = [ outgoing.account_id, incoming.account_id ]
      unless account_ids.uniq.size == 2 && (account_ids - authorized_owned_account_ids).empty?
        return Result.new(:outside_ownership, nil, [], [])
      end

      unless outgoing.date == incoming.date && outgoing.currency == incoming.currency &&
          outgoing.amount.positive? && outgoing.amount == -incoming.amount
        return Result.new(:requires_reconciliation, transfer.id, [], [])
      end

      # Materialized cash already reflects both legs and any posted fees.
      # Keeping their identifiers lets downstream consumers explain the
      # movement without adding or subtracting it a second time.
      fees = transfer.fee_transactions.filter_map do |transaction|
        entry = transaction.entry
        entry.id if entry && account_ids.include?(entry.account_id)
      end
      Result.new(:neutral_principal, transfer.id, [ outgoing.id, incoming.id ], fees)
    end
  end
end
