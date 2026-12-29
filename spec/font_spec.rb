# frozen_string_literal: true

RSpec.describe Okab::Font do
  let(:source_sans) { described_class.load(File.expand_path("fixtures/SourceSans3-Regular.otf", __dir__)) }
  let(:abel) { described_class.load(File.expand_path("fixtures/Abel-Regular.ttf", __dir__)) }
  let(:document) { Okab::Document.new }

  # The font objects of a PDF, by the text "Type0", "CIDFont", "FontDescriptor", "FontFile", "ToUnicode", and "CIDToGIDMap".
  def embedded(document)
    objects = document.render.scan(/^(\d+) 0 obj\n(.*?)\nendobj\n/mn).to_h { |number, object| [number.to_i, object] }
    follow = ->(object, key) { objects[object[/\/#{key} \[?(\d+) 0 R/, 1].to_i] if object.include?("/#{key} ") }
    inflate = ->(object) { object && Zlib::Inflate.inflate(object[/\nstream\n(.*)\nendstream\z/mn, 1]) }
    type0 = objects.values.find { |object| object.include?("/Subtype /Type0") }
    cid_font = follow.call(type0, "DescendantFonts")
    descriptor = follow.call(cid_font, "FontDescriptor")
    {type0: type0, cid_font: cid_font, descriptor: descriptor, file: inflate.call(follow.call(descriptor, "FontFile2")),
      gids: inflate.call(follow.call(cid_font, "CIDToGIDMap")), unicode: inflate.call(follow.call(type0, "ToUnicode"))}
  end

  def widths(font) = font[:cid_font][%r{/W \[1 \[(.*?)\]\]}, 1].split.map(&:to_i)

  it "embeds a TrueType subset whose glyphs keep their text and widths" do
    page = document.page(width: 200, height: 100)
    page.text("Wi AV, Wi", x: 10, y: 60, font: abel, size: 14)
    font = embedded(document)
    expect(font[:type0]).to match(%r{/BaseFont /[A-Z]{6}\+Abel /Encoding /Identity-H })
    expect(font[:cid_font]).to include("/Subtype /CIDFontType2 ")
    subset = Alhena::Font.new(font[:file])
    expect(subset.glyph_count).to eq(7)
    gids = font[:gids].unpack("n*")
    expect(gids.length).to eq(7)
    expect(gids.first).to eq(0)
    characters = %w[W i] + [" "] + %w[A V ,]
    expect(gids.drop(1).map { |gid| subset.advance_width(gid) }).to eq(characters.map { |text| abel.measure(text, size: 2048).round }), gids.inspect
    expect(widths(font)).to eq(characters.map { |text| abel.measure(text, size: 1000).round })
    expect(font[:unicode][/beginbfchar.*/m].scan(/^<(\h{4})> <(\h+)>$/)).to eq(characters.each_with_index.map { |text, index| [format("%04X", index + 1), format("%04x", text.ord)] })
    scale = ->(value) { (value * 1000.0 / 2048).round }
    face = abel.face
    expect(font[:descriptor]).to include("/FontBBox [#{subset.bbox.map(&scale).join(" ")}]", "/Ascent #{scale.call(face.ascent)} /Descent #{scale.call(face.descent)} ")
    expect(page.operations.last[4]).to eq([1, 2, 3, 4, 5, 6, 3, 1, 2].pack("n*"))
  end

  it "embeds a whole TrueType font on request and draws with it" do
    whole = described_class.embed(document, abel, subset: false)
    expect(whole.subset).to be(false)
    page = document.page(width: 200, height: 100)
    page.text("AV", x: 0, y: 0, font: whole, size: 10)
    page.text_block("A", x: 0, y: 20, width: 50, font: whole, size: 10, line_height: 12)
    pdf = document.render
    expect(pdf.scan("/FontDescriptor /FontName").length).to eq(1)
    font = embedded(document)
    face = Alhena::Font.new(font[:file])
    expect(face.glyph_count).to eq(abel.face.glyph_count)
    expect(font[:gids].unpack("n*")).to eq([0, *abel.face.glyph_ids("AV")])
    expect(font[:descriptor]).to include("/Length1").or include("/FontFile2")

    described_class.embed(other = Okab::Document.new, source_sans, subset: false)
    other.page(width: 1, height: 1)
    expect { other.render }.to raise_error(Alhena::UnsupportedFont, /subset: true/)
  end

  it "splits long Unicode maps into parts of at most 100 characters" do
    text = (0x21..0x7e).map { |code| code.chr("UTF-8") }.join + (0xc0..0xff).map { |code| [code].pack("U") }.join
    document.page(width: 1, height: 1).text(text, x: 0, y: 0, font: abel, size: 1)
    unicode = embedded(document)[:unicode]
    expect(unicode.scan(/^(\d+) beginbfchar\n(.*?)\nendbfchar$/m).map { |count, lines| [count.to_i, lines.lines.length] }).to eq([[100, 100], [58, 58]])
  end

  it "shows kerned pairs with their exact distance" do
    kerning = abel.face.kerning(*abel.face.glyph_ids("AV"), size: 1000)
    expect(kerning).to be < -10
    show = ->(text) { document.page(width: 9, height: 9).text(text, x: 0, y: 0, font: abel, size: 9, kerning: true).content(fonts: {document.embed_font(abel).object_id => "F1"})[/Td (.*) ET/, 1] }
    back = abel.face.kerning(*abel.face.glyph_ids("VA"), size: 1000)
    distances = [kerning, back].map { |value| Okab::PDF::Encoding.number(-value) }
    expect(show.call("AV")).to eq("[<0001> #{distances[0]} <0002>] TJ")
    expect(show.call("AVAA")).to eq("[<0001> #{distances[0]} <0002> #{distances[1]} <00010001>] TJ")
    expect(show.call("AA")).to eq("<00010001> Tj")
    expect(show.call("A")).to eq("<0001> Tj")
    expect(show.call("")).to eq("<> Tj")
  end

  it "joins a variation selector to its character" do
    font = document.embed_font(abel)
    texts = ->(string) { font.encode(string).unpack("n*").map { |cid| font.characters.fetch(cid) } }
    letter = abel.face.glyph_id("A".ord)
    [0xfe00, 0xfe0f, 0xe0100, 0xe01ef].each do |selector|
      sequence = ["A".ord, selector].pack("U*")
      expect(texts.call("#{sequence}V#{sequence}").map(&:first)).to eq([sequence, "V", sequence])
      expect(texts.call(sequence)).to eq([[sequence, letter]])
      expect(texts.call([selector].pack("U"))).to be_empty
    end
    [0xfdff, 0xfe10, 0xe00ff, 0xe01f0].each { |code| expect(texts.call(["A".ord, code].pack("U*")).map(&:first)).to eq(["A", [code].pack("U")]) }

    # No fixture has variation sequences, so this face draws a B for the first of them.
    face = Alhena::Font.open(File.expand_path("fixtures/Abel-Regular.ttf", __dir__))
    other = face.glyph_id("B".ord)
    face.define_singleton_method(:glyph_id) { |code, variation_selector: nil| variation_selector == 0xfe00 ? other : variation_selector ? 0 : super(code) }
    font = document.embed_font(face)
    expect(texts.call("A\u{fe00}A\u{fe01}A").map(&:last)).to eq([other, letter, letter])
  end

  it "encodes shaped glyphs with their text" do
    font = document.embed_font(abel)
    last = abel.face.glyph_count - 1
    [-1, last + 1, "1", 1.0, nil].each { |glyph| expect { font.encode_glyph(glyph, unicode: "a") }.to raise_error(ArgumentError, /invalid glyph ID/) }
    [nil, 1, "\xFF", "a".b, "a".encode("UTF-16LE")].each { |text| expect { font.encode_glyph(1, unicode: text) }.to raise_error(ArgumentError, /glyph text/) }
    codes = [[0, "a"], [last, "b"], [0, "a"], [1, ""], [last, "a"]].map { |glyph, text| font.encode_glyph(glyph, unicode: text).unpack1("n") }
    expect(codes).to eq([1, 2, 1, 3, 4])
    expect(font.characters.drop(1).to_h).to eq(1 => ["a", 0], 2 => ["b", last], 3 => ["\uFFFD", 1], 4 => ["a", last])
    page = document.page(width: 9, height: 9).glyph(3, x: 1, y: 2, font: abel, size: 5, unicode: "c")
    expect(page.content(fonts: {document.embed_font(abel).object_id => "F1"})).to eq("0.0 0.0 0.0 rg\nBT /F1 5.0 Tf 0.0 Tc 0 Tr 1.0 2.0 Td <0005> Tj ET\n")
  end

  it "encodes at most 65,535 characters" do
    font = document.embed_font(abel)
    65_534.times { |index| font.encode_glyph(1, unicode: "#{index}") }
    expect(font.encode("A").unpack1("n")).to eq(65_535)
    expect(font.encode("A").unpack1("n")).to eq(65_535)
    expect { font.encode("V") }.to raise_error(ArgumentError, /65,535/)
    expect { font.encode_glyph(1, unicode: "V") }.to raise_error(ArgumentError, /65,535/)
    expect(font.encode_glyph(1, unicode: "65533").unpack1("n")).to eq(65_534)
    font = document.embed_font(source_sans)
    65_535.times { |index| font.encode_glyph(1, unicode: "#{index}") }
    expect(font.encode_glyph(1, unicode: "65534").unpack1("n")).to eq(65_535)
  end

  it "refuses text and sizes that it cannot measure" do
    not_text = [nil, 1, "\xFF", "a".b, "a".encode("UTF-16LE")]
    not_positive = [nil, "1", 0, -1, Float::NAN, Float::INFINITY]
    not_text.each do |text|
      expect { abel.measure(text, size: 1) }.to raise_error(ArgumentError, /UTF-8/)
      expect { abel.wrap(text, size: 1, width: 1) }.to raise_error(ArgumentError, /UTF-8/)
    end
    not_positive.each do |value|
      expect { abel.measure("a", size: value) }.to raise_error(ArgumentError, /size must/)
      expect { abel.wrap("a", size: value, width: 1) }.to raise_error(ArgumentError, /size and width/)
      expect { abel.wrap("a", size: 1, width: value) }.to raise_error(ArgumentError, /size and width/)
    end
    expect { abel.wrap("a", size: 1, width: Complex(1, 1)) }.to raise_error(ArgumentError, /size and width/)
    ["1", nil, Complex(1, 1), Float::INFINITY].each { |value| expect { abel.wrap("a", size: 1, width: 1, tracking: value) }.to raise_error(ArgumentError, /tracking/) }
    expect(abel.measure("", size: 1)).to eq(0)
  end

  it "fills every line of a paragraph as far as it goes" do
    texts = ["AVA To AVAVATo V", "To\n\nAV AV AV\n", "AVあToいV Ta", "a  b   c ", "A", ""]
    # At the size of the em, widths are whole font units, so the limits of a line are exact.
    size = abel.face.units_per_em
    [false, true].product([0, 7, -5]).each do |kerning, tracking|
      measure = ->(text) { abel.measure(text, size: size, kerning: kerning) + tracking * [text.length - 1, 0].max }
      texts.each do |text|
        limits = (0...text.length).flat_map { |from| (from...text.length).map { |to| measure.call(text[from..to].rstrip) } }
        limits.select { |limit| limit > size / 2 }.uniq.flat_map { |limit| [limit, limit - 1] }.each do |width|
          lines = abel.wrap(text, size: size, width: width, tracking: tracking, kerning: kerning)
          expect(lines.map { |line| line.gsub(/\s/, "") }.join).to eq(text.gsub(/\s/, "")) if tracking.zero?
          expect(lines.count("")).to be >= text.split("\n", -1).count("")
          lines.each { |line| expect(measure.call(line)).to be <= width, [text, width, lines].inspect if line.length > 1 }
          rest = text
          lines.each_cons(2) do |line, following|
            rest = rest[rest.index(line) + line.length..]
            next if following.empty? || rest.start_with?("\n")

            gap = rest[/\A\s*/]
            word = rest.lstrip[/\A(?:[^\sあい]+|.)/]
            word = word[0] if gap.empty? && !word.match?(/[あい]/) && !line.match?(/[あい]\z/)
            expect(measure.call(line + gap + word)).to be > width, [text, width, tracking, kerning, lines, line, word].inspect
          end
        end
      end
    end
    expect(abel.wrap("a\n\n", size: 1, width: 9)).to eq(["a", "", ""])
  end
end
