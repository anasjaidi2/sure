require "test_helper"
require "csv"

class ZakatHistoryTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:family_member)
    @user.update!(preferences: (@user.preferences || {}).merge("preview_features_enabled" => true))
    ensure_tailwind_build
    sign_in @user
  end

  test "previews and exports only current authorized revisions with recorded context" do
    account = accounts(:depository)
    share = account_shares(:depository_shared_with_member)
    create_revision(account, "legacy", 999, nil)
    create_revision(account, "one", 800, context(account, 1, "2026-12-03"))
    create_revision(account, "two", 700, context(account, 2, "2026-12-04"))
    Zakat::AssessmentRevision.create!(user: users(:family_admin), assessment_key: "private",
      snapshot_revision: "private", amount: 400, assessment_context: context(account, 1, "2026-12-04"))

    get history_zakat_url, params: { locale: "ar" }
    assert_response :success
    assert_select "[dir=rtl] h1", "تاريخ التقييمات"
    assert_select "time[datetime='2026-12-04']"
    assert_includes response.body, "700.0 ILS"
    assert_not_includes response.body, "999.0 ILS"
    assert_includes response.headers.fetch("Cache-Control"), "no-store"

    get history_zakat_url(format: :csv)
    assert_response :success
    records = CSV.parse(response.body, headers: true)
    assert_equal %w[2 1], records["policy_version"]
    assert_equal %w[700.0 800.0], records["amount"]

    share.destroy!
    get history_zakat_url(format: :csv)
    assert_response :success
    assert_empty CSV.parse(response.body, headers: true)
  end

  test "estimates monthly savings from an accessible saved assessment and rejects a removed source" do
    account = accounts(:depository)
    create_revision(account, "previous", 800, context(account, 1, "2026-12-04"))
    revision = Zakat::AssessmentRevision.find_by!(snapshot_revision: "previous")

    travel_to Date.new(2026, 12, 5) do
      get history_zakat_url, params: { locale: "en", savings_revision: revision.id, target_on: "2027-02-01" }
      assert_response :success
      assert_includes response.body, "266.67 ILS per month for 3 installments"

      account_shares(:depository_shared_with_member).destroy!
      get history_zakat_url, params: { locale: "en", savings_revision: revision.id, target_on: "2027-02-01" }
      assert_includes response.body, "An accessible, confirmed assessment is needed"
      assert_not_includes response.body, "266.67"
    end
  end

  private

    def create_revision(account, snapshot, amount, assessment_context)
      Zakat::AssessmentRevision.create!(user: @user, assessment_key: account.id, snapshot_revision: snapshot, amount:,
        assessment_context:)
    end

    def context(account, version, date)
      { family_id: @user.family.id, assessed_on: date, currency: "ILS", policy_id: Zakat::CashAssessment::POLICY,
        policy_version: version, scope: "selected_accounts", account_ids: [ account.id ] }
    end
end
