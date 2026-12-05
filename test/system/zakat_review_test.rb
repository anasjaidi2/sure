require "application_system_test_case"

class ZakatReviewTest < ApplicationSystemTestCase
  test "reviews sample assets and views their result on a narrow Arabic screen" do
    user = users(:family_admin)
    user.update!(locale: "ar", preferences: (user.preferences || {}).merge("preview_features_enabled" => true))
    sign_in user
    page.current_window.resize_to(390, 844)

    click_link "زكاتي", visible: true
    click_link "الحنفي"
    click_link "نقد من حسابات Sure"
    click_link "جرّب باستخدام بيانات العرض"
    assert_text "بيانات عرض تجريبية"
    assert_field "تاريخ التقييم", with: "2026-12-04"
    click_button "راجع الأموال"
    assert_selector "[dir=rtl] h1", text: "مراجعة الأموال"
    assert_selector "legend", text: "المسكن"
    select "تأجير", from: "غرض العقار"
    select "شراء", from: "طريقة التملّك"
    fill_in "تاريخ التملّك", with: Date.new(2024, 1, 1)
    fill_in "تاريخ بدء هذا الغرض", with: Date.new(2024, 2, 1)
    click_button "أكّد بيانات المراجعة"
    assert_text "تأكدت بيانات المراجعة لهذه الشاشة فقط."
    assert_selector "select option:checked", text: "تأجير", visible: :all
    assert_field "تاريخ التملّك", with: "2024-01-01"
    assert_field "تاريخ بدء هذا الغرض", with: "2024-02-01"
    assert_text "الأجرة المؤهلة الظاهرة بالفعل في الرصيد النقدي تُحتسب هناك مرة واحدة."

    click_link "اعرض نتيجة الزكاة"
    assert_selector "[dir=rtl] h1", text: "نتيجة الزكاة"
    assert_selector "[data-zakat-amount]", text: "800.00 ILS"
    click_link "المثال بعد التصحيح"
    assert_selector "[data-zakat-amount]", text: "700.00 ILS"
    click_link "قيد التحديث"
    assert_text "جارٍ تحديث الأرصدة في Sure"
    assert_no_selector "[data-zakat-amount]"

    click_link "رجوع إلى مراجعة الأموال"
    click_link "رجوع إلى إعداد التقييم"
    assert_field "تاريخ التقييم", with: "2026-12-04"
    assert_field "سياسة الزكاة", with: Zakat::AssessmentReview::POLICY_ID
  end

  test "shows recalculated Sure balances and saves only the reviewed result in Arabic" do
    user = users(:family_admin)
    user.update!(locale: "ar", preferences: (user.preferences || {}).merge("preview_features_enabled" => true))
    family = user.family
    family.update!(currency: "ILS")
    account = family.accounts.create!(name: "Demo cash", currency: "ILS", balance: 32_000,
      owner: user, accountable: Depository.new)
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
    evidence = { user_id: user.id, family_id: family.id, assessment_date: finish.iso8601, currency: "ILS",
      ownership_shares: { account.id => "1" }, hawl_started_on: start.iso8601, no_material_debt: true,
      no_total_loss_during_hawl: true, silver_prices_per_gram: { start.iso8601 => "5", finish.iso8601 => "5" } }

    previous_evidence = ENV["ZAKAT_DEMO_EVIDENCE_FILE"]
    Tempfile.create("zakat-browser-evidence") do |file|
      File.write(file.path, evidence.to_json)
      ENV["ZAKAT_DEMO_EVIDENCE_FILE"] = file.path
      sign_in user
      page.current_window.resize_to(390, 844)
      visit review_zakat_path(locale: "ar", assessment_date: finish.iso8601, account_ids: [ account.id ])
      click_link "اعرض نتيجة الزكاة"
      assert_selector "[data-zakat-amount]", text: "800.00 ILS"
      click_button "احفظ مراجعة التقييم"
      page.document.synchronize do
        unless Zakat::AssessmentRevision.exists?(user: user, amount: 800)
          raise Capybara::ElementNotFound, "The initial assessment revision was not saved"
        end
      end

      travel 1.second
      receipt.destroy!
      receipt.sync_account_later
      refresh
      assert_text "جارٍ تحديث الأرصدة في Sure"
      assert_no_selector "[data-zakat-amount]"

      SyncJob.perform_now(account.syncs.incomplete.sole)
      refresh
      assert_selector "[data-zakat-amount]", text: "700.00 ILS"
      click_button "احفظ مراجعة التقييم"
      assert_text "800.0 → 700.00 ILS"
      revision = find("input[name=snapshot_revision]", visible: :hidden).value

      refresh
      assert_selector "[data-zakat-amount]", text: "700.00 ILS"
      assert_text "800.0 → 700.00 ILS"
      assert_equal revision, find("input[name=snapshot_revision]", visible: :hidden).value
      assert_equal 2, Zakat::AssessmentRevision.where(user: user).count
    end
  ensure
    ENV["ZAKAT_DEMO_EVIDENCE_FILE"] = previous_evidence
  end
end
