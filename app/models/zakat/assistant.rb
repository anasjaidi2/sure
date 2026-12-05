require "bigdecimal"

module Zakat
  # Answers from the team's documented research and estimates amounts using
  # figures supplied in the question. Family records stay in the assessment.
  class Assistant
    SOURCES = %w[
      hanafi-research.md
      maliki-research.md
      shafii-research.md
      hanbali-zakat-sure.md
    ].freeze
    POLICY_SOURCE = "cash-policy-v1.md".freeze
    ALL_SOURCES = (SOURCES + [ POLICY_SOURCE ]).freeze
    SECTION_CHAR_BUDGET = 10_000
    CALCULATION = /\A\[(estimate_cash|silver_nisab)\s+(\d{1,15}(?:\.\d{1,8})?)\s+([A-Z]{3})\]\z/
    SCHOOL_NAMES = {
      hanafi: /hanafi|حنف[يية]/i,
      maliki: /maliki|مالك[يية]/i,
      shafii: /shafi|شافع[يية]/i,
      hanbali: /hanbali|حنبل[يية]/i
    }.freeze
    SCHOOL_SOURCES = SCHOOL_NAMES.keys.zip(SOURCES).to_h.freeze
    CASH_BALANCE = /
      (?:\b(?:eligible\s+)?cash\s+(?:balance|savings)\s*(?:of\s+|:\s*)?|رصيد\s+نقدي(?:\s+مؤهل)?\s*(?:قدره\s+|بقيمة\s+)?)
      (\d{1,3}(?:[,٬]\d{3})+(?:\.\d+)?|\d+(?:[.,]\d+)?)
      \s+(?:([a-z]{3})\b|شيكل(?:\s*\(ILS\))?)
    /ix
    TOPIC_TERMS = {
      /cash|money|bank|balance|نقد|رصيد/i => %w[نقد رصيد],
      /silver|فضة/i => %w[فضة],
      /gold|ذهب/i => %w[ذهب],
      /jewelry|jewellery|حلي|مجوهرات/i => %w[حلي استعمال],
      /property|house|rent|عقار|إيجار/i => %w[عقار إيجار أجرة],
      /trade|inventory|تجار|بضاع/i => %w[تجارة مخزون],
      /nisab|نصاب/i => %w[نصاب],
      /hawl|lunar|حول/i => %w[حول],
      /debt|loan|دين|قرض/i => %w[دين الديون]
    }.freeze
    SILVER_NISAB = /\bsilver\s+nisab\b|\bnisab\s+(?:for|of)\s+(?:pure\s+)?silver\b|نصاب\s+(?:ال)?فضة/i
    PER_GRAM_PRICE = /
      (?<![\p{L}\d.,٬+−-])
      (\d{1,3}(?:[,٬]\d{3})+(?:\.\d+)?|\d+(?:[.,]\d+)?)
      \s+(?:([a-z]{3})\b|شيكل(?:\s*\(ILS\))?)
      \s*(?:per\s+(?:a\s+)?gram\b|\/\s*g\b|(?:لكل\s+|لل)غرام|\/\s*غرام)
    /ix
    # Every cited file links to the submission branch, where the research lives.
    GITHUB_BASE = "https://github.com/anasjaidi2/sure/blob/sidequest/zakat/docs/zakat".freeze

    INSTRUCTIONS = <<~TEXT.freeze
      You are the Zakat assistant inside Sure, answering questions about zakat.
      Answer ONLY from the "## Sources" excerpts provided in this prompt. They are
      the team's documented research (hanafi, maliki, shafii, hanbali) and the
      adopted cash policy.
      - Answer in the same language as the question (Arabic or English), in simple
        language a beginner understands.
      - If users are unsure which school they follow, help them understand the
        choice and suggest asking a trusted local scholar or mufti. Never
        infer a person's school from their name or location.
      - Cite the exact filename of every file you used, inline, like
        (hanafi-research.md). Never name a file that is not in the excerpts.
      - When the excerpts carry more than one madhhab, present each school under
        its own label and cited filename when a comparison is requested. When
        the question names a single school, its research file governs the
        answer. Give the applicable calculation, assumptions, and result from
        that school's documented rules. The cash-policy rollout is about Sure's
        separate assessment screen. Never use its rollout status as a reason
        to withhold a documented answer or estimate in chat.
      - If the excerpts do not cover the question, say clearly that the documented
        research does not cover it, and suggest reading docs/zakat. Never invent
        rulings, numbers or sources.
      - For a requested estimate of eligible cash, when the question
        provides an eligible cash balance and an unambiguous currency, output only
        [estimate_cash 10000 ILS] with the exact supplied balance and currency.
        The app calculates the conditional estimate. Never substitute income,
        rent, vehicle or property value for eligible cash, and never guess inputs.
      - For a requested silver nisab using Sure's cash policy, when the question
        provides a positive price per gram of pure silver and its currency, output
        only [silver_nisab 5 ILS] with those inputs. The app calculates the threshold.
      - In these directives use plain decimal digits and an ISO currency code.
        For other asset types or a comparison, show the documented calculation,
        its inputs, and result if the supplied values suffice. Label assumptions
        and hypothetical amounts. If inputs are missing, give the next step and
        ask only for the missing details, citing the appropriate research file.
      - You have access only to the current question and the public excerpts.
      - For personal or unusual cases, end with one short line advising to consult
        a qualified scholar or mufti. Do not refuse the question because of it.
    TEXT

    FORMAT_RULES = <<~TEXT.freeze
      Format: short paragraphs or a compact list, at most 220 words. No headings
      larger than bold text. Write numbers with the unit the source used.
    TEXT

    SCOPE_RULES = <<~TEXT.freeze
      Scope: zakat rules, cash estimates, nisab, hawl, asset types, the four madhhabs as documented,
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
      /difference/i, /\bschools\b/i, /\bmadhhabs\b/i, /\bfour\b/i
    ].freeze

    Answer = Data.define(:status, :reason, :text, :sources) do
      def answered? = status == :answered
      def error? = status == :fallback && %i[ai_unavailable model_error model_refused].include?(reason)
    end

    # Keep table rows intact so retrieval can reach individual rules deep in a file.
    class Knowledge
      Section = Data.define(:file, :title, :text)

      def self.sections
        @sections ||= ALL_SOURCES.flat_map do |file|
          body = Rails.root.join("docs/zakat", file).read
          parts = body.split(/^## /).drop(1)
          parts = [ body ] if parts.empty?
          parts.flat_map do |part|
            title, *lines = part.lines
            lines.join.split(/\n{2,}|\n(?=\||- )/).filter_map do |block|
              block = block.strip
              next if block.empty? || block.match?(/\A\|[\s|:\-]+\z/)

              Section.new(file:, title: title.strip, text: block)
            end
          end
        end
      end
    end

    class << self
      # Each question carries its own context. An explicit silver price
      # can go straight to the policy calculator.
      def ask(question)
        trimmed = question.to_s.strip
        return fallback(:empty_question) if trimmed.blank? || trimmed.length > 1000
        schools = requested_schools(trimmed)
        if schools.one? && !comparison?(trimmed) && (calculation = explicit_cash_calculation(trimmed))
          return calculated_answer(calculation, trimmed, school: schools.first)
        end
        if (calculation = explicit_silver_calculation(trimmed))
          return calculated_answer(calculation, trimmed)
        end

        plan = Ai.plan(:chat, family: Current.family, user: Current.user)
        return fallback(:ai_unavailable) unless plan && !plan.route.agent?

        model = plan.model
        provider = Provider::Registry.get_provider(model.endpoint.protocol == :anthropic ? :anthropic : :openai)
        return fallback(:ai_unavailable) unless provider

        instructions, request_files = build_prompt(trimmed)
        response = Ai::CallContext.call(feature: :chat, model:) do
          provider.chat_response(trimmed, model: model.name, instructions:)
        end
        return fallback(:model_error) unless response.success?

        text = extract_text(response.data)
        return fallback(:model_refused) if text.blank?
        directive = text.sub(/\A```(?:text)?\s*([\s\S]*?)\s*```\z/, '\1').delete_prefix("`").delete_suffix("`")
        if (calculation = CALCULATION.match(directive))
          return fallback(:model_refused) if schools.size > 1 || comparison?(trimmed)
          return fallback(:model_refused) if schools.any? && calculation[1] != "estimate_cash"

          return calculated_answer(calculation, trimmed, school: schools.first)
        end

        # Only files the model names AND that were present in the request count
        # as citations; anything else is an ungrounded mention we drop.
        cited = text.scan(/[a-z][a-z\d-]*\.md\b/i).uniq
        return fallback(:model_refused) if cited.empty? || (cited - request_files).any?
        return fallback(:model_refused) unless schools.all? { |school| cited.include?(SCHOOL_SOURCES.fetch(school)) }

        Answer.new(:answered, nil, text, cited)
      rescue StandardError => e
        Rails.logger.warn("[Zakat::Assistant] falling back: #{e.class}")
        fallback(:model_error)
      end
    end

    private_class_method def self.extract_text(response)
      response.messages.map(&:output_text).join("\n").strip
    end

    private_class_method def self.explicit_silver_calculation(question)
      return unless question.match?(SILVER_NISAB) && !comparison?(question)
      return if (requested_schools(question) - [ :hanafi ]).any?

      prices = normalize_digits(question).scan(PER_GRAM_PRICE)
      return unless prices.one?

      input, code = prices.first
      CALCULATION.match("[silver_nisab #{normalize_number(input)} #{code&.upcase || 'ILS'}]")
    end

    private_class_method def self.explicit_cash_calculation(question)
      normalized = normalize_digits(question)
      return unless normalized.scan(/\d[\d.,٬]*/).one?

      balance = normalized.match(CASH_BALANCE)
      return unless balance

      input, code = balance.captures
      CALCULATION.match("[estimate_cash #{normalize_number(input)} #{code&.upcase || 'ILS'}]")
    end

    private_class_method def self.calculated_answer(calculation, question, school: nil)
      operation, input, code = calculation.captures
      return fallback(:model_refused) unless Money::Currency.all.key?(code.downcase)

      value = BigDecimal(input)
      numbers = normalize_digits(question)
        .scan(/[-−]?(?:\d{1,3}(?:[,٬]\d{3})+(?:\.\d+)?|\d+(?:[.,]\d+)?)/)
      supplied = numbers.any? do |number|
        BigDecimal(normalize_number(number), exception: false) == value
      end
      return fallback(:model_refused) unless supplied
      return fallback(:model_refused) if operation == "silver_nisab" && value.zero?

      currency = Money::Currency.new(code)
      factor = operation == "estimate_cash" ? CashAssessment::RATE : CashAssessment::SILVER_GRAMS
      result = (value * factor).round(currency.default_precision, BigDecimal::ROUND_HALF_UP)
      amount = Money.new(result, currency).format(unit: code, format: "%n %u")
      if school
        school_name = I18n.t("zakat.assistant.calculations.schools.#{school}")
        note = I18n.t("zakat.assistant.calculations.school_notes.#{school}")
        text = I18n.t("zakat.assistant.calculations.school_cash", input:, currency: code, amount:, school: school_name, note:)
        return Answer.new(:answered, nil, text, [ SCHOOL_SOURCES.fetch(school) ])
      end

      text = I18n.t("zakat.assistant.calculations.#{operation}", input:, currency: code, amount:)
      Answer.new(:answered, nil, text, [ POLICY_SOURCE ])
    end

    private_class_method def self.normalize_digits(text)
      text.tr("٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹٫", "01234567890123456789.")
    end

    private_class_method def self.normalize_number(number)
      number.match?(/\A\d{1,3}(?:[,٬]\d{3})+(?:\.\d+)?\z/) ? number.delete(",٬") : number.tr(",", ".")
    end

    private_class_method def self.fallback(reason)
      Answer.new(:fallback, reason, I18n.t("zakat.assistant.fallbacks.#{reason}"), [])
    end

    # Returns [instructions, files included in the request]. Keeps the model
    # anchored: the retrieved sections are the only permitted knowledge.
    private_class_method def self.build_prompt(question)
      excerpts = retrieved_sections(question)
      instructions = INSTRUCTIONS + "\n" + FORMAT_RULES + "\n" + SCOPE_RULES + "\n\n" +
        "## Sources (docs/zakat)\n#{excerpts}"
      [ instructions, excerpts.scan(/^### ([a-z][a-z\d-]*\.md) · /).flatten.uniq & ALL_SOURCES ]
    end

    private_class_method def self.retrieved_sections(question)
      words = question.downcase.scan(/\p{L}{3,}/).uniq
      topics = TOPIC_TERMS.filter_map { |pattern, terms| terms if question.match?(pattern) }.flatten.uniq
      target_files = requested_schools(question).map { |school| SCHOOL_SOURCES.fetch(school) }
      files = target_files | SOURCES
      files += [ POLICY_SOURCE ] if target_files.empty?
      sections = Knowledge.sections.group_by(&:file)
      files.map do |file|
        ranked = sections.fetch(file).sort_by do |section|
          body = "#{section.title} #{section.text}".downcase
          -(words.count { |word| body.include?(word) } + 2 * topics.count { |topic| body.include?(topic) })
        end
        group_budget = target_files.one? && target_files.include?(file) ? 3500 : SECTION_CHAR_BUDGET / files.size
        group_budget = 1600 if target_files.one? && !target_files.include?(file)
        picked = ranked.first(group_budget > 2500 ? 5 : 3)
        share = group_budget / picked.size
        picked.map { |section| "### #{file} · #{section.title}\n#{section.text[0, share]}" }.join("\n\n")
      end.join("\n\n")
    end

    private_class_method def self.comparison?(question)
      COMPARISON_INTENT.any? { |pattern| question.match?(pattern) }
    end

    private_class_method def self.requested_schools(question)
      SCHOOL_NAMES.filter_map { |school, pattern| school if question.match?(pattern) }
    end
  end
end
