# frozen_string_literal: true

require "digest"

module Okab
  class Font
    attr_reader :face

    def self.load(path) = new(Alhena::Font.open(path))
    def self.embed(document, font, subset: true) = document.embed_font(font, subset: subset)

    def initialize(face)
      raise ArgumentError, "expected an Alhena::Font" unless face.is_a?(Alhena::Font)

      @face = face
    end

    def measure(text, size:, kerning: false)
      raise ArgumentError, "text must be valid UTF-8" unless text.is_a?(String) && text.encoding == Encoding::UTF_8 && text.valid_encoding?
      raise ArgumentError, "size must be finite and positive" unless size.is_a?(Numeric) && size.finite? && size.positive?

      extent(text, kerning).first * size.to_f / @face.units_per_em
    end

    # The lines Page#text_block draws, for sizing a block before placing it.
    def wrap(text, size:, width:, tracking: 0, kerning: false)
      raise ArgumentError, "text must be valid UTF-8" unless text.is_a?(String) && text.encoding == Encoding::UTF_8 && text.valid_encoding?
      raise ArgumentError, "size and width must be finite and positive" unless [size, width].all? { |value| value.is_a?(Numeric) && value.real? && value.finite? && value.positive? }
      raise ArgumentError, "tracking must be finite" unless tracking.is_a?(Numeric) && tracking.real? && tracking.finite?

      wrap_lines(text, size: size, width: width, tracking: tracking, kerning: kerning).map(&:first)
    end

    # Pairs each line with whether it ends its paragraph.
    def wrap_lines(text, size:, width:, tracking: 0, kerning: false)
      fits = ->(units, glyphs) { units * size.to_f / @face.units_per_em + tracking * [glyphs - 1, 0].max <= width }
      text.split("\n", -1).flat_map do |paragraph|
        lines = wrap_paragraph(paragraph, fits, kerning)
        lines.each_with_index.map { |line, index| [line, index == lines.length - 1] }
      end
    end

    private

    # Total advance in font units, number of glyphs, and the outer glyphs, which kern with their neighbors.
    def extent(text, kerning)
      glyphs = @face.glyph_ids(text)
      units = glyphs.sum { |glyph| @face.advance_width(glyph) }
      units += glyphs.each_cons(2).sum { |left, right| @face.kerning(left, right) } if kerning
      [units, glyphs.length, glyphs.first, glyphs.last]
    end

    def wrap_paragraph(paragraph, fits, kerning)
      lines, line, units, glyphs, last = [], +"", 0, 0, nil
      gap = ->(extent) { kerning && last && extent[2] ? @face.kerning(last, extent[2]) : 0 }
      append = lambda do |text, extent|
        line << text
        units += extent[0] + gap.call(extent)
        glyphs += extent[1]
        last = extent[3] || last
      end
      break_before = lambda do |extent|
        next if line.empty? || fits.call(units + extent[0] + gap.call(extent), glyphs + extent[1])
        lines << line.rstrip
        line, units, glyphs, last = +"", 0, 0, nil
      end
      paragraph.split(/(?<=\s)/).each do |token|
        # Whitespace may hang past the edge; it is stripped from the line.
        word = token.rstrip
        space = token.delete_prefix(word)
        word_extent = extent(word, kerning)
        break_before.call(word_extent) unless word.empty?
        if fits.call(*word_extent.first(2))
          append.call(word, word_extent)
        else
          word.each_grapheme_cluster do |cluster|
            cluster_extent = extent(cluster, kerning)
            break_before.call(cluster_extent)
            append.call(cluster, cluster_extent)
          end
        end
        append.call(space, extent(space, kerning)) unless space.empty?
      end
      lines << line.rstrip unless line.empty? && !paragraph.empty?
      lines
    end
  end

  class EmbeddedFont
    attr_reader :document, :font, :subset

    def initialize(document, font, subset: true)
      @document, @font, @subset = document, font, !!subset
      @cid_by_character, @characters = {}, {0 => ["\u0000", 0]}
    end

    def face = @font.face
    def measure(text, size:, kerning: false) = @font.measure(text, size: size, kerning: kerning)

    def encode(string)
      codepoints = string.codepoints
      cids = []
      codepoints.each_with_index do |codepoint, index|
        next if variation_selector?(codepoint)

        selector = variation_selector?(codepoints[index + 1]) ? codepoints[index + 1] : nil
        glyph = face.glyph_id(codepoint, variation_selector: selector)
        glyph = face.glyph_id(codepoint) if glyph.zero? && selector
        character = [codepoint, *([selector] if selector)].pack("U*")
        key = [character, glyph]
        cid = @cid_by_character[key]
        unless cid
          cid = @characters.length
          raise ArgumentError, "a PDF font cannot encode more than 65,535 characters" if cid > 65_535

          @cid_by_character[key] = cid
          @characters[cid] = [character, glyph]
        end
        cids << cid
      end
      cids.pack("n*")
    end

    # Splits encoded text where a pair kerns, as [bytes, adjustment before the next part in thousandths of the font size].
    def kerned(encoded)
      cids = encoded.unpack("n*")
      parts, start = [], 0
      cids.each_cons(2).with_index(1) do |(left, right), index|
        adjustment = face.kerning(@characters[left].last, @characters[right].last, size: 1000)
        next if adjustment.zero?

        parts << [encoded.byteslice(start * 2...index * 2), adjustment]
        start = index
      end
      parts << [encoded.byteslice(start * 2..), 0]
    end

    # Preserve glyph IDs produced by an external shaper instead of shaping the
    # source text a second time when a vector display list is embedded.
    def encode_glyph(glyph, unicode:)
      raise ArgumentError, "invalid glyph ID" unless glyph.is_a?(Integer) && glyph.between?(0, face.glyph_count - 1)
      raise ArgumentError, "glyph text must be valid UTF-8" unless unicode.is_a?(String) && unicode.encoding == Encoding::UTF_8 && unicode.valid_encoding?
      key = [unicode, glyph]
      cid = @cid_by_character[key]
      unless cid
        cid = @characters.length
        raise ArgumentError, "a PDF font cannot encode more than 65,535 characters" if cid > 65_535
        @cid_by_character[key] = cid
        @characters[cid] = [unicode.empty? ? "\uFFFD" : unicode, glyph]
      end
      [cid].pack("n")
    end

    def glyph_ids
      @characters.values.map(&:last).uniq
    end

    def subset_font
      if face.cff?
        raise Alhena::UnsupportedFont, "CID CFF embedding requires subset: true" unless @subset

        data = Alhena::Subset.build_cid(face, @characters.values.map(&:last))
        return [data, face, {}, true]
      end

      selected = @subset ? glyph_ids : (0...face.glyph_count).to_a
      data = Alhena::Subset.build(face, selected)
      subset_face = Alhena::Font.new(data)
      old_ids = Alhena::Subset.closure(face, [0, *selected].uniq)
      [data, subset_face, old_ids.each_with_index.to_h, false]
    end

    def characters = @characters

    def base_name(data)
      prefix = Digest::SHA256.hexdigest(data).upcase[0, 6].tr("0-9", "A-J")
      family = face.family.to_s.gsub(/[^A-Za-z0-9]/, "")
      "#{prefix}+#{family.empty? ? 'EmbeddedFont' : family}"
    end

    private

    def variation_selector?(codepoint)
      codepoint && ((0xfe00..0xfe0f).cover?(codepoint) || (0xe0100..0xe01ef).cover?(codepoint))
    end

  end
end
