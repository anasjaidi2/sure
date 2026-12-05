require "bigdecimal"

module Zakat
  class CashSnapshot
    AccountHistory = Data.define(:account_id, :currency, :status, :balances, :missing_dates, :label, :ownership_share, :source_rows)

    def initialize(from:, as_of:, verified_shares:)
      raise ArgumentError, "Invalid snapshot dates" unless from.is_a?(Date) && as_of.is_a?(Date) && from <= as_of

      @days = from..as_of
      @verified_shares = verified_shares
    end

    def call
      user = Current.user
      family = Current.family
      return [] unless user && family

      accounts = user.accessible_accounts.where(family_id: family.id, accountable_type: "Depository")
        .where.not(status: %w[draft pending_deletion]).order(:id).to_a
      # Viewing a shared account does not establish any right to its funds.
      candidates = accounts.select { |account| verified_share(account, user) }
      histories = Balance.where(account_id: candidates.map(&:id), date: @days)
        .order(:account_id, :currency, :date)
        .pluck(:account_id, :currency, :date, :end_cash_balance, :id)
        .group_by { |account_id, currency, _date, _amount, _id| [ account_id, currency ] }

      accounts.filter_map do |account|
        share = verified_share(account, user)
        next unless account.owner_id == user.id || share
        unless share
          next AccountHistory.new(account_id: account.id, currency: account.currency,
            status: :unproven_ownership_share, balances: {}, missing_dates: [], label: account.name,
            ownership_share: nil, source_rows: {})
        end

        source_rows = histories.fetch([ account.id, account.currency ], []).filter_map do |_, _, date, amount, id|
          [ date, { amount:, source_id: id } ] if amount && amount >= 0
        end.to_h
        amounts = source_rows.transform_values { |row| row.fetch(:amount) * share }
        missing_dates = @days.reject { |date| amounts.key?(date) }
        status = missing_dates.empty? ? :complete : :missing_balances
        AccountHistory.new(account_id: account.id, currency: account.currency,
          status:, balances: amounts, missing_dates:, label: account.name, ownership_share: share, source_rows:)
      end
    end

    private

      def verified_share(account, user)
        share = @verified_shares[[ user.id, account.id ]]
        share if (share.is_a?(BigDecimal) || share.is_a?(Integer)) && share.finite? && share.positive? && share <= 1
      end
  end
end
