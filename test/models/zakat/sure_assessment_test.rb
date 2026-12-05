require "test_helper"

class ZakatSureAssessmentTest < ActiveSupport::TestCase
  setup do
    @owner = users(:family_admin)
    @session = @owner.sessions.create!
    @account = accounts(:depository)
    @start = Date.new(2025, 12, 14)
    @finish = Date.new(2026, 12, 4)
    @request = { assessment_date: @finish.iso8601, time_zone: "Asia/Gaza", base_currency: "ILS",
      policy_id: Zakat::CashAssessment::POLICY, account_ids: [ @account.id ],
      attestation: { hawl_started_on: @start.iso8601, no_material_debt: true } }
    @account.balances.where(date: @start..@finish).delete_all
    @prices = [ @start, @finish ].to_h do |date|
      [ date, Zakat::CashAssessment::SilverPrice.new(date, "ILS", 5, "silver-fixture", true) ]
    end
    [ @start, @finish ].each do |date|
      @account.balances.create!(date:, currency: "USD", balance: 99_999, start_cash_balance: 8000)
      ExchangeRate.find_or_initialize_by(from_currency: "USD", to_currency: "ILS", date:).update!(rate: 4)
    end
  end

  test "reads Sure cash and changes the revision when closing cash changes" do
    initial = assess
    assert_equal "800.00", initial[:display_amount]
    assert_equal "sure", initial.dig(:snapshot, :source)
    @account.balances.find_by!(date: @finish, currency: "USD").update!(start_cash_balance: 7000)
    corrected = assess
    assert_equal "700.00", corrected[:display_amount]
    refute_equal initial.dig(:snapshot, :revision), corrected.dig(:snapshot, :revision)
  end

  test "withholds money during sync and exposes failure without stale results" do
    sync = @account.syncs.create!(window_start_date: @start)
    pending = assess
    assert_equal :updating, pending[:processing_state]
    assert_nil pending[:amount]
    assert_empty pending[:items]

    sync.update_columns(status: "failed")
    failed = assess
    assert_equal :failed, failed[:processing_state]
    assert_nil failed[:amount]

    sync.update_columns(status: "completed")
    assert_equal "800.00", assess[:display_amount]
  end

  test "hides amounts after an import queues the family sync before account fan-out" do
    import = imports(:transaction)
    import.stubs(:import!)
    ImportJob.perform_now(import)

    assert import.reload.complete?
    assert @account.family.syncs.ordered.first.pending?
    result = assess
    assert_equal :updating, result[:processing_state]
    assert_nil result[:display_amount]
  end

  test "flags a confirmed transfer in transit only when both fully owned accounts are assessed" do
    receiving = @owner.family.accounts.create!(name: "Receiving cash", currency: "USD", balance: 1000,
      owner: @owner, accountable: Depository.new)
    [ @start, @finish ].each do |date|
      receiving.balances.create!(date:, currency: "USD", balance: 1000, start_cash_balance: 1000)
    end

    debit = @account.entries.create!(name: "Transfer debit", date: @finish - 2, currency: "USD",
      amount: 250, entryable: Transaction.new)
    credit = receiving.entries.create!(name: "Transfer credit", date: @finish - 1, currency: "USD",
      amount: -250, entryable: Transaction.new)
    Transfer.create!(status: :confirmed, outflow_transaction: debit.entryable, inflow_transaction: credit.entryable)
    shares = { [ @owner.id, @account.id ] => 1, [ @owner.id, receiving.id ] => 1 }

    assert_equal "800.00", assess(shares:)[:display_amount]
    @request[:account_ids] << receiving.id
    result = assess(shares:)
    assert_equal :needs_review, result[:assessment_status]
    assert_equal [ :transfer_reconciliation_required ], result[:reason_codes]
    assert_nil result[:amount]
    assert_nil result[:display_amount]
    assert_nil result[:comparison]

    @request[:attestation][:no_material_debt] = false
    assert_includes assess(shares:)[:reason_codes], :transfer_reconciliation_required
    @request[:attestation][:no_material_debt] = true

    legs = [ debit, credit ]
    legs.each { |leg| leg.entryable.update!(extra: { "plaid" => { "pending" => true } }) }
    assert_empty Entry.excluding_pending.where(id: legs.map(&:id))
    assert_equal "900.00", assess(shares:)[:display_amount]

    legs.each { |leg| leg.entryable.update!(extra: { "plaid" => { "pending" => false } }) }
    credit.update!(date: debit.date)
    assert_equal "900.00", assess(shares:)[:display_amount]
  end

  test "rejects a requested account from another family" do
    @request[:account_ids] = [ accounts(:other_asset).id ]
    other_session = users(:josh).sessions.create!
    assert_raises(ArgumentError) { assess(session: other_session) }
  end

  test "explains rental property without assessing principal or counting credited rent twice" do
    property = accounts(:property)
    @request[:account_ids] << property.id
    rental = property_evidence(:rent, rent_account_id: @account.id)
    result = assess(properties: { [ @owner.id, property.id ] => rental })

    assert_equal "800.00", result[:display_amount]
    item = result[:items].find { |row| row[:id] == property.id }
    assert_equal :excluded, item[:status]
    assert_equal %i[rental_property_principal rent_represented_in_cash], item[:reason_codes]
    assert_nil item[:original_amount]
    assert_nil item[:eligible_amount]
  end

  test "keeps the amount blank when a selected property has ambiguous purpose" do
    property = accounts(:property)
    @request[:account_ids] << property.id
    inherited = property_evidence(:resale).merge(acquisition: :inheritance)
    result = assess(properties: { [ @owner.id, property.id ] => inherited })

    assert_equal :needs_review, result[:assessment_status]
    assert_nil result[:display_amount]
    item = result[:items].find { |row| row[:id] == property.id }
    assert_equal %i[resale_requires_review], item[:reason_codes]
  end

  test "rejects a shared cash account revoked before the assessment is returned" do
    member = users(:family_member)
    session = member.sessions.create!
    evidence = { [ member.id, @account.id ] => 1 }
    assert_equal "800.00", assess(session:, shares: evidence)[:display_amount]

    Zakat::AssessmentV1.any_instance.expects(:call).with do
      account_shares(:depository_shared_with_member).destroy!
      true
    end.returns({ display_amount: "800.00" })
    assert_raises(ArgumentError) { assess(session:, shares: evidence) }
  end

  private

    def property_evidence(kind, **options)
      { acquired_on: @start, acquisition: :purchase, ownership_share: 1,
        purposes: [ Zakat::PropertyClassification::Purpose.new(@start, kind) ] }.merge(options)
    end

    def assess(session: @session, shares: { [ @owner.id, @account.id ] => 1 }, properties: {})
      Current.set(session:) do
        Zakat::SureAssessment.new(request: @request, assessment_id: "authorized-test",
          verified_shares: shares, silver_prices: @prices, precision: 2, eligible_owner: true,
          total_loss_status: :ruled_out, property_evidence: properties).call
      end
    end
end
