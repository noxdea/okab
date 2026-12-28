# frozen_string_literal: true

require "zlib"
require "tempfile"

RSpec.describe Okab do
  it "has a version number" do
    expect(Okab::VERSION).to eq("0.2.2")
  end

  it "renders deterministic PDF pages with links and outlines" do
    build = lambda do
      document = Okab::Document.new(title: "Quarterly report")
      cover = document.page(width: 595, height: 842) do |page|
        page.rect(20, 30, 100, 60).fill([0.2, 0.4, 0.8])
        page.clip { |path| path.rect(0, 0, 200, 200) }
        page.opacity(0.5) { page.transform(1, 0, 0, 1, 2, 3) { page.ellipse(30, 40, 12, 8).fill_and_stroke([0.1, 0.2, 0.3]) } }
        page.link([20, 30, 100, 60], uri: "https://example.com/report")
      end
      detail = document.page(width: 400, height: 300)
      cover.link([0, 0, 10, 10], page: detail)
      document.outline("Cover", page: cover)
      document.outline("Details", page: detail, level: 1)
      cover.link([0, 0, 10, 10], page: detail, top: 72.5)
      document.outline("Summary", page: detail, level: 1, top: 0)
      document.render
    end

    pdf = build.call
    expect(pdf).to start_with("%PDF-1.7\n".b)
    expect(pdf).to include("/Type /Pages /Count 2".b)
    expect(pdf).to include("/Subtype /Link".b)
    expect(pdf).to include("/Outlines".b)
    expect(pdf.scan(%r{/Dest \[\d+ 0 R (.*?)\]}).flatten.tally).to eq("/Fit" => 3, "/XYZ null 72.5 null" => 1, "/XYZ null 0.0 null" => 1)
    expect(pdf).to include("/GS1 gs".b)
    expect(pdf).to include("W n".b)
    expect(pdf).to include(" cm".b)
    expect(pdf).to end_with("%%EOF\n".b)
    expect(build.call).to eq(pdf)

    invalid_outline = Okab::Document.new
    page = invalid_outline.page(width: 100, height: 100)
    expect { invalid_outline.outline("Nested", page: page, level: 1) }.to raise_error(ArgumentError, /skip a parent/)
  end

  it "passes qpdf structural validation when qpdf is installed" do
    skip "qpdf is installed in the Linux PDF CI job" unless system("qpdf", "--version", out: File::NULL, err: File::NULL)

    document = Okab::Document.new
    document.page(width: 100, height: 100) { |page| page.rect(10, 10, 50, 50).stroke([0, 0, 0]) }
    Tempfile.create(["okab-check", ".pdf"]) do |file|
      file.binmode
      file.write(document.render)
      file.flush
      expect(system("qpdf", "--check", file.path, out: File::NULL, err: File::NULL)).to be(true)
    end
  end

  it "rejects documents without pages and invalid links" do
    expect { Okab::Document.new.render }.to raise_error(Okab::InvalidDocument, /no pages/)
    page = Okab::Document.new.page(width: 100, height: 100)
    expect { page.link([0, 0, 10, 10], uri: "javascript:alert(1)") }.to raise_error(ArgumentError, /URI/)
    expect { page.link([0, 0, 10, 10], uri: "https://example.com", page: page) }.to raise_error(ArgumentError)
    expect { page.link([0, 0, 10, 10], uri: "https://example.com", top: 5) }.to raise_error(ArgumentError, /top/)
    expect { page.link([0, 0, 10, 10], page: page, top: Float::NAN) }.to raise_error(ArgumentError, /top/)
  end

  it "writes PDF decimal numbers without exponent notation" do
    document = Okab::Document.new
    page = document.page(width: 100, height: 100)
    page.move_to(1e-8, 0).line_to(1, 1).stroke([1e-8, 0, 0])
    expect(document.render).to include("0.00000001 0.0 m".b)
    expect(document.render).not_to include("1.0e-08".b)
  end

  it "renders bold and italic text without changing its searchable characters" do
    font_path = File.expand_path("fixtures/SourceSans3-Regular.otf", __dir__)
    document = Okab::Document.new
    document.page(width: 200, height: 100) do |page|
      page.text("Styled", x: 10, y: 60, font: Okab::Font.load(font_path), size: 12, bold: true, italic: true)
    end

    pdf = document.render
    expect(pdf).to include("2 Tr".b, "1 0 0.2 1 10.0 60.0 Tm".b)
    expect(pdf).to include("0.42 w".b)
  end

  context "when laying out text" do
    let(:font) { Okab::Font.load(File.expand_path("fixtures/SourceSans3-Regular.otf", __dir__)) }
    let(:page) { Okab::Document.new.page(width: 300, height: 300) }

    def runs(page)
      page.operations.map do |_, x, _, embedded, encoded, size, _, tracking|
        text = encoded.unpack("n*").map { |cid| embedded.characters.fetch(cid).first }.join
        [text, x, x + embedded.measure(text, size: size) + tracking * (text.length - 1)]
      end
    end

    it "does not count the space after a word against the line width" do
      width = font.measure("aaa bbb", size: 10) + 0.01
      page.text_block("aaa bbb ccc", x: 0, y: 90, width: width, font: font, size: 10, line_height: 12)
      expect(runs(page).map(&:first)).to eq(["aaa bbb", "ccc"])
      expect(font.wrap("aaa bbb ccc\r\n\n  d", size: 10, width: width)).to eq(["aaa bbb", "ccc", "", "  d"])
    end

    it "justifies to the edge except at the end of a paragraph" do
      page.text_block("aaa bbb ccc ddd eee fff\nend", x: 5, y: 90, width: 60, font: font, size: 10,
        line_height: 12, align: :justify)
      expect(runs(page).map(&:first)).to eq(["aaa bbb ccc", "ddd eee fff", "end"])
      expect(runs(page).map(&:last)).to match([be_within(0.001).of(65), be < 60, be < 40])
    end

    it "includes tracking when wrapping and aligning" do
      page.text_block("tracked words that wrap", x: 0, y: 90, width: 80, font: font, size: 10,
        line_height: 12, align: :right, tracking: 3)
      expect(runs(page).length).to be > 2
      expect(runs(page).map(&:last)).to all(be_within(0.001).of(80))
    end

    it "kerns pairs on request and measures what it draws" do
      kerned, plain = font.measure("AVATAR To", size: 1000, kerning: true), font.measure("AVATAR To", size: 1000)
      expect(kerned).to be < plain - 50
      page.text("AVATAR To", x: 0, y: 0, font: font, size: 1000, kerning: true)
      shown = page.document.render[/\[(<.*>)\] TJ/, 1]
      expect(shown.scan(/ (-?[\d.]+) /).flatten.sum(&:to_f)).to be_within(0.01).of(plain - kerned)
      expect(shown.scan(/<(\h+)>/).join.length).to eq(9 * 4)
    end

    it "wraps and aligns kerned lines by their kerned width" do
      width = font.measure("AVA To AVA", size: 10, kerning: true) + 0.001
      expect(font.wrap("AVA To AVA To", size: 10, width: width, kerning: true)).to eq(["AVA To AVA", "To"])
      expect(font.wrap("AVA To AVA To", size: 10, width: width)).to eq(["AVA To", "AVA To"])
      page.text_block("AVA To", x: 0, y: 0, width: 100, font: font, size: 10, line_height: 12, align: :right, kerning: true)
      expect(page.operations.last[1]).to be_within(0.001).of(100 - font.measure("AVA To", size: 10, kerning: true))
      narrow = font.measure("AVAV", size: 10, kerning: true) + 0.001
      expect(font.wrap("AVAVAVAV", size: 10, width: narrow, kerning: true)).to eq(%w[AVAV AVAV])
    end

    it "breaks Japanese lines between characters by their punctuation rules" do
      em = font.measure("あ", size: 10)
      wrap = ->(text, count) { font.wrap(text, size: 10, width: em * count + 0.001) }
      expect(wrap.call("あいうえおか", 4)).to eq(%w[あいうえ おか])
      expect(wrap.call("あいうえ、おか", 4)).to eq(%w[あいう え、おか])
      expect(wrap.call("あいう「えお」か", 4)).to eq(%w[あいう 「えお」 か])
      expect(wrap.call("あいうデータです", 4)).to eq(%w[あいう データで す])
      expect(wrap.call("あいう——えお", 4).first(2).join("|")).to start_with("あいう|——")
      expect(font.wrap("ab あいうえお", size: 10, width: font.measure("ab あいう", size: 10) + 0.001)).to eq(["ab あいう", "えお"])
      expect(font.wrap("あいabc", size: 10, width: font.measure("あいab", size: 10) + 0.001)).to eq(%w[あい abc])
    end

    it "rejects invalid wrapping dimensions" do
      expect { font.wrap("a", size: 10, width: 0) }.to raise_error(ArgumentError, /width/)
      expect { font.wrap("a", size: 10, width: 10, tracking: Float::NAN) }.to raise_error(ArgumentError, /tracking/)
      expect { font.wrap("a".b.force_encoding("Shift_JIS"), size: 10, width: 10) }.to raise_error(ArgumentError, /UTF-8/)
    end
  end

  it "restores a clip inside the block that opened it" do
    page = Okab::Document.new.page(width: 100, height: 100)
    page.transform(1, 0, 0, 1, 50, 50) { page.clip { |path| path.rect(0, 0, 10, 10) } }
    page.clip { |path| path.rect(0, 0, 50, 50) }
    page.rect(0, 0, 20, 20).fill([1, 0, 0])
    states = page.content(fonts: {}).lines.map(&:chomp).select { |line| ["q", "Q", "f"].include?(line) }
    expect(states).to eq(%w[q q Q Q q f Q])
  end

  it "links nested outlines at any depth" do
    document = Okab::Document.new
    pages = Array.new(2) { document.page(width: 10, height: 10) }
    [0, 1, 2, 1, 0].each_with_index { |level, index| document.outline("n#{index}", page: pages[index % 2], level: level) }
    pdf = document.render
    root = pdf[/\/Outlines (\d+) 0 R/, 1].to_i
    object = ->(reference) { pdf[/^#{reference} 0 obj\n(.*?)\nendobj/m, 1] }
    expect(object.call(root)).to eq("<< /Type /Outlines /First #{root + 1} 0 R /Last #{root + 5} 0 R /Count 5 >>")
    expect(object.call(root + 1)).to include("/Next #{root + 5} 0 R /First #{root + 2} 0 R /Last #{root + 4} 0 R /Count 3")
    expect(object.call(root + 4)).to include("/Parent #{root + 1} 0 R", "/Prev #{root + 2} 0 R")

    deep = Okab::Document.new
    page = deep.page(width: 10, height: 10)
    20_000.times { |level| deep.outline("deep", page: page, level: level) }
    expect(deep.render).to include("/Count 20000".b)
  end

  it "deflates fonts always and page content on request" do
    render = lambda do |**options|
      document = Okab::Document.new(**options)
      font = Okab::Font.load(File.expand_path("fixtures/SourceSans3-Regular.otf", __dir__))
      document.page(width: 200, height: 100) { |page| 40.times { |y| page.text("Compressible", x: 10, y: y, font: font, size: 12) } }
      document.render
    end
    plain, compressed = render.call, render.call(compress: true)
    expect(plain).to include(" Tj ET".b)
    expect(plain).not_to include("begincmap".b)
    expect(compressed).not_to include(" Tj ET".b)
    expect(compressed.bytesize).to be < plain.bytesize - 3_000
    streams = compressed.scan(/\/Filter \/FlateDecode[^\n]*\nstream\n(.*?)\nendstream/mn).map { |data,| Zlib::Inflate.inflate(data) }
    expect(streams).to include(a_string_including(" Tj ET"), a_string_including("begincmap"))
  end

  it "embeds an image once when the same bytes are placed repeatedly" do
    png = png_image(1, 1, 2, [0, 20, 30, 40].pack("C*"))
    document = Okab::Document.new
    3.times { document.page(width: 10, height: 10) { |page| page.image(png.dup, x: 0, y: 0, width: 5, height: 5) } }
    expect(document.render.scan("/Subtype /Image".b).length).to eq(1)
  end

  it "decodes PNG color and alpha data and rejects corrupt chunks" do
    png = png_image(1, 1, 6, [0, 255, 10, 20, 128].pack("C*"))
    image = Okab::Image.decode(png)
    expect([image.width, image.height, image.color_space]).to eq([1, 1, :rgb])
    expect(image.data.bytes).to eq([255, 10, 20])
    expect(image.alpha.bytes).to eq([128])
    expect { Okab::Image.decode(png.sub("IHDR", "IXXX")) }.to raise_error(Okab::InvalidDocument, /checksum/)
  end

  it "decodes every PNG bit depth and scales samples to 8 bits" do
    decode = ->(*arguments, **options) { Okab::Image.decode(png_image(*arguments, **options)).data.bytes.each_slice(3).map(&:first) }
    expect(decode.call(9, 1, 0, [0, 0b10100000, 0b10000000].pack("C*"), depth: 1)).to eq([255, 0, 255, 0, 0, 0, 0, 0, 255])
    expect(decode.call(4, 1, 0, [0, 0b00011011].pack("C*"), depth: 2)).to eq([0, 85, 170, 255])
    expect(decode.call(2, 1, 0, [0, 0x0f].pack("C*"), depth: 4)).to eq([0, 255])
    expect(decode.call(3, 1, 0, [0, 0, 0x8000, 0xffff].pack("Cn*"), depth: 16)).to eq([0, 128, 255])

    image = Okab::Image.decode(png_image(3, 1, 3, [0, 0b00011000].pack("C*"), depth: 2,
      palette: [1, 2, 3, 4, 5, 6, 7, 8, 9].pack("C*"), transparency: [0, 128].pack("C*")))
    expect(image.data.bytes).to eq([1, 2, 3, 4, 5, 6, 7, 8, 9])
    expect(image.alpha.bytes).to eq([0, 128, 255])
    expect { Okab::Image.decode(png_image(1, 1, 2, "\0\0".b, depth: 4)) }.to raise_error(Okab::InvalidDocument, /unsupported/)
  end

  it "decodes interlaced PNGs with every filter" do
    # The 5x3 image counts from 0 to 14. Adam7 leaves its third pass empty.
    rows = [[0, 0], [1, 4], [2, 2], [3, 10, 7, 8], [4, 1, 2], [2, 10, 10], [1, 5, 1, 1, 1, 1]]
    image = Okab::Image.decode(png_image(5, 3, 0, rows.flatten.pack("C*"), interlace: 1))
    expect(image.data.bytes.each_slice(3).map(&:first)).to eq((0..14).to_a)
  end

  it "decodes images read as text instead of binary" do
    png = png_image(1, 1, 2, [0, 200, 30, 40].pack("C*"))
    expect(Okab::Image.decode(png.dup.force_encoding("UTF-8")).data.bytes).to eq([200, 30, 40])
  end

  it "places decoded PNGs in the page resource dictionary" do
    document = Okab::Document.new
    document.page(width: 100, height: 100) do |page|
      page.image(png_image(1, 1, 6, [0, 20, 30, 40, 128].pack("C*")), x: 0, y: 0, width: 50, height: 50)
    end
    pdf = document.render
    expect(pdf).to include("/XObject << /Im1".b)
    expect(pdf).to include("/SMask".b)
    expect(pdf).to include("/Filter /FlateDecode".b)
  end

  it "reads JPEG dimensions and preserves DCT data for direct embedding" do
    jpeg = File.binread(File.expand_path("fixtures/tiny.jpg", __dir__))
    image = Okab::Image.decode(jpeg)
    expect([image.width, image.height, image.filter]).to eq([1, 1, :dct])
    expect(image.data).to eq(jpeg)
    expect { Okab::Image.decode(jpeg.byteslice(0, jpeg.bytesize - 2)) }.to raise_error(Okab::InvalidDocument, /incomplete/)

    document = Okab::Document.new
    document.page(width: 100, height: 100) { |page| page.image(image, x: 0, y: 0, width: 20, height: 10) }
    pdf = document.render
    expect(pdf).to include("/Filter /DCTDecode".b)
    expect(pdf).to include(jpeg)
  end

  it "embeds CMYK JPEG data, inverted if a program left the Adobe marker" do
    frame = "\xff\xc0\x00\x14\x08\x00\x02\x00\x03\x04".b + "\x01\x11\x00\x02\x11\x00\x03\x11\x00\x04\x11\x00".b
    adobe = "\xff\xee\x00\x0eAdobe\x00\x64\x00\x00\x00\x00\x00".b
    {"".b => false, adobe => true}.each do |marker, inverted|
      image = Okab::Image.decode("\xff\xd8".b + marker + frame + "\xff\xda\x00\x02\x00\xff\xd9".b)
      expect([image.width, image.height, image.color_space, image.inverted]).to eq([3, 2, :cmyk, inverted])
      document = Okab::Document.new
      document.page(width: 10, height: 10) { |page| page.image(image, x: 0, y: 0, width: 3, height: 2) }
      expect(document.render).to include("/ColorSpace /DeviceCMYK#{" /Decode [1 0 1 0 1 0 1 0]" if inverted} /BitsPerComponent 8".b)
    end
    expect { Okab::Image.new(width: 1, height: 1, color_space: :cmyk, data: "\0" * 4) }.to raise_error(Okab::InvalidDocument, /color space/)
  end

  it "places a JPEG upright and reports its displayed size for every Exif orientation" do
    jpeg = File.binread(File.expand_path("fixtures/tiny.jpg", __dir__))
    # Declares two stored columns and one row, which is all the PDF dictionaries depend on.
    jpeg = jpeg.sub(/(\xff\xc0...)(..)(..)/mn) { "#{$1}\x00\x01\x00\x02".b }
    # Where the stored top-left and top-right corners belong in the displayed unit square.
    corners = {1 => [[0, 1], [1, 1]], 2 => [[1, 1], [0, 1]], 3 => [[1, 0], [0, 0]], 4 => [[0, 0], [1, 0]],
      5 => [[0, 1], [0, 0]], 6 => [[1, 1], [1, 0]], 7 => [[1, 0], [1, 1]], 8 => [[0, 0], [0, 1]]}
    corners.each do |orientation, expected|
      [["n", "N", "MM\0*"], ["v", "V", "II*\0"]].each do |short, long, header|
        tiff = header.b + [8].pack(long) + [1, 0x0112, 3].pack("#{short}*") + [1].pack(long) + [orientation, 0].pack("#{short}*")
        segment = "Exif\0\0".b + tiff
        tagged = jpeg.byteslice(0, 2) + "\xff\xe1".b + [segment.bytesize + 2].pack("n") + segment + jpeg.byteslice(2..)
        image = Okab::Image.decode(tagged)
        expect([image.orientation, image.width, image.height]).to eq([orientation, *(orientation > 4 ? [1, 2] : [2, 1])])

        document = Okab::Document.new
        page = document.page(width: 100, height: 100) { |target| target.image(image, x: 0, y: 0, width: 1, height: 1) }
        matrix = page.content(fonts: {})[/(\S+ \S+ \S+ \S+ \S+ \S+) cm\n\/Im1/, 1].split.map(&:to_f)
        placed = [[0, 1], [1, 1]].map { |x, y| [matrix[0] * x + matrix[2] * y + matrix[4], matrix[1] * x + matrix[3] * y + matrix[5]] }
        expect(placed).to eq(expected)
        expect(document.render).to include("/Width 2 /Height 1".b)
      end
    end
  end

  it "ignores damaged Exif data" do
    jpeg = File.binread(File.expand_path("fixtures/tiny.jpg", __dir__))
    ["", "MM\0*", "MM\0*\xff\xff\xff\xff", "MM\0*\0\0\0\x08\xff\xff\x01\x12", "XX\0*\0\0\0\x08"].each do |tiff|
      segment = "Exif\0\0".b + tiff.b
      tagged = jpeg.byteslice(0, 2) + "\xff\xe1".b + [segment.bytesize + 2].pack("n") + segment + jpeg.byteslice(2..)
      expect(Okab::Image.decode(tagged).orientation).to eq(1)
    end
  end

  it "paints gradients as PDF shadings in the coordinates of their path" do
    stops = [[0.25, [1, 0, 0]], [0.5, [0, 1, 0]], [0.5, [0, 0, 1]], [1, [1, 1, 1]]]
    linear = Okab::Gradient.linear(from: [0, 0], to: [10, 0], stops: stops)
    document = Okab::Document.new
    page = document.page(width: 100, height: 100) do |target|
      target.rect(0, 0, 10, 10).fill(linear)
      target.transform(2, 0, 0, 2, 5, 0) { target.transform(1, 0, 0, 1, 3, 4) { target.rect(0, 0, 10, 10).stroke(linear) } }
      target.rect(0, 0, 10, 10).fill(linear)
      target.ellipse(0, 0, 9, 9).fill(Okab::Gradient.radial(center: [4, 5], radius: 6, stops: stops))
    end
    expect(page.content(fonts: {}).scan(/\/P\d (?:scn|SCN)/)).to eq(["/P1 scn", "/P2 SCN", "/P1 scn", "/P3 scn"])
    pdf = document.render
    expect(pdf).to include("/Matrix [2.0 0.0 0.0 2.0 11.0 8.0]".b, "/Coords [0.0 0.0 10.0 0.0]".b,
      "/Coords [4.0 5.0 0.0 4.0 5.0 6.0]".b, "/Bounds [0.25 0.5]".b)

    expect { Okab::Gradient.linear(from: [0, 0], to: [0, 0], stops: stops) }.to raise_error(ArgumentError, /differ/)
    expect { Okab::Gradient.radial(center: [0, 0], radius: 0, stops: stops) }.to raise_error(ArgumentError, /radius/)
    expect { Okab::Gradient.linear(from: [0, Float::NAN], to: [1, 0], stops: stops) }.to raise_error(ArgumentError, /points/)
    [[], stops.take(1), stops.reverse, [[0, [0, 0, 0]], [2, [0, 0, 0]]], [[0, [0, 0]], [1, [0, 0, 0]]]].each do |invalid|
      expect { Okab::Gradient.linear(from: [0, 0], to: [1, 0], stops: invalid) }.to raise_error(ArgumentError, /stops/)
    end
  end

  it "rejects invalid text and page geometry" do
    expect { Okab::Document.new.page(width: Float::INFINITY, height: 10) }.to raise_error(ArgumentError, /dimensions/)
    page = Okab::Document.new.page(width: 100, height: 100)
    skip "Set OKAB_TEST_FONT to run font validation" unless ENV["OKAB_TEST_FONT"]
    font = Okab::Font.load(ENV.fetch("OKAB_TEST_FONT"))
    expect { page.text("invalid", x: 0, y: 0, font: font, size: 12) }.not_to raise_error
    expect { page.text("\xFF".b, x: 0, y: 0, font: font, size: 12) }.to raise_error(ArgumentError, /UTF-8/)
  end

  it "embeds a TrueType font and preserves Japanese text extraction" do
    skip "Set OKAB_TEST_FONT and install pdftotext to run PDF integration validation" unless
      ENV["OKAB_TEST_FONT"] && system("pdftotext", "-v", out: File::NULL, err: File::NULL)

    font = Okab::Font.load(ENV.fetch("OKAB_TEST_FONT"))
    document = Okab::Document.new
    document.page(width: 200, height: 100) do |page|
      page.text("四半期報告", x: 10, y: 60, font: font, size: 14)
    end
    Tempfile.create(["okab", ".pdf"]) do |file|
      file.binmode
      file.write(document.render)
      file.flush
      extracted = IO.popen(["pdftotext", file.path, "-"], &:read)
      expect(extracted).to include("四半期報告")
      if system("pdffonts", "-v", out: File::NULL, err: File::NULL)
        fonts = IO.popen(["pdffonts", file.path], &:read)
        expect(fonts.lines.last).to match(/\byes\s+yes\s+yes\b/)
      end
      if system("qpdf", "--version", out: File::NULL, err: File::NULL)
        expect(system("qpdf", "--check", file.path, out: File::NULL, err: File::NULL)).to be(true)
      end
    end
  end

  it "embeds a compact CID-keyed CFF1 subset with a ToUnicode map" do
    font_path = File.expand_path("fixtures/SourceSans3-Regular.otf", __dir__)
    font = Okab::Font.load(font_path)
    document = Okab::Document.new
    document.page(width: 240, height: 100) do |page|
      page.text("CFF subset", x: 10, y: 60, font: font, size: 14)
    end
    pdf = document.render

    expect(pdf).to include("/FontFile3".b, "/Subtype /CIDFontType0C".b,
      "/Subtype /CIDFontType0 /BaseFont".b, "/ToUnicode".b)
    expect(pdf).not_to include("/CIDToGIDMap".b)
    expect(pdf.bytesize).to be < File.size(font_path)
    if system("qpdf", "--version", out: File::NULL, err: File::NULL)
      Tempfile.create(["okab-cff", ".pdf"]) do |file|
        file.binmode
        file.write(pdf)
        file.flush
        expect(system("qpdf", "--check", file.path, out: File::NULL, err: File::NULL)).to be(true)
      end
    end
  end

  it "extracts text from an embedded CFF1 font" do
    skip "pdftotext is not installed" unless system("pdftotext", "-v", out: File::NULL, err: File::NULL)

    font = Okab::Font.load(File.expand_path("fixtures/SourceSans3-Regular.otf", __dir__))
    document = Okab::Document.new
    document.page(width: 240, height: 100) do |page|
      page.text("CFF text extraction", x: 10, y: 60, font: font, size: 14)
    end
    Tempfile.create(["okab-cff-text", ".pdf"]) do |file|
      file.binmode
      file.write(document.render)
      file.flush
      expect(IO.popen(["pdftotext", file.path, "-"], &:read)).to include("CFF text extraction")
      if system("pdffonts", "-v", out: File::NULL, err: File::NULL)
        fonts = IO.popen(["pdffonts", file.path], &:read)
        expect(fonts).to include("CID Type 0C")
        expect(fonts.lines.last).to match(/\byes\s+yes\s+yes\b/)
      end
    end
  end

  it "keeps a Japanese glyph subset below one tenth of the source font" do
    skip "Set OKAB_TEST_FONT to measure font subsetting" unless ENV["OKAB_TEST_FONT"]

    font = Alhena::Font.open(ENV.fetch("OKAB_TEST_FONT"))
    glyphs = font.glyph_ids("四半期報告")
    subset = Alhena::Subset.build(font, glyphs)

    expect(subset.bytesize * 10).to be < font.data.bytesize
  end

  def png_image(width, height, color_type, scanlines, depth: 8, interlace: 0, palette: nil, transparency: nil)
    chunk = lambda do |type, data|
      [data.bytesize].pack("N") + type + data + [Zlib.crc32(type + data)].pack("N")
    end
    header = [width, height, depth, color_type, 0, 0, interlace].pack("NNC5")
    "\x89PNG\r\n\x1a\n".b + chunk.call("IHDR", header) +
      (palette ? chunk.call("PLTE", palette) : "".b) + (transparency ? chunk.call("tRNS", transparency) : "".b) +
      chunk.call("IDAT", Zlib::Deflate.deflate(scanlines)) + chunk.call("IEND", "".b)
  end
end
