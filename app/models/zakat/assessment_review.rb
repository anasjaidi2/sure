class Zakat::AssessmentReview
  POLICY_ID = "cash_hanafi_silver_595_v1".freeze
  ACCOUNT_TYPES = %w[Depository Property].freeze
  PROPERTY_PURPOSES = %w[personal_residence rental resale mixed unsure].freeze

  Item = Struct.new(:id, :label, :property, :amount, :currency, :balance_date, :editable, :purpose, :ownership_share, keyword_init: true) do
    def share_percent
      return unless ownership_share

      (ownership_share * 100).to_s("F").delete_suffix(".0")
    end
  end

  class InvalidDetails < StandardError; end

  attr_reader :date, :policy_id, :currency, :time_zone, :account_ids

  def initialize(user:, family:, date:, account_ids: nil, example: nil)
    @user = user
    @family = family
    @date = date
    @account_ids = account_ids
    @example = example
    @policy_id = POLICY_ID
    @currency = example ? example.fetch("base_currency") : family.currency
    @time_zone = example ? example.fetch("time_zone") : Time.zone.tzinfo.identifier
  end

  def items
    @items ||= @example ? example_items : account_items
  end

  def example_date
    Date.iso8601(@example.fetch("assessment_date")) if @example
  end

  def apply_details(details)
    by_id = items.index_by(&:id)
    changes = details.map do |id, fields|
      item = by_id[id]
      raise ActiveRecord::RecordNotFound unless item&.editable

      purpose = fields[:purpose].presence
      share = fields[:ownership_percent].presence
      if purpose && (!item.property || !PROPERTY_PURPOSES.include?(purpose))
        raise InvalidDetails
      end
      if share && !valid_share?(share)
        raise InvalidDetails
      end

      [ item, purpose, (BigDecimal(share) / 100 if share) ]
    end
    changes.each do |item, purpose, share|
      item.purpose = purpose
      item.ownership_share = share
    end
  end

  private
    def valid_share?(share)
      share.is_a?(String) && share.bytesize <= 24 && share.match?(/\A\d+(\.\d+)?\z/) && BigDecimal(share) <= 100
    end

    def account_items
      scope = @user.accessible_accounts.where(family: @family, accountable_type: ACCOUNT_TYPES).visible
      scope = scope.where(id: account_ids) if account_ids
      accounts = scope.alphabetically.to_a
      raise ActiveRecord::RecordNotFound if account_ids && accounts.size != account_ids.size

      balances = Balance.where(account_id: accounts.filter_map { |account| account.id if account.accountable_type == "Depository" }, date: date)
        .index_by { |balance| [ balance.account_id, balance.currency ] }

      accounts.map do |account|
        balance = balances[[ account.id, account.currency ]]
        Item.new(id: account.id.to_s, label: account.name, property: account.accountable_type == "Property",
          amount: balance&.end_cash_balance, currency: account.currency, balance_date: balance&.date,
          editable: !@user.guest? && AccountPolicy.new(@user, account).update?)
      end
    end

    def example_items
      return [] unless example_date == date

      @example.fetch("items").map do |item|
        Item.new(id: item.fetch("id"), label: item.fetch("label"), property: item.fetch("kind") == "property",
          amount: item["original_amount"] && BigDecimal(item["original_amount"]), currency: item["original_currency"],
          balance_date: item["balance_date"] && Date.iso8601(item["balance_date"]),
          editable: !@user.guest?, purpose: ("personal_residence" if item.fetch("reason_codes").include?("personal_residence_exempt")),
          ownership_share: item["ownership_share"] && BigDecimal(item["ownership_share"]))
      end
    end
end
