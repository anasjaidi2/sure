require "application_system_test_case"

class ZakatAssetsTest < ApplicationSystemTestCase
  test "chooses Hanafi and calculates owned gold in an Arabic mobile dialog" do
    user = users(:family_admin)
    user.update!(locale: "ar", preferences: (user.preferences || {}).merge("preview_features_enabled" => true))
    travel_to Date.new(2026, 12, 5).noon do
      sign_in user
      page.current_window.resize_to(390, 844)

      visit zakat_path(locale: "ar")
      click_link "حاسبة الزكاة حسب نوع المال"
      %w[الحنفي المالكي الشافعي الحنبلي].each { |school| assert_text school }
      click_link "الحنفي"
      click_link "الذهب"

      within("dialog[open]") do
        click_link "معدن مملوك بالوزن والعيار، بما فيه الحلي"
      end
      within("dialog[open]") do
        assert_no_field "القيمة في بداية الحول بعملة التقييم"
        fill_in "وزن المعدن دون الأحجار عند بداية الحول (غ)", with: "120"
        fill_in "وزن المعدن دون الأحجار عند تمام الحول (غ)", with: "120"
        fill_in "العيار نفسه في التاريخين (ذهب من ٢٤، فضة من ١٠٠٠)", with: "18"
        fill_in "تاريخ بداية الحول", with: Date.new(2025, 12, 14)
        fill_in "تاريخ الاحتساب", with: Date.new(2026, 12, 4)
        fill_in "حصتك المملوكة في التاريخين (٪)", with: "100"
        select "نعم", from: "هل بقي شيء من الوعاء طوال الحول؟"
        select "لا", from: "هل يوجد دين مؤثر في الحساب؟"
        click_button "احسب الزكاة"

        assert_selector "[data-asset-zakat-amount]", text: /2.25/
        assert_text "غرام من المعدن الخالص"
      end
    end
  end
end
