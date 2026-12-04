module PropertiesHelper
  def property_currency_options(codes)
    countries = country_options.group_by do |_, code|
      ISO3166::Country.new(code)&.currency_code
    end

    codes.map do |code|
      names = countries.fetch(code, []).flat_map do |label, country_code|
        [ label, LanguagesHelper::COUNTRY_MAPPING[country_code.to_sym] ]
      end
      [ code, code, { data: { currency_search: ([ currency_label(code) ] + names).join(" ") } } ]
    end
  end
end
