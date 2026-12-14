# coding: utf-8
require 'date'

class RestoreAgentDates
  # Splits a date expression into begin and end expressions, with the same results as migration 143
  # (ArchivesSpace v3.1.0 and later), so every version restores the same way.
  module DateExpression
    PROBABLE_DATE = /^\s*\d{4}([-\s]\d{2})?([-\s][0123]?\d{1})?\s*$/
    CONTAINS_PROBABLE_DATE = /\d{4}(-\d{2})?(-\d{2})?/
    TWO_DIGIT_END_YEAR = /^\d{2}(\d{2})\s?-\s?(\d{2})\s*$/
    YEAR_RANGE = /^(\d{3}[\d\?-]{1,2})\s?-\s?(\d{3}[\d\?-]{1,2})\s*$/
    ENDS_WITH_YEAR = /\d{4}\s*$/
    WORD_DAY_YEAR = /^\s?[[:alpha:]]+\.?(\s[0123]?\d,?)?\s\d{4}\s?$/

    # Tried in this order, the first that returns [begin, end] wins
    RULES = [:not_a_range, :two_digit_end_year, :year_range, :dashed_full_dates, :dash_between_dates,
             :slash_between_dates, :comma_between_dates, :dash_between_phrases].freeze

    # original: as given; text: one en or em dash made a hyphen; numeric: month names as numbers, from original
    Expression = Struct.new(:original, :text, :numeric)

    def self.split(original)
      expression = Expression.new(original, normalize_dashes(original), numeric_months(original))
      RULES.each do |rule|
        result = send(rule, expression)
        return result if result
      end
      [original, nil]
    end

    def self.normalize_dashes(original)
      text = original.dup
      text.sub!('–', '-') if text.split('–').size == 2
      text.sub!('—', '-') if text.split('—').size == 2
      text
    end

    def self.numeric_months(original)
      numeric = original.dup
      Date::MONTHNAMES.each_with_index { |name, i| numeric.sub!(name, two_digits(i)) if name }
      Date::ABBR_MONTHNAMES.each_with_index do |name, i|
        next unless name

        numeric.sub!("#{name}.", two_digits(i))
        numeric.sub!(name, two_digits(i))
      end
      numeric
    end

    def self.two_digits(number)
      number.to_s.rjust(2, '0')
    end

    def self.both?(parts, pattern)
      parts.size == 2 && parts.all? { |part| part.match?(pattern) }
    end

    # "undated", "bulk 1950-1960"
    def self.not_a_range(expression)
      [expression.original, nil] if expression.original.match?(/undated|bulk/i)
    end

    # "1950-75"
    def self.two_digit_end_year(expression)
      text = expression.text
      match = text.match(TWO_DIGIT_END_YEAR)
      [text[0..3], text[0..1] + text[-2..-1]] if match && match[1].to_i < match[2].to_i
    end

    # "1950-1975", "195--196-"
    def self.year_range(expression)
      match = expression.text.match(YEAR_RANGE)
      [match[1], match[2]] if match
    end

    # "1950-01-01-1960-12-31"
    def self.dashed_full_dates(expression)
      parts = expression.text.split('-')
      return unless parts.size > 2 && parts.size.even?

      dates = [parts[0...parts.size / 2], parts[parts.size / 2..-1]].map { |half| half.join('-') }
      dates if dates.all? { |date| date.match?(PROBABLE_DATE) }
    end

    # "1950 05-1960 07", "1950 May-1960 July"
    def self.dash_between_dates(expression)
      expression.text.split('-') if both?(expression.numeric.split('-'), PROBABLE_DATE)
    end

    # "1950/1960", "1950 May/1960 July"
    def self.slash_between_dates(expression)
      expression.text.split('/') if both?(expression.numeric.split('/'), PROBABLE_DATE)
    end

    # "1950, 1960 or later"
    def self.comma_between_dates(expression)
      text = expression.text
      parts = text.split(',')
      parts if parts.size == 2 && parts[0].match?(PROBABLE_DATE) && parts[1].match?(CONTAINS_PROBABLE_DATE) && !text.include?('-')
    end

    # "circa 1950 - before 1960", "Spring 3, 1950 - Fall 1960"
    # Migration 143 means to accept month names only, but its check never applies, so any word passes
    def self.dash_between_phrases(expression)
      text = expression.text
      parts = text.split('-')
      parts if (!text.include?(',') && both?(parts, ENDS_WITH_YEAR)) || both?(parts, WORD_DAY_YEAR)
    end

    private_class_method :normalize_dashes, :numeric_months, :two_digits, :both?, *RULES
  end
end
