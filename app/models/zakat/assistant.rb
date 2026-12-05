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
    ].freeze
    POLICY_SOURCE = "cash-policy-v1.md".freeze
    ALL_SOURCES = (SOURCES + [ POLICY_SOURCE ]).freeze
    SECTION_CHAR_BUDGET = 24_000
    # Every cited file links to the submission branch, where the research lives.
    GITHUB_BASE = "https://github.com/anasjaidi2/sure/blob/sidequest/zakat/docs/zakat".freeze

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
      - Cite the exact filename of every file you used, inline, like
        (hanafi-research.md). Never name a file that is not in the excerpts.
      - When the excerpts carry more than one madhhab, present each school under
        its own bold label with its cited filename, and keep them clearly apart.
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
      Format: short paragraphs or a compact list, at most 220 words. No headings
      larger than bold text. Write numbers with the unit the source used.
    TEXT

    SCOPE_RULES = <<~TEXT.freeze
      Scope: zakat rules, nisab, hawl, asset types, the four madhhabs as documented,
      and how to use the Zakat screens in Sure. Anything else (other fintech
      questions, unrelated topics, personal data requests) gets the not-covered
      reply from your instructions.
    TEXT

    # Questions asking for a comparison between the schools must receive
    # excerpts from all four research files, so the answer can present each
    # school separately instead of one at a time.
    COMPARISON_INTENT = [
      /مقارن/, /قارن/, /الفرق بين/, /الفروق/, /مذاهب/, /المذاهب/, /كل المذاهب/,
      /أربع المدارس/, /الحنفية والمالكية/, /compare/i, /compar/i, /differ/i,
      /difference/i, /\bschools?\b/i, /madhhab/i, /madhhabs/i, /\bfour\b/i
    ].freeze

    Answer = Data.define(:status, :reason, :text, :sources) do
      def answered? = status == :answered
      def error? = status == :fallback && %i[ai_unavailable model_error model_refused].include?(reason)
    end

    # Splits each source into its ## sections once per process, so retrieval
    # can pick the parts a question actually touches.
    class Knowledge
      Section = Data.define(:file, :title, :text)

      def self.sections
        @sections ||= ALL_SOURCES.flat_map do |file|
          body = Rails.root.join("docs/zakat", file).read
          parts = body.split(/^## /).drop(1)
          parts = [ body ] if parts.empty?
          parts.map { |part| Section.new(file:, title: part.lines.first.strip, text: "## #{part}".strip) }
        end
      end
    end

    class << self
      # One turn, stateless: the question carries all context. Raises nothing
      # for expected conditions; a failed model call degrades to a clear
      # error status and never to a locally authored answer.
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
        instructions, request_files = build_prompt(trimmed)
        response = provider.chat_response(trimmed, model:, instructions:)
        text = extract_text(response)
        return fallback(:model_refused) if text.blank?

        # Only files the model names AND that were present in the request count
        # as citations; anything else is an ungrounded mention we drop.
        cited = ALL_SOURCES.select { |file| text.include?(file) } & request_files
        Answer.new(:answered, nil, text, cited)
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
      Answer.new(:fallback, reason, I18n.t("zakat.assistant.fallbacks.#{reason}"), [])
    end

    # Returns [instructions, files included in the request]. Keeps the model
    # anchored: the retrieved sections are the only permitted knowledge.
    private_class_method def self.build_prompt(question)
      instructions = INSTRUCTIONS + "\n" + FORMAT_RULES + "\n" + SCOPE_RULES + "\n\n" +
        "## Sources (docs/zakat)\n#{retrieved_sections(question)}"
      [ instructions, ALL_SOURCES.select { |file| instructions.include?(file) } ]
    end

    private_class_method def self.retrieved_sections(question)
      keywords = question.scan(/[\p{L}\p{N}]{2,}/).map(&:downcase).uniq
      scored = Knowledge.sections.map do |section|
        body = section.text.downcase
        [ section, keywords.count { |word| body.include?(word) } ]
      end
      budget = SECTION_CHAR_BUDGET
      picked = comparison?(question) ? per_file_picks(scored) : keyword_picks(scored)
      picked.filter_map do |section|
        excerpt = section.text.length > budget ? truncated(section.text, budget) : section.text
        budget -= excerpt.length
        "### #{section.file} · #{section.title}\n#{excerpt}"
      end.join("\n\n")
    end

    private_class_method def self.comparison?(question)
      COMPARISON_INTENT.any? { |pattern| question.match?(pattern) }
    end

    # The best-scoring section of every madhhab file, then the policy section
    # that explains what Sure actually calculates. Each file keeps a guaranteed
    # share of the budget, so a big file's section is cut at a line boundary
    # rather than crowding the other schools out of the comparison.
    private_class_method def self.per_file_picks(scored)
      share = SECTION_CHAR_BUDGET / (ALL_SOURCES.size + 1)
      SOURCES.filter_map do |file|
        candidates = scored.select { |section, _| section.file == file }
        best = candidates.max_by { |_, score| score }&.first
        next unless best

        best.text.length <= share ? best : clipped(best, share)
      end + scored.select { |section, _| section.file == POLICY_SOURCE }.map(&:first).first(1)
    end

    # Cuts at the last line boundary inside the share, never mid-word, and
    # marks the excerpt as partial so the model knows the file continues.
    private_class_method def self.clipped(section, share)
      head = section.text[0, share]
      cut = head.rindex("\n") || share
      partial = head[0, cut].strip
      Knowledge::Section.new(file: section.file, title: section.title, text: partial + "\n\n[المقتطف مقطوع والملف يكمل القاعدة]")
    end

    private_class_method def self.truncated(text, budget)
      head = text[0, budget]
      cut = head.rindex("\n") || budget
      head[0, cut].rstrip + "\n\n[المقتطف مقطوع والملف يكمل القاعدة]"
    end

    private_class_method def self.keyword_picks(scored)
      ranked = scored.sort_by { |_, score| -score }
      picked = ranked.take_while { |_, score| score > 0 }
      picked = ranked.first(3) if picked.empty?
      picked.map(&:first)
    end
  end
end
