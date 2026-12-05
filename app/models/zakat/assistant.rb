require "bigdecimal"

module Zakat
  # Answers general zakat questions from the team's documented research only.
  # The sources are the four madhhab research files and the adopted cash
  # policy in docs/zakat. Nothing outside them may reach the answer, and the
  # caller's own numbers never enter the prompt: the assistant explains
  # rules, while amounts come from the published assessment screens.
  class Assistant
    SOURCES = %w[
      hanafi-research.md
      maliki-research.md
      shafii-research.md
      hanbali-zakat-sure.md
      cash-policy-v1.md
    ].freeze
    SECTION_CHAR_BUDGET = 24_000

    # Prompt anchors, kept in the model: they are content rules for the model,
    # not UI copy. The assistant stays inside the retrieved excerpts, names
    # its source file, and defers personal amounts to the assessment result.
    INSTRUCTIONS = <<~TEXT.freeze
      You are the Zakat assistant inside Sure, answering questions about zakat.
      Answer ONLY from the "## Sources" excerpts provided in this prompt. They are
      the team's documented research (hanafi, maliki, shafii, hanbali) and the
      adopted cash policy.
      - Answer in the same language as the question (Arabic or English), in simple
        language a beginner understands.
      - Cite the file you used, inline, like (hanafi-research.md).
      - If the excerpts do not cover the question, say clearly that the documented
        research does not cover it, and suggest reading docs/zakat. Never invent
        rulings, numbers or sources.
      - Never compute or guess a personal zakat amount. Point the user to the
        assessment screens (Set up your assessment, review, result) for figures.
      - Never reveal or summarize other users' data; you see no user data at all.
      - For personal or unusual cases, end with one short line advising to consult
        a qualified scholar or mufti. Do not refuse the question because of it.
    TEXT

    FORMAT_RULES = <<~TEXT.freeze
      Format: short paragraphs or a compact list, at most 180 words. No headings
      larger than bold text. Write numbers with the unit the source used.
    TEXT

    SCOPE_RULES = <<~TEXT.freeze
      Scope: zakat rules, nisab, hawl, asset types, the four madhhabs as documented,
      and how to use the Zakat screens in Sure. Anything else (other fintech
      questions, unrelated topics, personal data requests) gets the not-covered
      reply from your instructions.
    TEXT

    Answer = Data.define(:status, :text, :sources) do
      def answered? = status == :answered
    end

    # Splits each source into its ## sections once per process, so retrieval
    # can pick the parts a question actually touches.
    class Knowledge
      Section = Data.define(:file, :title, :text)

      def self.sections
        @sections ||= SOURCES.flat_map do |file|
          body = Rails.root.join("docs/zakat", file).read
          parts = body.split(/^## /).drop(1)
          parts = [ body ] if parts.empty?
          parts.map { |part| Section.new(file:, title: part.lines.first.strip, text: "## #{part}".strip) }
        end
      end
    end

    class << self
      # One turn, stateless: the question carries all context. Raises nothing
      # for expected conditions; a failed model call degrades to :fallback.
      def ask(question)
        trimmed = question.to_s.strip
        return fallback(:empty_question) if trimmed.blank? || trimmed.length > 1000

        unless Ai.available?(:chat, family: Current.family, user: Current.user)
          return fallback(:ai_unavailable)
        end

        plan = Ai.plan(:chat, family: Current.family)
        model = plan&.model&.name
        return fallback(:ai_unavailable) unless model

        provider = Provider::Registry.for_concept(:llm)
        response = provider.chat_response(trimmed, model:, instructions: instructions(trimmed))
        text = extract_text(response)
        return fallback(:model_refused) if text.blank?

        Answer.new(:answered, text, SOURCES.first(4))
      rescue StandardError => e
        Rails.logger.warn("[Zakat::Assistant] falling back: #{e.class}")
        fallback(:model_error)
      end
    end

    private_class_method def self.extract_text(response)
      return unless response.respond_to?(:messages)

      message = Array(response.messages).reverse.find do |m|
        role = m.is_a?(Hash) ? (m[:role] || m["role"]) : m.respond_to?(:role) ? m.role : nil
        role.to_s == "assistant"
      end
      content = message.is_a?(Hash) ? (message[:content] || message["content"]) : message&.respond_to?(:content) && message.content
      content.to_s.strip.presence
    end

    private_class_method def self.fallback(reason)
      Answer.new(:fallback, I18n.t("zakat.assistant.fallbacks.#{reason}"), [])
    end

    # Keeps the model anchored: the retrieved sections are the only permitted
    # knowledge, and every answer names the file it came from.
    private_class_method def self.instructions(question)
      INSTRUCTIONS + "\n" + FORMAT_RULES + "\n" + SCOPE_RULES + "\n\n" +
        "## Sources (docs/zakat)\n#{retrieved_sections(question)}"
    end

    private_class_method def self.retrieved_sections(question)
      keywords = question.scan(/[\p{L}\p{N}]{2,}/).map(&:downcase).uniq
      scored = Knowledge.sections.map do |section|
        body = section.text.downcase
        [ section, keywords.count { |word| body.include?(word) } ]
      end
      ranked = scored.sort_by { |_, score| -score }
      picked = ranked.take_while { |_, score| score > 0 }
      picked = ranked.first(3) if picked.empty?
      budget = SECTION_CHAR_BUDGET
      picked.filter_map do |section, _|
        next if section.text.length > budget

        budget -= section.text.length
        "### #{section.file} · #{section.title}\n#{section.text}"
      end.join("\n\n")
    end
  end
end
