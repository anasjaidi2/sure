require "test_helper"

class Zakat::AssistantCalculationTest < ActiveSupport::TestCase
  test "estimates cash and rounds to the currency precision" do
    answer = calculate("[estimate_cash 2975 ILS]", "How much zakat on an eligible cash balance of 2,975 ILS?")

    assert_predicate answer, :answered?
    assert_match(/74\.38 ILS/, answer.text)
    assert_equal [ Zakat::Assistant::POLICY_SOURCE ], answer.sources
  end

  test "calculates a quoted silver price without a provider response" do
    Ai.expects(:plan).never
    answer = Zakat::Assistant.ask("What is the silver nisab under Sure’s cash policy if pure silver costs 5 ILS per gram?")

    assert_predicate answer, :answered?
    assert_match(/2,975\.00 ILS/, answer.text)
    assert_equal [ Zakat::Assistant::POLICY_SOURCE ], answer.sources
  end

  test "accepts Arabic digits and currency when estimating silver nisab" do
    Ai.expects(:plan).never
    answer = Zakat::Assistant.ask("كم نصاب الفضة إذا كان سعر الفضة ٥ شيكل للغرام؟")

    assert_predicate answer, :answered?
    assert_match(/2,975\.00 ILS/, answer.text)
  end

  test "rejects amounts absent from the question and unsupported currencies" do
    assert_equal :model_refused, calculate("[estimate_cash 9999 ILS]", "Estimate for 5 ILS").reason
    assert_equal :model_refused, calculate("[estimate_cash 5 ZZZ]", "Estimate for 5 ZZZ").reason
  end

  test "rejects model directives that change a currency or substitute a salary or silver price" do
    balance = "How much zakat on an eligible cash balance of 10,000 ILS?"
    salary = "I receive a salary of 10,000 ILS. How much zakat applies?"
    gold_price = "What is the silver nisab if gold costs 5 ILS per gram?"
    silver_price = "What is the silver nisab if pure silver costs 5 ILS per gram?"

    assert_equal :model_refused, calculate("[estimate_cash 10000 USD]", balance).reason
    assert_equal :model_refused, calculate("[estimate_cash 10000 ILS]", salary).reason
    assert_equal :model_refused, calculate("[silver_nisab 5 ILS]", gold_price).reason
    assert_equal :model_refused, calculate("[silver_nisab 5 USD]", silver_price).reason
  end

  test "estimates an explicit cash balance using the requested school's research" do
    Ai.expects(:plan).never
    %w[hanafi maliki shafii hanbali].each do |school|
      answer = Zakat::Assistant.ask("Calculate #{school} zakat on an eligible cash balance of 10,000 ILS.")

      assert_predicate answer, :answered?
      assert_match(/250\.00 ILS/, answer.text)
      assert_equal [ Zakat::Assistant::SCHOOL_SOURCES.fetch(school.to_sym) ], answer.sources
    end
  end

  test "a single school question retrieves from all four with the requested school first" do
    instructions, files = Zakat::Assistant.send(:build_prompt, "What is the Maliki treatment of rental income?")

    assert_equal "maliki-research.md", files.first
    assert_equal Zakat::Assistant::SOURCES.sort, files.sort
    assert_includes instructions, "أجرة"
  end

  private

    def calculate(directive, question)
      Zakat::Assistant.send(:calculated_answer, Zakat::Assistant::CALCULATION.match(directive), question)
    end
end
