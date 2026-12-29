# frozen_string_literal: true

require "tmpdir"

RSpec.describe Okab::Page do
  let(:document) { Okab::Document.new }
  let(:page) { document.page(width: 100, height: 100) }
  let(:font) { Okab::Font.load(File.expand_path("fixtures/SourceSans3-Regular.otf", __dir__)) }
  let(:not_finite) { [nil, "1", Complex(1, 1), Float::NAN, Float::INFINITY, 10**400] }
  let(:black) { [0, 0, 0] }

  def refuse(message, *calls)
    calls.flatten.each_with_index { |call, index| expect { call.call }.to raise_error(ArgumentError, message), "#{message.inspect} #{index}" }
  end

  # The objects of a PDF by number, and streams inflated.
  def objects(pdf)
    pdf.scan(/^(\d+) 0 obj\n(.*?)\nendobj\n/mn).to_h do |number, object|
      object = object.sub(/(\/Filter \/FlateDecode.*?>>\nstream\n)(.*)(\nendstream)\z/mn) { $1 + Zlib::Inflate.inflate($2) + $3 }
      [number.to_i, object]
    end
  end

  def drawn(document, index = 0)
    all = objects(document.render)
    content = all.values.grep(%r{/Type /Page })[index][%r{/Contents (\d+)}, 1]
    all[content.to_i][/stream\n(.*)\nendstream/mn, 1]
  end

  it "refuses values that a PDF cannot express" do
    path = Okab::Path.new.rect(0, 0, 1, 1)
    invalid_colors = [nil, 1, [], [0, 0], [0, 0, 0, 0], ["0", 0, 0], [nil, 0, 0], [Complex(1, 1), 0, 0], [Float::NAN, 0, 0], [-0.1, 0, 0], [0, 1.1, 0], [0, 0, 10**400]]
    text = {x: 0, y: 0, font: font, size: 10}
    block = text.merge(width: 50, line_height: 12)
    not_text = [nil, 1, :a, "\xFF", "a".encode("UTF-16LE"), "a".b]
    stroke = ->(**options) { -> { page.stroke(black, **options) } }
    {
      /coordinates must be finite|PDF numbers must be finite/ => not_finite.flat_map { |value| [-> { page.move_to(value, 0) }, -> { page.rect(0, 0, 0, value) }] },
      /ellipse bounds must be finite/ => not_finite.map { |value| -> { page.ellipse(0, 0, value, 1) } },
      /transform must be finite/ => not_finite.map { |value| -> { page.transform(1, 0, 0, 1, value, 0) {} } },
      /color must contain three/ => invalid_colors.flat_map { |color| [-> { page.fill(color) }, -> { page.stroke(color) }, -> { page.text("a", **text, color: color) }] },
      /opacity must be finite and between/ => [*not_finite, -0.1, 1.1].map { |value| -> { page.opacity(value) {} } },
      /fill rule must be/ => [-> { page.fill(black, rule: :other) }],
      /line cap must be/ => [stroke.call(cap: :other)],
      /line join must be/ => [stroke.call(join: :other)],
      /line width must be finite/ => not_finite.map { |value| stroke.call(width: value) },
      /line width must be positive/ => [stroke.call(width: 0), -> { page.fill_and_stroke(black, width: -1) }],
      /miter limit must be positive/ => [stroke.call(miter: 0)],
      /dash must contain positive lengths/ => [1, [], "1", [0], [-1], ["1"], [nil], [2, Float::NAN], [Float::INFINITY]].map { |dash| stroke.call(dash: dash) },
      /path must not be empty/ => [nil, [], "0 0 m", Okab::Path.new].map { |value| -> { page.path(value) } },
      /clip requires a block/ => [-> { page.clip }, -> { page.with_clip(path) }],
      /clip path must not be empty/ => [-> { page.clip {} }, *[nil, "0 0 m", Okab::Path.new].map { |value| -> { page.with_clip(value) {} } }],
      /clip rule must be/ => [-> { page.with_clip(path, rule: :other) {} }],
      /transform requires a block/ => [-> { page.transform(1, 0, 0, 1, 0, 0) }],
      /opacity requires a block/ => [-> { page.opacity(0.5) }],
      /text must be valid UTF-8/ => not_text.flat_map { |value| [-> { page.text(value, **text) }, -> { page.text_block(value, **block) }] },
      /x must be finite/ => not_finite.flat_map { |value| [-> { page.text("a", **text, x: value) }, -> { page.text_block("", **block, x: value) }] },
      /y must be finite/ => not_finite.map { |value| -> { page.text_block("", **block, y: value) } },
      /font size must be finite/ => not_finite.flat_map { |value| [-> { page.text("a", **text, size: value) }, -> { page.glyph(1, **text, size: value, unicode: "a") }, -> { page.text_block("", **block, size: value) }] },
      /font size must be positive/ => [-> { page.text("a", **text, size: 0) }, -> { page.glyph(1, **text, size: 0, unicode: "a") }],
      /tracking must be finite/ => not_finite.flat_map { |value| [-> { page.text("a", **text, tracking: value) }, -> { page.text_block("", **block, tracking: value) }] },
      /bold and italic must be/ => [-> { page.text("a", **text, bold: 1) }, -> { page.text("a", **text, italic: nil) }],
      /width must be finite/ => not_finite.map { |value| -> { page.text_block("", **block, width: value) } },
      /line height must be finite/ => not_finite.map { |value| -> { page.text_block("", **block, line_height: value) } },
      /text block dimensions must be positive/ => %i[width size line_height].map { |name| -> { page.text_block("", **block, name => 0) } },
      /align must be/ => [-> { page.text_block("", **block, align: :other) }],
      /font must be an Okab::Font/ => [-> { page.text("a", **text, font: "Abel") }, -> { page.text_block("", **block, font: nil) },
        -> { page.text("a", **text, font: Okab::Document.new.embed_font(font)) }],
      /expected an Alhena::Font/ => [-> { Okab::Font.new("Abel") }],
      /image data must be a String/ => [-> { page.image(1, x: 0, y: 0, width: 1, height: 1) }],
      /expected an Okab::Image/ => [-> { document.register_image("x") }],
      /provide either uri or page/ => [-> { page.link([0, 0, 1, 1]) }],
      /link URI must use/ => ["https:", "https:/path", "ftp://example.com", "ldap://example.com", "mailto:?subject=a", "example.com", "file:///etc"].map { |uri| -> { page.link([0, 0, 1, 1], uri: uri) } },
      /invalid link URI/ => ["https://exa mple.com", "mailto:", "mailto:name"].map { |uri| -> { page.link([0, 0, 1, 1], uri: uri) } },
      /destination page belongs to another/ => [1, Okab::Document.new.page(width: 1, height: 1)].map { |value| -> { page.link([0, 0, 1, 1], page: value) } },
      /bounds must be \[x, y, width, height\]/ => [nil, 1, "0 0 1 1", [], [0, 0, 1], [0, 0, 1, 1, 1], Struct.new(:x, :y, :width).new(0, 0, 1)].map { |bounds| -> { page.link(bounds, page: page) } },
      /bounds must be finite/ => not_finite.map { |value| -> { page.link([0, value, 1, 1], page: page) } },
      /bounds dimensions must be positive/ => [[0, 0, 0, 1], [0, 0, 1, 0], [0, 0, -1, 1]].map { |bounds| -> { page.link(bounds, page: page) } },
      /outline page belongs to another/ => [-> { document.outline("x", page: Okab::Document.new.page(width: 1, height: 1)) }],
      /outline level must be/ => [-1, 1.0, "0", nil].map { |level| -> { document.outline("x", page: page, level: level) } },
      /outline top must be/ => ["1", Complex(1, 1), Float::NAN, Float::INFINITY].map { |top| -> { document.outline("x", page: page, top: top) } },
      /page dimensions must be finite and positive/ => [0, -1, Float::NAN, Float::INFINITY].flat_map { |size| [-> { document.page(width: size, height: 1) }, -> { document.page(width: 1, height: size) }] }
    }.each { |message, calls| refuse(message, calls) }
    expect(page.operations).to be_empty
    expect(page.annotations).to be_empty
    expect(document.render).not_to include("/Outlines")
  end

  it "returns the page from every drawing call, and the document from outline" do
    path = Okab::Path.new.move_to(0, 0).line_to(1, 1).curve_to(1, 2, 3, 4, 5, 6).close
    image = Okab::Image.new(width: 1, height: 1, color_space: :rgb, data: "abc")
    page.move_to(0, 0).line_to(1, 1).curve_to(1, 2, 3, 4, 5, 6).close.fill(black).rect(0, 0, 1, 1).stroke(black).ellipse(0, 0, 1, 1).fill_and_stroke(black)
      .path(path).fill(black).with_clip(path) {}.transform(1, 0, 0, 1, 0, 0) {}.opacity(0) {}.opacity(1) {}
      .text("a", x: 0, y: 0, font: font, size: 1).glyph(1, x: 0, y: 0, font: font, size: 1, unicode: "a")
      .text_block("a", x: 0, y: 0, width: 9, font: font, size: 1, line_height: 1).image(image, x: 0, y: 0, width: 1, height: 1)
      .link([0, 0, 1, 1], page: page).clip { |clip| clip.rect(0, 0, 1, 1) }.move_to(7, 7)
    expect(document.outline("a", page: page).outline("b", page: page)).to equal(document)
    content = drawn(document)
    expect(content).to start_with("0.0 0.0 m\n1.0 1.0 l\n1.0 2.0 3.0 4.0 5.0 6.0 c\nh\n0.0 0.0 0.0 rg\nf\n0.0 0.0 1.0 1.0 re\n")
    expect(content.scan(/^1.0 2.0 3.0 4.0 5.0 6.0 c\nh$/).length).to eq(3)
    expect(content).to end_with("7.0 7.0 m\nQ\n")
  end

  it "draws an ellipse through its box" do
    page.ellipse(10, 20, 60, 30)
    x, y = 0, 0
    points = page.content(fonts: {}).lines(chomp: true).flat_map do |line|
      *values, operator = line.split
      values = values.map(&:to_f)
      next [] if operator == "h"
      next [(x, y = values)] if operator == "m"

      (1..8).map do |step|
        t = step / 8.0
        [[x, *values.values_at(0, 2, 4)], [y, *values.values_at(1, 3, 5)]].map { |a, b, c, d| a * (1 - t)**3 + 3 * b * t * (1 - t)**2 + 3 * c * t**2 * (1 - t) + d * t**3 }
      end.tap { x, y = values.last(2) }
    end
    expect(points.values_at(0, 8, 16, 24, 32)).to eq([[70.0, 35.0], [40.0, 50.0], [10.0, 35.0], [40.0, 20.0], [70.0, 35.0]])
    expect(points.map { |left, top| Math.hypot((left - 40) / 30, (top - 35) / 15) }).to all(be_within(0.0005).of(1))
    angles = points.map { |left, top| Math.atan2((top - 35) / 15, (left - 40) / 30) % (2 * Math::PI) }
    expect(angles[1..-2]).to eq(angles[1..-2].sort)
    expect(page.content(fonts: {})).to end_with("c\nh\n")
  end

  it "writes the style of lines and fills" do
    style = ->(**options) { document.page(width: 1, height: 1) { |target| target.stroke([1, 0, 0.5], **options) }.content(fonts: {}) }
    expect(style.call).to eq("1.0 0.0 0.5 RG\n1.0 w\n0 J\n0 j\n10.0 M\n[] 0 d\nS\n")
    expect(style.call(width: 2, cap: :round, join: :round, miter: 3, dash: [4, 1.5])).to eq("1.0 0.0 0.5 RG\n2.0 w\n1 J\n1 j\n3.0 M\n[4.0 1.5] 0 d\nS\n")
    expect(style.call(width: 1e-5, cap: :square, join: :bevel, miter: 1e16)).to eq("1.0 0.0 0.5 RG\n0.00001 w\n2 J\n2 j\n10000000000000000.0 M\n[] 0 d\nS\n")
    page.fill([0, 1, 0]).fill([0, 1, 0], rule: :evenodd).fill_and_stroke([0, 0, 1], width: 1e-5)
    expect(page.content(fonts: {})).to eq("0.0 1.0 0.0 rg\nf\n0.0 1.0 0.0 rg\nf*\n0.0 0.0 1.0 rg\n0.0 0.0 1.0 RG\n0.00001 w\nB\n")
  end

  it "closes the state of a block, and forgets what a failed block drew" do
    box = ->(path) { path.rect(0, 0, 1, 1) }
    page.clip(&box)
    page.transform(1, 0, 0, 1, 2, 3) { page.clip(&box) }
    before = page.content(fonts: {})
    gradient = Okab::Gradient.linear(from: [0, 0], to: [1, 0], stops: [[0, black], [1, black]])
    expect do
      page.transform(2, 0, 0, 2, 0, 0) { page.with_clip(Okab::Path.new.rect(0, 0, 5, 5), rule: :evenodd) { page.clip(&box) and raise "stop" } }
    end.to raise_error("stop")
    expect(page.content(fonts: {})).to eq(before)
    expect(before).to eq("q\n0.0 0.0 1.0 1.0 re\nW n\nq\n1.0 0.0 0.0 1.0 2.0 3.0 cm\nq\n0.0 0.0 1.0 1.0 re\nW n\nQ\nQ\nQ\n")
    page.with_clip(Okab::Path.new.rect(0, 0, 5, 5), rule: :evenodd) { page.rect(0, 0, 1, 1).fill(gradient) }
    page.transform(2, 1, 3, 4, 5, 6) { page.transform(2, 3, 4, 5, 6, 7) { page.rect(0, 0, 1, 1).fill(gradient) } }
    expect(page.content(fonts: {})).to include("q\n0.0 0.0 5.0 5.0 re\nW* n\n0.0")
    matrices = document.render.scan(%r{/Matrix \[(.*?)\]}).map { |matrix,| matrix.split.map(&:to_f) }
    expect(matrices).to eq([[1, 0, 0, 1, 0, 0], [13, 14, 23, 24, 38, 40]])
  end

  it "writes links, metadata, and outlines" do
    document = Okab::Document.new(title: "a(b)\\c\n\x7f", author: "日本😀", creator: "")
    page = document.page(width: 100, height: 50)
    document.page(width: 10, height: 10)
    bounds = Struct.new(:x, :y, :width, :height).new(1, 2, 30, 4.5)
    page.link(bounds, uri: "http://example.com/a(b)").link([5, 6, 7, 8], uri: "mailto:a@example.com")
    document.outline("é", page: page)
    all = objects(document.render)
    info = all.values.find { |object| object.include?("/Creator") }
    expect(info).to eq("<< /Title (a\\(b\\)\\\\c\\012\\177) /Author <feff65e5672cd83dde00> /Creator () >>")
    links = all.select { |_, object| object.include?("/Subtype /Link") }
    expect(links.values.map { |object| object[%r{/Rect \[(.*?)\]}, 1] }).to eq(["1.0 2.0 31.0 6.5", "5.0 6.0 12.0 14.0"])
    expect(links.values.map { |object| object[%r{/URI /URI (.*?) >>}, 1] }).to eq(["(http://example.com/a\\(b\\))", "(mailto:a@example.com)"])
    pages = all.values.grep(%r{/Type /Page })
    expect(pages.map { |object| object[%r{/Annots \[(.*?)\]}, 1] }).to eq([links.keys.map { |number| "#{number} 0 R" }.join(" "), nil])
    expect(all.values.grep(%r{/Title <feff00e9> })).not_to be_empty
    expect { Okab::Document.new(title: "\xFF").tap { |other| other.page(width: 1, height: 1) }.render }.to raise_error(ArgumentError, /PDF text/)
    expect(objects(Okab::Document.new.tap { |other| other.page(width: 1, height: 1) }.render).values).to include("<< /Title () /Author () /Creator (Okab) >>")

    Dir.mktmpdir do |directory|
      path = File.join(directory, "out.pdf")
      expect(document.write(path)).to eq(path)
      expect(File.binread(path)).to eq(document.render)
    end
  end

  it "keeps two fonts and two images apart" do
    fonts = [font, Alhena::Font.open(File.expand_path("fixtures/Abel-Regular.ttf", __dir__))]
    fonts.each_with_index { |value, index| page.text("A", x: 0, y: index, font: value, size: 10) }
    page.text_block("A", x: 0, y: 2, width: 90, font: fonts.last, size: 10, line_height: 1)
    2.times do |index|
      page.image(Okab::Image.new(width: 1, height: 1, color_space: index.zero? ? :gray : :rgb, data: "a" * (index * 2 + 1)), x: 0, y: 0, width: 1, height: 1)
    end
    content = drawn(document)
    expect(content.scan(%r{/F\d})).to eq(%w[/F1 /F2 /F2])
    expect(content.scan(%r{/Im\d})).to eq(%w[/Im1 /Im2])
    expect(content).to start_with("0.0 0.0 0.0 rg\nBT /F1 10.0 Tf 0.0 Tc 0 Tr 0.0 0.0 Td <0001> Tj ET\n")
    all = objects(document.render)
    resources = all.values.grep(%r{/Type /Page }).first
    names = resources[%r{/Font << (.*?) >>}, 1].scan(/\/(F\d) (\d+)/).to_h { |name, number| [name, all[number.to_i][/\+(\w+)/, 1]] }
    expect(names).to eq("F1" => "SourceSans3", "F2" => "Abel")
  end

  it "places the lines of a text block" do
    measure = ->(text) { font.measure(text, size: 10) }
    placed = lambda do |align, **options|
      document.page(width: 100, height: 100).text_block("aa bb\ncc\n\nd", x: 5, y: 80, width: 50, font: font, size: 10, line_height: 12, align: align, **options)
        .operations.map { |_, x, y, *, tracking, _, _, _| [x.round(6), y, tracking] }
    end
    lines = ["aa bb", "cc", "", "d"]
    [0, 2].each do |tracking|
      widths = lines.map { |line| measure.call(line) + tracking * [line.length - 1, 0].max }
      heights = [80, 68, 56, 44]
      {left: ->(_) { 5 }, center: ->(width) { 5 + (50 - width) / 2 }, right: ->(width) { 55 - width }, justify: ->(_) { 5 }}.each do |align, start|
        expect(placed.call(align, tracking: tracking)).to eq(widths.zip(heights).map { |width, y| [start.call(width).round(6), y, tracking] }), align.to_s
      end
    end
    page.text_block("a b", x: 0, y: 0, width: measure.call("a") + 1, font: font, size: 10, line_height: 12, align: :justify)
    expect(page.operations.map { |operation| operation[7] }).to eq([0, 0])
  end
end
