require "application_system_test_case"

class ZakatReviewTest < ApplicationSystemTestCase
  test "reviews sample assets and views their result on a narrow Arabic screen" do
    user = users(:family_admin)
    user.update!(locale: "ar", preferences: (user.preferences || {}).merge("preview_features_enabled" => true))
    sign_in user
    page.current_window.resize_to(390, 844)

    click_link "زكاتي", visible: true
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
end
