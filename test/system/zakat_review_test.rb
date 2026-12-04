require "application_system_test_case"

class ZakatReviewTest < ApplicationSystemTestCase
  test "reviews sample assets and returns to setup on a narrow Arabic screen" do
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
    click_button "أكّد بيانات المراجعة"
    assert_text "تأكدت بيانات المراجعة لهذه الشاشة فقط."
    assert_selector "select option:checked", text: "تأجير", visible: :all

    click_link "رجوع إلى إعداد التقييم"
    assert_field "تاريخ التقييم", with: "2026-12-04"
    assert_field "سياسة الزكاة", with: Zakat::AssessmentReview::POLICY_ID
  end
end
