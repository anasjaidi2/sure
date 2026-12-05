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

  test "loads market prices for the selected review date" do
    sign_in @user
    date = Date.new(2025, 1, 2)
    path = market_prices_zakat_path(assessment_date: date.iso8601, locale: "en")

    get review_zakat_url, params: { assessment_date: date.iso8601, locale: "en" }
    assert_select "turbo-frame#zakat-market-prices a[href=?]", path

    results = Zakat::MarketPrices::Result.new(date:, gold: BigDecimal("2332.12"), silver: nil,
      usd_ils: BigDecimal("3.65"), metals_status: :available, fx_status: :available)
    Zakat::MarketPrices.any_instance.expects(:call).returns(results)
    get path, headers: { "Turbo-Frame" => "zakat-market-prices" }

    assert_response :success
    assert_select "turbo-frame#zakat-market-prices time[datetime=?]", date.iso8601
    assert_includes response.body, "2332.12 USD per troy ounce"
    assert_includes response.body, "3.65 ILS per USD"
    assert_includes response.body, "No price is available for this date."
  end

  test "validates the market date and requires preview access" do
    get market_prices_zakat_path(assessment_date: "2025-01-02")
    assert_redirected_to new_session_url

    sign_in @user
    Zakat::MarketPrices.any_instance.expects(:call).never
    get market_prices_zakat_path(assessment_date: "2025-02-30")
    assert_response :unprocessable_entity
    get market_prices_zakat_path(assessment_date: Date.tomorrow.iso8601)
    assert_response :unprocessable_entity
  end

  test "renders Arabic setup and review and keeps the selected date and policy" do
    sign_in @user

    get zakat_url, params: { locale: "ar", assessment_date: @date, policy_id: @policy, demo: "1" }
    assert_response :success
    assert_select "a[href=?]", zakat_path, text: "Zakati"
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
    account.balances.find_or_initialize_by(date: @date, currency: account.currency).update!(balance: 10, start_cash_balance: 10)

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

  test "calculates a labeled demo outcome using Sure balances and matching server evidence" do
    sign_in @user
    family = @user.family
    family.update!(currency: "ILS")
    account = family.accounts.create!(name: "Demo cash", currency: "ILS", balance: 32_000,
      owner: @user, accountable: Depository.new)
    start = Date.new(2025, 12, 14)
    finish = Zakat::CivilHijri.anniversary(start)
    travel_to(finish.noon)
    Account::MarketDataImporter.any_instance.stubs(:import_all)
    account.entries.create!(date: start, name: "Opening", amount: 28_000, currency: "ILS",
      entryable: Valuation.new(kind: "opening_anchor"))
    account.entries.create!(date: finish, name: "Closing", amount: 0, currency: "ILS", entryable: Transaction.new)
    receipt = account.entries.create!(date: start + 30, name: "Duplicate receipt", amount: -4_000,
      currency: "ILS", entryable: Transaction.new)
    receipt.sync_account_later
    SyncJob.perform_now(account.syncs.incomplete.sole)
    evidence = { user_id: @user.id, family_id: family.id, assessment_date: finish.iso8601, currency: "ILS",
      ownership_shares: { account.id => "1" }, hawl_started_on: start.iso8601, no_material_debt: true,
      no_total_loss_during_hawl: true, silver_prices_per_gram: { start.iso8601 => "5", finish.iso8601 => "5" } }
    request = { locale: "en", assessment_date: finish.iso8601, account_ids: [ account.id ] }

    with_cash_evidence(evidence) do |file|
      get result_zakat_url, params: request
      assert_response :success
      assert_select "[data-zakat-amount]", "800.00 ILS"
      assert_includes response.body, "synthetic silver prices and eligibility evidence"
      assert_includes response.body, "zakat-demo-silver"
      assert_not_includes response.body, "Demo result examples"

      travel 1.second
      receipt.destroy!
      receipt.sync_account_later
      get result_zakat_url, params: request
      assert_select "[data-zakat-amount]", count: 0
      assert_includes response.body, "Sure is updating balances"

      SyncJob.perform_now(account.syncs.incomplete.sole)
      get result_zakat_url, params: request
      assert_select "[data-zakat-amount]", "700.00 ILS"

      evidence[:silver_prices_per_gram].delete(finish.iso8601)
      File.write(file.path, evidence.to_json)
      get result_zakat_url, params: request
      assert_select "[data-zakat-amount]", count: 0
      assert_includes response.body, I18n.t("zakat.result.reasons.missing_silver_price", locale: :en)

      evidence[:silver_prices_per_gram][finish.iso8601] = "5"
      File.write(file.path, evidence.to_json)
      get result_zakat_url, params: request.except(:account_ids)
      assert_select "[data-zakat-amount]", count: 0
      assert_not_includes response.body, "zakat-demo-silver"

      viewer = users(:family_member)
      enable_preview(viewer)
      account.account_shares.find_or_initialize_by(user: viewer).update!(permission: "read_only")
      sign_in viewer
      get result_zakat_url, params: request
      assert_response :not_found
      assert_not_includes response.body, "zakat-demo-silver"
    end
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
    cash.balances.find_or_initialize_by(date: @date, currency: cash.currency).update!(balance: 800, start_cash_balance: 800)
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
    initial = fixture.merge(processing_state: :ready, assessment_status: :calculated,
      snapshot: fixture.fetch(:snapshot).merge(source: "sure"))
    Zakat::AssessmentV1.any_instance.stubs(:call).returns(initial)
    first_revision = initial.dig(:snapshot, :revision)

    assert_no_difference "Zakat::AssessmentRevision.count" do
      get result_zakat_url, params: request
      assert_response :success
      assert_select "form[action=?][method=post]", publish_result_zakat_path(request.merge(policy_id: @policy)) do
        assert_select "input[type=hidden][name=snapshot_revision][value=?]", first_revision
      end
    end

    assert_difference "Zakat::AssessmentRevision.count", 1 do
      post publish_result_zakat_url, params: request.merge(snapshot_revision: first_revision)
      assert_response :see_other
    end

    assert_no_difference "Zakat::AssessmentRevision.count" do
      post publish_result_zakat_url, params: request.merge(snapshot_revision: first_revision)
      assert_response :see_other
      follow_redirect!
      assert_response :success
    end

    corrected = initial.merge(amount: "700.0000", display_amount: "700.00",
      snapshot: initial.fetch(:snapshot).merge(revision: "newer-revision"))
    Zakat::AssessmentV1.any_instance.stubs(:call).returns(corrected)

    assert_no_difference "Zakat::AssessmentRevision.count" do
      post publish_result_zakat_url, params: request.merge(snapshot_revision: first_revision)
      assert_response :see_other
      assert_equal "The assessment changed. Review the current result before saving.", flash[:alert]
      follow_redirect!
      assert_select "[data-zakat-amount]", "700.00 ILS"
    end

    assert_difference "Zakat::AssessmentRevision.count", 1 do
      post publish_result_zakat_url, params: request.merge(snapshot_revision: corrected.dig(:snapshot, :revision))
      assert_response :see_other
      follow_redirect!
      assert_select "bdi", "800.0 → 700.00 ILS"
      assert_select "bdi", "(-100.0 ILS)"
    end
  end

  test "explains the demo correction from 800 to 700 in both languages" do
    sign_in @user
    context = { locale: "en", assessment_date: @date, demo: "1" }

    get explanation_zakat_url, params: context.merge(demo_case: "calculated_after_correction")
    assert_response :success
    assert_select "[data-zakat-explanation]", "800.00 → 700.00 ILS"
    assert_includes response.body, "duplicate entry was removed"
    assert_select "a[href=?]", result_zakat_path(context.merge(demo_case: "calculated_after_correction", policy_id: @policy))
    assert_includes response.headers.fetch("Cache-Control"), "no-store"

    get explanation_zakat_url, params: context.merge(demo_case: "calculated_after_correction", locale: "ar")
    assert_response :success
    assert_select "[dir=rtl][lang=ar] h1", "ليش تغيّرت زكاتي؟"
    assert_select "[data-zakat-explanation]", "800.00 → 700.00 ILS"
    assert_includes response.body, "حذف قيد مكرر"
  end

  test "withholds the explanation when the two results cannot be compared" do
    sign_in @user
    context = { locale: "en", assessment_date: @date, demo: "1" }

    get explanation_zakat_url, params: context.merge(demo_case: "not_due")
    assert_response :success
    assert_includes response.body, "cannot be compared"
    assert_select "[data-zakat-explanation]", count: 0

    get explanation_zakat_url, params: context.merge(demo_case: "updating")
    assert_response :success
    assert_includes response.body, "cannot be compared"
  end

  test "explains a saved revision change without inventing a verified cause" do
    sign_in @user
    request = { locale: "en", assessment_date: @date, account_ids: [ accounts(:depository).id ] }
    fixture = JSON.parse(Rails.root.join("docs/zakat/examples/assessment-v1.json").read)
      .fetch("cases").fetch("calculated").deep_symbolize_keys
    corrected = fixture.merge(
      snapshot: fixture.fetch(:snapshot).merge(revision: "demo-revision-b"),
      amount: "700.0000", eligible_amount: "700.0000"
    )

    Zakat::AssessmentV1.any_instance.stubs(:call).returns(
      fixture.merge(processing_state: :ready, assessment_status: :calculated)
    )
    post publish_result_zakat_url, params: request.merge(snapshot_revision: fixture.dig(:snapshot, :revision))
    assert_response :see_other

    Zakat::AssessmentV1.any_instance.stubs(:call).returns(
      corrected.merge(processing_state: :ready, assessment_status: :calculated)
    )
    post publish_result_zakat_url, params: request.merge(snapshot_revision: corrected.dig(:snapshot, :revision))
    assert_response :see_other

    get explanation_zakat_url, params: request
    assert_response :success
    assert_select "[data-zakat-explanation]", "800.00 → 700.00 ILS"
    assert_includes response.body, "has not been verified"
    assert_not_includes response.body, "duplicate"
  end

  test "returns 404 for an explanation outside the viewer's scope" do
    viewer = users(:empty)
    enable_preview(viewer)
    sign_in viewer

    get explanation_zakat_url, params: { account_ids: [ accounts(:depository).id ] }
    assert_response :not_found
    assert_not_includes response.body, accounts(:depository).name
  end

  test "the assistant card asks above the setup and renders the documented answer" do
    sign_in @user
    answer = Zakat::Assistant::Answer.new(:answered, nil,
      "نصاب الفضة ٥٩٥ غرامًا (hanafi-research.md).", [ "hanafi-research.md" ])
    Zakat::Assistant.stubs(:ask).with("شو نصاب زكاة النقد؟").returns(answer)

    get cash_zakat_url, params: { locale: "en" }
    assert_response :success
    assert_select "h2", text: "Zakat assistant"
    assert_select "[data-zakat-assistant-form]"
    assert_select "a[href='#zakat-assistant-question']", text: "Ask the Zakati assistant"

    post assistant_zakat_url, params: { locale: "en", question: "شو نصاب زكاة النقد؟" }
    assert_response :success
    assert_select "[data-zakat-assistant-answer]", text: /٥٩٥ غرامًا/
    assert_includes response.body, "hanafi-research.md"
    assert_select "a[href=?]",
      "https://github.com/anasjaidi2/sure/blob/sidequest/zakat/docs/zakat/hanafi-research.md"

    post assistant_zakat_url, params: { locale: "en", question: "شو نصاب زكاة النقد؟", chat_fragment: "1" }
    assert_response :success
    assert_select "[data-zakat-assistant-answer]", text: /٥٩٥ غرامًا/
    assert_select "[data-zakat-assistant-form]", count: 0
  end

  test "the assistant falls back when AI is unavailable and stays quiet without a question" do
    sign_in @user
    fallback = Zakat::Assistant::Answer.new(:fallback, :ai_unavailable,
      "The AI assistant is not enabled for this family yet.", [])
    Zakat::Assistant.stubs(:ask).with("شو نصاب؟").returns(fallback)

    post assistant_zakat_url, params: { locale: "en", question: "شو نصاب؟" }
    assert_response :success
    assert_includes response.body, "The AI assistant is not enabled"
    assert_select "[data-zakat-assistant-answer][role=status]", text: /The AI assistant is not enabled/

    get cash_zakat_url, params: { locale: "en" }
    assert_response :success
    assert_select "[data-zakat-assistant-answer]", count: 0
  end

  private

    def with_cash_evidence(evidence)
      key = "ZAKAT_DEMO_EVIDENCE_FILE"
      previous = ENV[key]
      Tempfile.create("zakat-cash-evidence") do |file|
        File.write(file.path, evidence.to_json)
        ENV[key] = file.path
        yield file
      end
    ensure
      ENV[key] = previous
    end

    def enable_preview(user)
      user.update!(preferences: (user.preferences || {}).merge("preview_features_enabled" => true))
    end
end
