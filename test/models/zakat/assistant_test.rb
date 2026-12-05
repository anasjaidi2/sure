require "test_helper"

class Zakat::AssistantTest < ActiveSupport::TestCase
  include AiTestHelper

  setup do
    @user = users(:family_admin)
    @user.update!(ai_enabled: true)
    Current.session = Session.new(user: @user)
    use_ai_routes
  end

  teardown do
    Current.session = nil
  end

  test "answers from the documented research and names the source file" do
    captured = {}
    stub_answer("نصاب الفضة ٥٩٥ غرامًا (hanafi-research.md).", captured)

    answer = Zakat::Assistant.ask("شو نصاب زكاة النقد؟")

    assert_predicate answer, :answered?
    assert_nil answer.reason
    assert_includes answer.text, "hanafi-research.md"
    assert_equal [ "hanafi-research.md" ], answer.sources
    assert_equal "gpt-4.1-mini", captured[:model]
    assert_includes captured[:instructions], "hanafi-research.md"
    assert_includes captured[:instructions], "cash-policy-v1.md"
  end

  test "a comparison question receives excerpts from all four schools" do
    captured = {}
    stub_answer("Hanafi: ... (hanafi-research.md)\nMaliki: ... (maliki-research.md)", captured)

    answer = Zakat::Assistant.ask("شو الفرق بين المذاهب الأربعة في زكاة النقد؟")

    assert_predicate answer, :answered?
    Zakat::Assistant::SOURCES.each do |file|
      assert_includes captured[:instructions], file
    end
    assert_equal %w[hanafi-research.md maliki-research.md], answer.sources
  end

  test "cites only files that were present in the request" do
    stub_answer("جواب من ملف غير موجود: fabricated-research.md")

    answer = Zakat::Assistant.ask("شو نصاب زكاة النقد؟")

    assert_equal :model_refused, answer.reason
    assert_empty answer.sources
  end

  test "retrieves matching sections inside the character budget" do
    captured = {}
    stub_answer("الجواب.", captured)

    Zakat::Assistant.ask("ما حكم الذهب والفضة وعين العقار المؤجر؟")

    assert_includes captured[:instructions], "## Sources (docs/zakat)"
    assert_match(/### \S+\.md · /, captured[:instructions])
    assert captured[:instructions].length < Zakat::Assistant::SECTION_CHAR_BUDGET + 4000
  end

  test "an empty question falls back without calling the model" do
    Provider::Registry.expects(:get_provider).never

    answer = Zakat::Assistant.ask("   ")

    assert_equal :fallback, answer.status
    assert_equal :empty_question, answer.reason
    assert_includes answer.text, "Write your question"
  end

  test "an unavailable AI configuration falls back to the documented references" do
    use_no_ai

    answer = Zakat::Assistant.ask("شو نصاب زكاة النقد؟")

    assert_equal :fallback, answer.status
    assert_equal :ai_unavailable, answer.reason
    assert_predicate answer, :error?
    assert_includes answer.text, "docs/zakat"
  end

  test "a model failure degrades to a clear error status instead of raising" do
    llm = Object.new
    llm.define_singleton_method(:chat_response) do |*_args|
      raise Ai::Error, "endpoint down"
    end
    Provider::Registry.stubs(:get_provider).with(:openai).returns(llm)

    answer = Zakat::Assistant.ask("شو نصاب زكاة النقد؟")

    assert_equal :fallback, answer.status
    assert_equal :model_error, answer.reason
    assert_predicate answer, :error?
    assert_includes answer.text, "docs/zakat"
  end

  test "a blank model answer falls back instead of rendering nothing" do
    stub_answer("  ")

    answer = Zakat::Assistant.ask("شو نصاب زكاة النقد؟")

    assert_equal :fallback, answer.status
  end

  private

    def stub_answer(text, captured = {})
      llm = Object.new
      llm.define_singleton_method(:chat_response) do |_prompt, model:, instructions:|
        captured.merge!(model:, instructions:)
        data = Struct.new(:messages).new([ Struct.new(:output_text).new(text) ])
        Provider::Response.new(true, data, nil)
      end
      Provider::Registry.stubs(:get_provider).with(:openai).returns(llm)
    end
end
