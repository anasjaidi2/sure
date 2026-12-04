require "test_helper"

class ZakatControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:family_admin)
    @date = "2026-12-04"
    @policy = Zakat::AssessmentReview::POLICY_ID
    enable_preview(@user)
    ensure_tailwind_build
  end

  test "requires sign in and preview access" do
    get review_zakat_url
    assert_redirected_to new_session_url

    @user.update!(preferences: @user.preferences.merge("preview_features_enabled" => false))
    sign_in @user

    get zakat_url
    assert_redirected_to root_path

    post confirm_review_zakat_url
    assert_redirected_to root_path
  end

  test "renders Arabic setup and review and keeps the selected date and policy" do
    sign_in @user

    get zakat_url, params: { locale: "ar", assessment_date: @date, policy_id: @policy, demo: "1" }
    assert_response :success
    assert_select "a[href=?]", zakat_path, text: "زكاتي"
    assert_select "[dir=rtl][lang=ar] h1", "زكاتي"
    assert_select "input[name=assessment_date][value=?]", @date
    assert_select "option[selected][value=?]", @policy

    get review_zakat_url, params: { locale: "ar", assessment_date: @date, policy_id: @policy, demo: "1" }
    assert_response :success
    assert_select "[dir=rtl][lang=ar] h1", "مراجعة الأموال"
    assert_select "time[datetime=?][dir=ltr]", @date, minimum: 3
    assert_select "legend", "الحساب الجاري"
    assert_select "legend", "المسكن"
    assert_select "a[href=?]", zakat_path(assessment_date: @date, policy_id: @policy, locale: :ar, demo: "1")
    assert_includes response.body, "بيانات عرض تجريبية"
  end

  test "shows the exact daily cash snapshot and distinguishes a missing day" do
    sign_in @user
    account = accounts(:depository)
    account.balances.create!(date: @date, currency: account.currency, balance: 10, start_cash_balance: 10)

    get review_zakat_url, params: { locale: "en", assessment_date: @date, account_ids: [ account.id ] }
    assert_response :success
    assert_select "legend", account.name
    assert_includes response.body, Money.new(10, account.currency).format
    assert_includes response.body, "Sure daily balance"
    assert_includes response.body, "selected accounts only"

    get review_zakat_url, params: { locale: "en", assessment_date: "2026-12-05", account_ids: [ account.id ] }
    assert_response :success
    assert_includes response.body, "No balance is recorded"
    assert_not_includes response.body, "Sure daily balance"
  end

  test "links the Arabic review to an explicit result example and preserves the assessment context" do
    sign_in @user
    context = { locale: "ar", assessment_date: @date, policy_id: @policy, demo: "1" }

    get review_zakat_url, params: context
    assert_select "a[href=?]", result_zakat_path(context)

    get result_zakat_url, params: context
    assert_response :success
    assert_select "[dir=rtl][lang=ar] h1", "نتيجة الزكاة"
    assert_select "[data-zakat-amount]", "800.00 ILS"
    assert_select "a[href=?]", review_zakat_path(context)
    assert_includes response.body, "أمثلة توضيحية ثابتة"
  end

  test "result examples distinguish a confirmed zero from withheld totals" do
    sign_in @user
    context = { locale: "en", assessment_date: @date, demo: "1" }

    get result_zakat_url, params: context.merge(demo_case: "calculated_after_correction")
    assert_select "[data-zakat-amount]", "700.00 ILS"

    get result_zakat_url, params: context.merge(demo_case: "not_due")
    assert_select "[data-zakat-amount]", "0.00 ILS"

    get result_zakat_url, params: context.merge(demo_case: "missing_exchange_rate")
    assert_select "[data-zakat-amount]", count: 0
    assert_includes response.body, "A dated exchange rate is missing"

    get result_zakat_url, params: context.merge(demo_case: "needs_debt_review")
    assert_select "[data-zakat-amount]", count: 0
    assert_includes response.body, "Confirm whether a debt affects the assessment"

    get result_zakat_url, params: context.merge(demo_case: "updating")
    assert_select "[data-zakat-amount]", count: 0
    assert_select "[role=status]", text: /Sure is updating balances/
  end

  test "the Sure result with missing evidence does not borrow the demo total" do
    sign_in @user
    account = accounts(:depository)

    get result_zakat_url, params: { locale: "en", assessment_date: @date, account_ids: [ account.id ],
      demo_case: "calculated", attestation: { no_material_debt: "true" }, silver_prices: "5", display_amount: "800.00" }

    assert_response :success
    assert_select "[data-zakat-amount]", count: 0
    assert_includes response.body, "A confirmed result requires verified ownership shares"
    assert_not_includes response.body, "Demo result examples"
    assert_includes response.headers.fetch("Cache-Control"), "no-store"
  end

  test "shows exact-date statement evidence without filling the daily cash gap" do
    sign_in @user
    account = accounts(:depository)
    date = "2025-01-31"
    upload = ActionDispatch::Http::UploadedFile.new(
      tempfile: Tempfile.new([ "zakat-close", ".csv" ]), filename: "zakat-close.csv", type: "text/csv"
    )
    upload.tempfile.write("date,description,amount\n#{date},Deposit,100.00\n")
    upload.tempfile.rewind
    statement = AccountStatement.create_from_upload!(family: @user.family, account:, file: upload)
    statement.update!(period_end_on: date, currency: account.currency, closing_balance: 499)

    params = { locale: "en", assessment_date: date, account_ids: [ account.id ] }
    get review_zakat_url, params: params
    assert_response :success
    assert_includes response.body, "Closing balance for review (source unknown)"
    assert_not_includes response.body, "Statement closing balance for review"

    patch account_statement_url(statement), params: { account_statement: { closing_balance: "500.00" } }
    assert_response :redirect

    get review_zakat_url, params: params
    assert_response :success
    assert_includes response.body, "No balance is recorded"
    assert_includes response.body, "Manually edited closing balance for review"
    assert_not_includes response.body, "Closing balance for review (source unknown)"
    assert_not_includes response.body, "Sure daily balance"
    assert_select "time[datetime=?]", date

    get review_zakat_url, params: params.merge(assessment_date: "2025-02-01")
    assert_response :success
    assert_not_includes response.body, "Manually edited closing balance for review"

    post confirm_review_zakat_url, params: params.merge(asset_reviews: { account.id => { closing_balance: "499.99" } })
    assert_response :success
    assert_includes response.body, "closing balances provided for this date disagree"
    assert_not_includes response.body, "Manually edited closing balance for review"
    assert_equal 500, statement.reload.closing_balance

    member = users(:family_member)
    enable_preview(member)
    account.account_shares.find_or_initialize_by(user: member).update!(permission: "read_only")
    sign_in member
    get review_zakat_url, params: params
    assert_response :success
    assert_not_includes response.body, "Manually edited closing balance for review"
  ensure
    upload&.tempfile&.close!
  end

  test "lets the owner review a reported closing amount for a missing day" do
    sign_in @user
    account = accounts(:depository)
    date = "2025-01-15"
    request = { locale: "en", assessment_date: date, account_ids: [ account.id ],
      asset_reviews: { account.id => { closing_balance: "1200.25" } } }

    assert_no_difference "Balance.count" do
      post confirm_review_zakat_url, params: request
      assert_response :success
    end
    assert_includes response.body, "User-reported closing balance for review"
    assert_includes response.body, "No balance is recorded"
    assert_select "input[name=?][value=?]", "asset_reviews[#{account.id}][closing_balance]", "1200.25"

    request[:asset_reviews][account.id][:closing_balance] = "1e9"
    post confirm_review_zakat_url, params: request
    assert_response :unprocessable_entity

    member = users(:family_member)
    enable_preview(member)
    account.account_shares.find_or_initialize_by(user: member).update!(permission: "full_control")
    sign_in member
    request[:asset_reviews][account.id][:closing_balance] = "500"
    post confirm_review_zakat_url, params: request
    assert_response :unprocessable_entity
    assert_not_includes response.body, "User-reported closing balance for review"
  end

  test "rejects account IDs outside the viewer's scope on both routes" do
    viewer = users(:empty)
    enable_preview(viewer)
    sign_in viewer
    other_account = accounts(:depository)

    get review_zakat_url, params: { account_ids: [ other_account.id ] }
    assert_response :not_found
    assert_not_includes response.body, other_account.name

    get result_zakat_url, params: { account_ids: [ other_account.id ] }
    assert_response :not_found
    assert_not_includes response.body, other_account.name

    post confirm_review_zakat_url, params: { asset_reviews: { other_account.id => { ownership_percent: "100" } } }
    assert_response :not_found
    assert_not_includes response.body, other_account.name
  end

  test "a read only share can be displayed but cannot submit changes" do
    viewer = users(:family_member)
    enable_preview(viewer)
    account = accounts(:property)
    account.account_shares.find_or_initialize_by(user: viewer).update!(permission: "read_only")
    sign_in viewer

    get review_zakat_url, params: { locale: "en", account_ids: [ account.id ] }
    assert_response :success
    assert_select "legend", account.name
    assert_select "input[name=?]", "asset_reviews[#{account.id}][ownership_percent]", count: 0

    post confirm_review_zakat_url, params: { asset_reviews: { account.id => { purpose: "rental" } } }
    assert_response :not_found
  end

  test "validates and displays review details without changing the source property" do
    sign_in @user
    account = accounts(:property)
    prior_attributes = account.attributes
    input = { account.id => { purpose: "rental", ownership_percent: "25.5" } }

    post confirm_review_zakat_url, params: { assessment_date: @date, asset_reviews: input }
    assert_response :success
    assert_select "option[value=rental][selected]"
    assert_select "input[name=?][value=?]", "asset_reviews[#{account.id}][ownership_percent]", "25.5"
    assert_equal prior_attributes, account.reload.attributes

    input[account.id][:ownership_percent] = "101"
    post confirm_review_zakat_url, params: { assessment_date: @date, asset_reviews: input }
    assert_response :unprocessable_entity
  end

  test "explains the confirmed property purpose and avoids adding rent to the cash balance" do
    sign_in @user
    property = accounts(:property)
    cash = accounts(:depository)
    cash.balances.create!(date: @date, currency: cash.currency, balance: 800, start_cash_balance: 800)
    details = { acquisition: "purchase", acquired_on: "2024-01-01", purpose_since: "2024-01-01",
      ownership_percent: "100" }
    cases = {
      "personal_residence" => "The personal residence is excluded from this assessment.",
      "rental" => "Eligible rent already reflected in cash is counted there once.",
      "resale" => "Property purchased for resale needs a separate trade assessment."
    }

    cases.each do |purpose, explanation|
      post confirm_review_zakat_url, params: { locale: "en", assessment_date: @date,
        account_ids: [ property.id, cash.id ], asset_reviews: { property.id => details.merge(purpose:) } }
      assert_response :success
      assert_includes response.body, explanation
      assert_includes response.body, Money.new(800, cash.currency).format
    end

    post confirm_review_zakat_url, params: { locale: "en", assessment_date: @date, account_ids: [ property.id ],
      asset_reviews: { property.id => details.merge(purpose: "resale", acquisition: "inheritance") } }
    assert_response :success
    assert_includes response.body, "requires a review of how and when it was acquired."
  end

  test "rejects property evidence that takes effect before acquisition or after the assessment" do
    sign_in @user
    property = accounts(:property)

    %w[2023-12-31 2026-12-05].each do |purpose_since|
      post confirm_review_zakat_url, params: { assessment_date: @date, asset_reviews: {
        property.id => { purpose: "rental", acquired_on: "2024-01-01", acquisition: "purchase",
          purpose_since:, ownership_percent: "50" }
      } }
      assert_response :unprocessable_entity
    end
  end

  test "rejects unavailable policy and invalid assessment date" do
    sign_in @user

    get review_zakat_url, params: { policy_id: "unimplemented" }
    assert_response :unprocessable_entity

    get review_zakat_url, params: { assessment_date: "2026-02-30" }
    assert_response :unprocessable_entity
  end

  test "shows a localized empty state when no assets are available" do
    viewer = users(:empty)
    enable_preview(viewer)
    sign_in viewer

    get review_zakat_url, params: { locale: "ar" }
    assert_response :success
    assert_includes response.body, "لا توجد أموال للمراجعة"
  end

  test "returns 404 for a shared account without verified assessment ownership" do
    viewer = users(:family_member)
    enable_preview(viewer)
    sign_in viewer
    request = { assessment_date: @date, account_ids: [ accounts(:depository).id ] }

    assert_no_difference "Zakat::AssessmentRevision.count" do
      get result_zakat_url, params: request
      assert_response :not_found
      post publish_result_zakat_url, params: request
      assert_response :not_found
    end
  end

  test "reading a complete result does not publish and an explicit retry is idempotent" do
    sign_in @user
    request = { locale: "en", assessment_date: @date, account_ids: [ accounts(:depository).id ] }
    fixture = JSON.parse(Rails.root.join("docs/zakat/examples/assessment-v1.json").read)
      .fetch("cases").fetch("calculated").deep_symbolize_keys
    Zakat::AssessmentV1.any_instance.stubs(:call).returns(
      fixture.merge(processing_state: :ready, assessment_status: :calculated)
    )

    assert_no_difference "Zakat::AssessmentRevision.count" do
      get result_zakat_url, params: request
      assert_response :success
      assert_select "form[action=?][method=post]", publish_result_zakat_path(request.merge(policy_id: @policy))
    end

    assert_difference "Zakat::AssessmentRevision.count", 1 do
      post publish_result_zakat_url, params: request
      assert_response :see_other
    end

    assert_no_difference "Zakat::AssessmentRevision.count" do
      post publish_result_zakat_url, params: request
      assert_response :see_other
      follow_redirect!
      assert_response :success
    end
  end

  private
    def enable_preview(user)
      user.update!(preferences: (user.preferences || {}).merge("preview_features_enabled" => true))
    end
end
