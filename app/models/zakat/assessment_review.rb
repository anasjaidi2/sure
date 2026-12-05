class Zakat::AssessmentReview
  POLICY_ID = "cash_hanafi_silver_595_v1".freeze
  ACCOUNT_TYPES = %w[Depository Property].freeze
  PURPOSE_KINDS = { "personal_residence" => :home, "rental" => :rent, "resale" => :resale,
    "mixed" => :mixed, "unsure" => :unsure }.freeze
  PROPERTY_PURPOSES = PURPOSE_KINDS.keys.freeze
  ACQUISITIONS = %w[purchase inheritance other].freeze

  Item = Struct.new(:id, :label, :property, :amount, :currency, :balance_date, :editable, :purpose, :ownership_share,
    :acquired_on, :acquisition, :purpose_since, :property_reason, :historical_evidence,
    :manual_balance_allowed, :manual_balance_input, keyword_init: true) do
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
      closing_balance = fields[:closing_balance].presence
      if purpose && (!item.property || !PROPERTY_PURPOSES.include?(purpose))
        raise InvalidDetails
      end
      if share && !valid_share?(share)
        raise InvalidDetails
      end

      if closing_balance && (!item.manual_balance_allowed || !closing_balance.match?(/\A-?\d{1,15}(?:\.\d{1,4})?\z/))
        raise InvalidDetails
      end

      share = BigDecimal(share) / 100 if share
      [ item, { purpose:, ownership_share: share }.merge(property_details(item, fields, purpose, share)), closing_balance ]
    end
    changes.each do |item, attributes, closing_balance|
      attributes.each { |key, value| item[key] = value }
      apply_manual_balance(item, closing_balance) if closing_balance
    end
  end

  private
    def property_details(item, fields, purpose, share)
      acquisition = fields[:acquisition].presence
      acquired_on = review_date(fields[:acquired_on])
      purpose_since = review_date(fields[:purpose_since])
      return {} unless item.property || acquisition || acquired_on || purpose_since

      raise InvalidDetails unless item.property && (acquisition.nil? || ACQUISITIONS.include?(acquisition))
      raise InvalidDetails if acquired_on && purpose_since && purpose_since < acquired_on

      purposes = []
      purposes << Zakat::PropertyClassification::Purpose.new(purpose_since, PURPOSE_KINDS.fetch(purpose)) if purpose && purpose_since
      classification = Zakat::PropertyClassification.call(as_of: date, acquired_on:, acquisition: acquisition&.to_sym,
        ownership_share: share, purposes:)

      { acquired_on:, acquisition:, purpose_since:, property_reason: classification.reason }
    end

    def review_date(value)
      return if value.blank?
      raise InvalidDetails unless value.match?(/\A\d{4}-\d{2}-\d{2}\z/)

      parsed = Date.iso8601(value)
      raise InvalidDetails unless parsed <= date

      parsed
    rescue Date::Error
      raise InvalidDetails
    end

    def apply_manual_balance(item, closing_balance)
      item.manual_balance_input = closing_balance
      return if item.historical_evidence.status == :conflicting_evidence

      manual = Zakat::HistoricalEvidence::Observation.new(account_id: item.id, date:, currency: item.currency,
        amount: BigDecimal(closing_balance), source: :attestation, reference: :assessment_review)
      observations = [ item.historical_evidence.observation, manual ].compact
      item.historical_evidence = Zakat::HistoricalEvidence.select(observations, account_id: item.id, date:, currency: item.currency)
    end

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

      missing_ids = accounts.filter_map do |account|
        account.id if account.accountable_type == "Depository" && !balances.key?([ account.id, account.currency ])
      end
      historical = Zakat::HistoricalEvidence.statement_observations_for(user: @user, account_ids: missing_ids, date:)
        .group_by(&:account_id)

      accounts.map do |account|
        balance = balances[[ account.id, account.currency ]]
        editable = !@user.guest? && AccountPolicy.new(@user, account).update?
        Item.new(id: account.id.to_s, label: account.name, property: account.accountable_type == "Property",
          amount: balance&.end_cash_balance, currency: account.currency, balance_date: balance&.date,
          editable:,
          manual_balance_allowed: editable && account.owner_id == @user.id &&
            account.accountable_type == "Depository" && balance.nil? && account.currency.present?,
          historical_evidence: Zakat::HistoricalEvidence.select(historical.fetch(account.id, []),
            account_id: account.id, date:, currency: account.currency))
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
