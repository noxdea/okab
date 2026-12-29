# frozen_string_literal: true

require "spec_helper"
require "open3"
require "tempfile"
require "tmpdir"

ZANIAH_VECTOR_AVAILABLE = begin
  require "okab/zaniah_vector"
  require "zaniah/svg"
  true
rescue LoadError
  false
end
raise LoadError, "Zaniah vector integration must run in CI" if ENV["CI"] == "true" && !ZANIAH_VECTOR_AVAILABLE

RSpec.describe "Zaniah vector PDF bridge" do
  before { skip "install zaniah >= 0.9 to test the optional bridge" unless ZANIAH_VECTOR_AVAILABLE }

  let(:vector) { Zaniah::Vector }
  let(:font) { Alhena::Font.open(File.expand_path("fixtures/SourceSans3-Regular.otf", __dir__)) }

  def pdf_page(document)
    pdf = Okab::Document.new
    page = pdf.page(width: document.width, height: document.height)
    Okab::ZaniahVector.draw(page, document)
    [pdf, page]
  end

  it "rejects a page size mismatch before writing PDF operations" do
    document = vector::Document.new(60, 40, [])
    page = Okab::Document.new.page(width: 61, height: 40)
    expect { Okab::ZaniahVector.draw(page, document) }.to raise_error(ArgumentError, /dimensions/)
    expect(page.operations).to be_empty
  end

  it "keeps solid quads, outlines, clip/opacity, glyph IDs, and images as PDF operations" do
    recorder = vector::Recorder.new(width: 80, height: 60)
    scene = Zaniah::Scene.new
    scene.vector_sink = recorder
    scene.quad(0, 0, 80, 60, color: "#fff")
    scene.clip(Zaniah::Bounds.new(1, 2, 70, 50)) do
      scene.push_opacity(0.5) do
        scene.quad(4, 5, 20, 14, color: "#f00", radius: 3)
        scene.path("M30 8 Q35 3 40 8 L42 18 Z", fill: "#00f", stroke: "#0f0", width: 2)
      end
    end
    image = Zaniah::Image.from_bytes(Zaniah::PNG.encode(2, 2, "\x00\xff\x00\xff".b * 4))
    scene.image(50, 7, 12, 12, image: image, texture: image.texture)
    recorder.record(vector::GlyphRun.new(font: font, size: 14, glyphs: [[font.glyph_id("A".ord), 10, 40]],
      color: Zaniah::Color.parse("#000"), text: "A", clusters: [[0, 1]],
      transform: Zaniah::Transform.identity, clip: nil, opacity: 1.0, layer: 0, sequence: 50))

    pdf, page = pdf_page(recorder.document)
    expect(page.operations.count { |operation| operation.first == :image }).to eq(1)
    expect(page.operations.count { |operation| operation.first == :text }).to eq(1)
    content = page.content(fonts: pdf.instance_variable_get(:@fonts).values.to_h { |embedded| [embedded.object_id, "F1"] })
    expect(content).to include("W n", " gs", " rg", " c\n", " Tj ET", "/Im1 Do")
    expect(pdf.render).to start_with("%PDF-1.7")
    if system("which", "qpdf", out: File::NULL, err: File::NULL)
      Tempfile.create(["okab-vector-", ".pdf"]) do |file|
        file.binmode
        file.write(pdf.render)
        file.flush
        output, status = Open3.capture2e("qpdf", "--check", file.path)
        expect(status).to be_success, output
      end
    end
  end

  it "keeps the original Unicode searchable when rendering a shaped glyph run" do
    second_x = 8 + font.advance_width(font.glyph_id("A".ord)) * 20.0 / font.units_per_em
    command = vector::GlyphRun.new(font: font, size: 20,
      glyphs: [[font.glyph_id("A".ord), 8, 26], [font.glyph_id("B".ord), second_x, 26]],
      color: Zaniah::Color.parse("#000"), text: "AB", clusters: [[0, 1], [1, 2]],
      transform: Zaniah::Transform.identity, clip: nil, opacity: 1, layer: 0, sequence: 0)
    display_list = vector::Document.new(60, 40, [command])
    pdf, = pdf_page(display_list)
    Okab::ZaniahVector.draw(pdf.page(width: 60, height: 40), display_list)
    expect(pdf.instance_variable_get(:@fonts).length).to eq(1)
    next unless system("which", "pdftotext", out: File::NULL, err: File::NULL)

    Dir.mktmpdir("okab-vector") do |directory|
      input = File.join(directory, "document.pdf")
      output = File.join(directory, "document.txt")
      File.binwrite(input, pdf.render)
      message, status = Open3.capture2e("pdftotext", "-raw", input, output)
      expect(status).to be_success, message
      expect(File.read(output)).to include("AB")
    end
  end

  it "rasterizes only unsupported gradient and shadow commands locally" do
    recorder = vector::Recorder.new(width: 70, height: 50)
    scene = Zaniah::Scene.new
    scene.vector_sink = recorder
    scene.quad(1, 1, 10, 10, color: "#00f")
    gradient = Zaniah::Gradient.linear(stops: [[0, "#f00"], [0.5, "#0f00"], [1, "#00f"]])
    scene.quad(15, 3, 20, 12, color: gradient)
    scene.shadow(40, 5, 10, 10, blur: 3, color: "#0008")
    pdf, page = pdf_page(recorder.document)

    expect(page.operations.count { |operation| operation.first == :image }).to eq(2)
    expect(page.operations.map(&:first)).to include(:raw)
    expect(page.operations.count { |operation| operation.first == :image && operation[4] == 70 }).to eq(0)
    images = pdf.instance_variable_get(:@images).values.map(&:last)
    gradient_image = images.find { |image| image.width == 20 }
    expect(gradient_image.data.byteslice(0, 3)).not_to eq(gradient_image.data.byteslice((gradient_image.height - 1) * gradient_image.width * 3, 3))
    expect(images.any? { |image| image.alpha&.bytes&.any?(&:positive?) }).to be(true)
  end

  it "keeps linear and radial gradients as vector shadings that match the preview" do
    recorder = vector::Recorder.new(width: 120, height: 80)
    scene = Zaniah::Scene.new
    scene.vector_sink = recorder
    scene.quad(0, 0, 120, 80, color: "#fff")
    stops = [[0, "#f00"], [0.3, "#0f0"], [1, "#00f"]]
    scene.quad(5, 5, 50, 25, color: Zaniah::Gradient.linear(angle: 30, stops: stops), radius: 6)
    scene.quad(65, 5, 50, 25, color: Zaniah::Gradient.linear(stops: [[0.2, "#ff08"], [0.8, "#f0f8"]]))
    scene.quad(5, 40, 50, 30, color: Zaniah::Gradient.radial(center: [0.3, 0.4], radius: 0.6, stops: stops))
    scene.push_transform(Zaniah::Transform.translate(75, 40).compose(Zaniah::Transform.rotate(20))) do
      scene.quad(0, 0, 35, 20, color: Zaniah::Gradient.linear(angle: 0, stops: stops))
    end
    pdf, page = pdf_page(recorder.document)
    expect(page.operations.map(&:first)).not_to include(:image)
    skip "pdftoppm is unavailable" unless system("which", "pdftoppm", out: File::NULL, err: File::NULL)

    source = Zaniah::GPU::Software.new(120, 80).render(scene, clear: "#fff")
    Dir.mktmpdir("okab-vector-pdf-") do |directory|
      input = File.join(directory, "page.pdf")
      File.binwrite(input, pdf.render)
      output, status = Open3.capture2e("pdftoppm", "-singlefile", "-r", "72", "-png", input, File.join(directory, "page"))
      expect(status).to be_success, output
      *, actual = Zaniah::PNG.decode(File.binread(File.join(directory, "page.png")))
      errors = source.bytes.zip(actual.bytes).map { |left, right| (left - right).abs }
      expect(errors.sum.to_f / errors.length).to be < 2.5
    end
  end

  it "stays visually close for solid vector geometry and image placement" do
    skip "pdftoppm is unavailable" unless system("which", "pdftoppm", out: File::NULL, err: File::NULL)
    recorder = vector::Recorder.new(width: 64, height: 48)
    scene = Zaniah::Scene.new
    scene.vector_sink = recorder
    scene.quad(0, 0, 64, 48, color: "#fff")
    scene.push_opacity(0.5) { scene.quad(4, 5, 24, 18, color: "#f00") }
    scene.clip(Zaniah::Bounds.new(25, 16, 30, 28)) do
      scene.push_transform(Zaniah::Transform.translate(19, 9)) do
        scene.quad(10, 10, 32, 22, color: "#ff0")
      end
    end
    scene.push_transform(Zaniah::Transform.translate(42, 4).compose(Zaniah::Transform.rotate(20))) do
      scene.quad(0, 0, 12, 8, color: "#0ff")
    end
    scene.path("M35 7 L55 7 L45 30 Z", fill: "#00f")
    image = Zaniah::Image.from_bytes(Zaniah::PNG.encode(2, 2,
      "\xff\x00\x00\xff\x00\xff\x00\xff\x00\x00\xff\xff\xff\xff\x00\xff".b))
    scene.image(5, 30, 12, 12, image: image, texture: image.texture,
      source: Zaniah::Bounds.new(1, 0, 1, 1))
    source = Zaniah::GPU::Software.new(64, 48).render(scene, clear: "#fff")
    pdf, = pdf_page(recorder.document)

    Dir.mktmpdir("okab-vector-pdf-") do |directory|
      input = File.join(directory, "page.pdf")
      File.binwrite(input, pdf.render)
      output, status = Open3.capture2e("pdftoppm", "-f", "1", "-singlefile", "-r", "72", "-png",
        input, File.join(directory, "page"))
      expect(status).to be_success, output
      width, height, actual = Zaniah::PNG.decode(File.binread(File.join(directory, "page.png")))
      expect([width, height]).to eq([64, 48])
      errors = source.bytes.zip(actual.bytes).map { |left, right| (left - right).abs }
      expect(errors.sum.to_f / errors.length).to be < 5
    end
  end

  # Records what the block draws, and returns the PDF, its page, and the scene.
  def draw(width: 80, height: 60)
    scene = Zaniah::Scene.new
    scene.vector_sink = vector::Recorder.new(width: width, height: height)
    yield scene
    [*pdf_page(scene.vector_sink.document), scene]
  end

  def content(pdf, page) = page.content(fonts: Hash.new { |_, key| key }.merge(pdf.instance_variable_get(:@fonts).values.to_h { |font| [font.object_id, "F1"] }))

  # The subpaths of PDF operations as points from the top of the page, with eight points for every curve.
  def subpaths(operations, height)
    operations.lines(chomp: true).each_with_object([]) do |line, paths|
      *values, operator = line.split
      values = values.map(&:to_f) if %w[m l c].include?(operator)
      case operator
      when "m" then paths << [values]
      when "h" then paths << [paths.last.first]
      when "l" then paths.last << values
      when "c"
        from = paths.last.last
        (1..8).each do |step|
          t = step / 8.0
          paths.last << [0, 1].map { |axis| from[axis] * (1 - t)**3 + 3 * values[axis] * t * (1 - t)**2 + 3 * values[axis + 2] * t**2 * (1 - t) + values[axis + 4] * t**3 }
        end
      end
    end.reject(&:one?).map { |points| points.map { |x, y| [x, height - y] } }
  end

  # Checks that points go around a box with these corner radii: top left, top right, bottom right, bottom left.
  def expect_box(points, x, y, width, height, radii)
    corners = [[x, y, 1, 1], [x + width, y, -1, 1], [x + width, y + height, -1, -1], [x, y + height, 1, -1]].zip(radii)
    distances = points.map do |left, top|
      corner = corners.find { |(cx, cy, dx, dy), radius| (left - cx) * dx < radius && (top - cy) * dy < radius }
      next [left - x, x + width - left, top - y, y + height - top].min unless corner

      (cx, cy, dx, dy), radius = corner
      radius - Math.hypot(left - cx - dx * radius, top - cy - dy * radius)
    end
    expect(distances).to all(be_within(0.01).of(0)), points.inspect
    area = points.each_with_index.sum { |(left, top), index| points[index - 1][0] * top - left * points[index - 1][1] } / 2
    expect(area.abs).to be_within(0.006 * radii.sum { |radius| radius**2 } + 0.01).of(width * height - radii.sum { |radius| radius**2 * (1 - Math::PI / 4) })
  end

  # Draws the images of a page over nothing, and compares the result with what Zaniah shows.
  def expect_images_to_match(page, scene)
    width, height = page.width.to_i, page.height.to_i
    images = page.document.instance_variable_get(:@images).values.to_h
    actual = Array.new(width * height) { [0, 0, 0, 0] }
    page.operations.each do |kind, name, x, y, image_width, image_height|
      next unless kind == :image

      image = images.fetch(name)
      expect([image.width, image.height]).to eq([image_width, image_height])
      pixels = image.data.bytes.each_slice(3).zip(image.alpha&.bytes || [255] * (image.width * image.height))
      pixels.each_with_index do |(rgb, alpha), index|
        left, top = x + index % image.width, height - y - image.height + index / image.width
        actual[top * width + left] = [*rgb, alpha] if alpha.positive? && left.between?(0, width - 1) && top.between?(0, height - 1)
      end
    end
    expected = Zaniah::GPU::Software.new(width, height).render(scene, clear: "#0000").bytes.each_slice(4).map { |pixel| pixel.last.zero? ? [0, 0, 0, 0] : pixel }
    different = expected.zip(actual).each_with_index.reject { |(left, right), _| left == right }
    expect(different.first(3)).to be_empty
    expect(expected.count { |pixel| pixel.last.positive? }).to be > 50
  end

  it "accepts only a page and a vector document" do
    document = vector::Document.new(1, 1, [])
    [[nil, document], [Okab::Document.new.page(width: 1, height: 1), nil], [document, document]].each do |page, value|
      expect { Okab::ZaniahVector.draw(page, value) }.to raise_error(ArgumentError, /expected an Okab::Page/)
    end
    page = Okab::Document.new.page(width: 1, height: 1)
    expect(Okab::ZaniahVector.draw(page, document)).to equal(page)
    expect { Okab::ZaniahVector.draw(Okab::Document.new.page(width: 1, height: 2), document) }.to raise_error(ArgumentError, /dimensions/)
    unknown = Struct.new(:clip, :transform).new
    expect { Okab::ZaniahVector.draw(page, vector::Document.new(1, 1, [unknown])) }.to raise_error(ArgumentError, /unsupported vector command/)
  end

  it "rounds each corner of a box and of its border" do
    radii = [2, 4, 6, 8]
    pdf, page = draw { |scene| scene.quad(10, 5, 40, 30, color: "#f00", radius: radii, border_width: [1, 2, 3, 5], border_color: "#00f") }
    fill, border = content(pdf, page).split("rg\nf\n").first(2)
    expect(subpaths(fill, 60).length).to eq(1)
    expect_box(subpaths(fill, 60).first, 10, 5, 40, 30, radii)
    outer, inner = subpaths(border, 60)
    expect(outer).to eq(subpaths(fill, 60).first)
    # An inner corner is as much smaller as the wider of its two sides.
    expect_box(inner, 15, 6, 33, 26, [0, 2, 3, 3])
    expect(border).to end_with("h\n0.0 0.0 1.0 rg\nf*\n")
    {[1, 2, 3, 5] => [[5, 1, 33, 26], [4, 7, 6, 4]], [5, 3, 2, 1] => [[1, 5, 36, 23], [4, 4, 6, 7]]}.each do |widths, (box, inner_radii)|
      pdf, page = draw { |scene| scene.quad(0, 0, 40, 30, color: "#0000", radius: 9, border_width: widths, border_color: "#00f") }
      expect_box(subpaths(content(pdf, page), 60).last, *box, inner_radii)
    end

    pdf, page = draw { |scene| scene.quad(0, 0, 10, 10, color: "#f00", radius: 99) }
    expect_box(subpaths(content(pdf, page), 60).first, 0, 0, 10, 10, [5] * 4)
    [[3, 7], [7, 3]].each do |top, side|
      pdf, page = draw { |scene| scene.quad(0, 0, 10, 10, color: "#0000", border_width: [top, side, top, side], border_color: "#00f8") }
      expect(content(pdf, page).scan(/^(?:f\*?|\d.*rg)$/)).to eq(["0.0 0.0 1.0 rg", "f"])
      expect(pdf.render).to include("/ca 0.5333")
    end
  end

  it "draws no border or box that would not show" do
    pdf, page = draw do |scene|
      scene.quad(0, 0, 10, 10, color: "#f00", border_width: 2, border_color: "#0000")
      scene.quad(0, 0, 10, 10, color: "#f00", border_color: "#00f")
      scene.quad(0, 0, 10, 10, color: "#f000")
      scene.path("M0 0 L9 0 L9 9 Z", fill: "#0f0", stroke: "#00f0")
      scene.push_opacity(0) { scene.quad(0, 0, 10, 10, color: "#f00") }
    end
    expect(content(pdf, page).scan(/^(?:f\*?|S)$/)).to eq(%w[f f f])
    context = {transform: Zaniah::Transform.identity, clip: nil, opacity: 1, layer: 0, sequence: 0}
    red = Zaniah::Color.parse("#f00")
    sizes = {[0, 5] => 0, [5, 0] => 0, [-1, -1] => 0, [0.5, 0.5] => 1}
    sizes.each do |(width, height), count|
      quad = vector::Quad.new(bounds: Zaniah::Bounds.new(1, 1, width, height), fill: red, radii: [0] * 4, border: [[0] * 4, red], border_style: :solid, **context)
      _, page = pdf_page(vector::Document.new(9, 9, [quad]))
      expect(page.operations.count { |_, operation| operation.to_s.end_with?("\nf") }).to eq(count)
    end
  end

  it "strokes a dashed border in the middle of its width" do
    pdf, page = draw { |scene| scene.quad(10, 10, 40, 30, color: "#fff", radius: [1, 6, 8, 10], border_width: 4, border_color: "#f00", border_style: :dashed) }
    stroke = content(pdf, page).split("rg\nf\n").last
    expect_box(subpaths(stroke, 60).first, 12, 12, 36, 26, [0, 4, 6, 8])
    expect(stroke).to end_with("1.0 0.0 0.0 RG\n4.0 w\n0 J\n0 j\n10.0 M\n[12.0 8.0] 0 d\nS\n")
  end

  it "draws the curves of a path" do
    height = 60
    pdf, page = draw do |scene|
      scene.path("M10 12 L30 10 L30 30 Z Q50 5 60 20 L64 30 Q70 40 40 50 C35 45 20 55 15 40", fill: "#f00", stroke: "#00f", width: 2,
        fill_rule: :evenodd, stroke_cap: :square, stroke_join: :bevel, stroke_miter: 7)
    end
    operations = content(pdf, page)
    curve = lambda do |*points|
      (1..8).map do |step|
        t = step / 8.0
        level = points
        level = level.each_cons(2).map { |a, b| a.zip(b).map { |from, to| from + (to - from) * t } } while level.length > 1
        level.first
      end
    end
    expected = [[[10, 12], [30, 10], [30, 30]], [[10, 12], *curve.call([10, 12], [50, 5], [60, 20]), [64, 30], *curve.call([64, 30], [70, 40], [40, 50]), *curve.call([40, 50], [35, 45], [20, 55], [15, 40])]]
    paths = subpaths(operations, height)
    expect(paths.map(&:length)).to eq([3, 26] * 2)
    paths.zip(expected * 2).each do |points, path|
      points.zip(path).each { |actual, point| expect(Math.hypot(actual[0] - point[0], actual[1] - point[1])).to be < 1e-6 }
    end
    expect(operations.lines(chomp: true).select { |line| line == "h" }.length).to eq(2)
    expect(operations).to include("1.0 0.0 0.0 rg\nf*\n")
    expect(operations).to end_with("0.0 0.0 1.0 RG\n2.0 w\n2 J\n2 j\n7.0 M\n[] 0 d\nS\n")
    outline = Struct.new(:transform).new([[:arc_to, 1, 2]])
    allow(outline).to receive(:each).and_yield(:arc_to, 1, 2)
    path = vector::Path.new(outline: outline, fill: nil, stroke: nil, stroke_width: 0, fill_rule: :nonzero, stroke_cap: nil, stroke_join: nil, stroke_miter: nil,
      transform: nil, clip: nil, opacity: 1, layer: 0, sequence: 0)
    expect { pdf_page(vector::Document.new(9, 9, [path])) }.to raise_error(ArgumentError, /unsupported outline command arc_to/)
  end

  it "places transformed and clipped drawings" do
    pdf, page = draw do |scene|
      scene.clip(Zaniah::Bounds.new(2, 3, 20, 10)) { scene.quad(0, 0, 5, 5, color: "#f00") }
      scene.push_transform(Zaniah::Transform.new(2, 0.5, -1, 3, 7, 11)) { scene.quad(4, 6, 5, 5, color: "#00f") }
    end
    operations = content(pdf, page)
    expect(operations).to start_with("q\n2.0 47.0 20.0 10.0 re\nW n\n0.0 60.0 m\n")
    a, b, c, d, e, f = operations[/^(.*) cm$/, 1].split.map(&:to_f)
    x, y = operations.split("cm\n").last[/\A(.*) m$/, 1].split.map(&:to_f)
    # (4, 6) goes to (9, 31) from the top.
    expect([a * x + c * y + e, b * x + d * y + f]).to eq([2 * 4 - 6 + 7, 60 - (0.5 * 4 + 3 * 6 + 11)])
    expect(operations.scan(/ cm$/).length).to eq(1)
  end

  it "draws straight underlines as boxes and glyphs with their opacity" do
    pdf, page = draw { |scene| scene.underline(5, 6, 30, color: "#0f0", thickness: 2) }
    points = subpaths(content(pdf, page), 60).first
    expect_box(points, 5, 6, 30, 2, [0] * 4)
    expect(points.length).to eq(5)

    glyph = font.glyph_id("A".ord)
    run = ->(text, clusters, opacity) { vector::GlyphRun.new(font: font, size: 14, glyphs: clusters.map { [glyph, 10, 40] }, color: Zaniah::Color.parse("#ff000080"), text: text, clusters: clusters, transform: nil, clip: nil, opacity: opacity, layer: 0, sequence: 0) }
    pdf, page = pdf_page(vector::Document.new(80, 60, [run.call("Aé", [[0, 1], [1, 3], [1, 2], [3, 3], [9, 9]], 0.5)]))
    embedded = pdf.instance_variable_get(:@fonts).values.first
    expect(page.operations.select { |operation| operation[0] == :text }.map { |operation| embedded.characters.fetch(operation[4].unpack1("n")).first }).to eq(["A", "é", "\uFFFD", "\uFFFD", "\uFFFD"])
    expect(content(pdf, page)).to include("1.0 0.0 0.0 rg\nBT /F1 14.0 Tf 0.0 Tc 0 Tr 10.0 20.0 Td")
    expect(pdf.render[%r{/ca (\S+)}, 1].to_f).to be_within(1e-6).of(128 / 255.0 / 2)
  end

  it "shows the same pixels as Zaniah where a PDF needs an image" do
    fading = Zaniah::Gradient.linear(angle: 30, stops: [[0, "#f00"], [1, "#0f04"]])
    conic = Zaniah::Gradient.conic(stops: [[0, "#f00"], [1, "#00f"]])
    pixels = Zaniah::GPU::Texture.new(4, 3, data: (0...48).map { |value| value % 4 == 3 ? 255 - value : value * 5 }.pack("C*"))
    coverage = Zaniah::GPU::Texture.new(4, 3, format: :r8, data: [0, 255, 200, 100, 50, 25, 12, 6, 90, 80, 70, 60].pack("C*"))
    image = Zaniah::Image.from_bytes(Zaniah::PNG.encode(4, 3, pixels.data))
    half = Zaniah::Bounds.new(0.5, 0.5, 2, 2)
    {
      "gradients" => lambda do |scene|
        scene.quad(5, 6, 30, 20, color: fading, radius: 5, border_width: 2, border_color: "#00f")
        scene.quad(40, 6, 20, 20, color: conic)
      end,
      "an uneven dashed border" => ->(scene) { scene.quad(5, 6, 40, 30, color: "#ff0", border_width: [2, 4, 6, 3], border_color: "#00f", border_style: :dashed) },
      "a shadow" => ->(scene) { scene.shadow(25, 20, 24, 18, color: "#f00c", blur: 3, spread: 2, radius: [2, 4, 6, 8]) },
      "a wide shadow" => ->(scene) { scene.shadow(35, 28, 10, 8, color: "#000", blur: 1, spread: 15) },
      "an inner shadow" => ->(scene) { scene.shadow(20, 15, 30, 25, color: "#00f", blur: 2, spread: 3, radius: 4, inset: true) },
      "a wave" => ->(scene) { scene.underline(5, 20, 40, color: "#f00", thickness: 3, wave: true) },
      "scaled images" => lambda do |scene|
        scene.image(5, 6, 20, 15, image: image, texture: pixels, source: half)
        scene.sprite(30, 6, 20, 15, texture: coverage, color: "#36cc", source: half)
      end
    }.each do |name, drawing|
      pdf, page, scene = draw(&drawing)
      aggregate_failures(name) { expect_images_to_match(page, scene) }
      expect(pdf.render).to start_with("%PDF")
    end
  end

  it "embeds the pixels of an image and of its source area" do
    data = (0...48).map { |value| value % 4 == 3 ? 255 : value }.pack("C*")
    pixels = Zaniah::GPU::Texture.new(4, 3, data: data)
    image = Zaniah::Image.from_bytes(Zaniah::PNG.encode(4, 3, data))
    coverage = Zaniah::GPU::Texture.new(4, 3, format: :r8, data: [*0..10, 255].pack("C*"))
    area = Zaniah::Bounds.new(1, 1, 3, 2)
    pdf, page = draw do |scene|
      scene.image(5, 6, 40, 30, image: image, texture: pixels)
      scene.image(5, 6, 40, 30, image: image, texture: pixels, source: area)
      scene.sprite(5, 6, 40, 30, texture: pixels, color: "#80ff0080")
      scene.sprite(5, 6, 40, 30, texture: coverage, color: "#ffcc99cc")
      scene.sprite(5, 6, 40, 30, texture: coverage, color: "#336699", source: area)
      scene.push_opacity(0.5) { scene.image(5, 6, 40, 30, image: image, texture: pixels) }
    end
    images = pdf.instance_variable_get(:@images).values.map(&:last)
    rgb = data.bytes.each_slice(4).map { |pixel| pixel.first(3) }
    expect(images.map { |value| [value.width, value.height] }).to eq([[4, 3], [3, 2], [4, 3], [4, 3], [3, 2], [4, 3]])
    expect(images.map { |value| value.data.bytes.each_slice(3).to_a }).to eq([rgb, rgb.values_at(5, 6, 7, 9, 10, 11), rgb.map { |red, green, _| [(red * 128 / 255.0).round, green, 0] }, [[0xff, 0xcc, 0x99]] * 12, [[0x33, 0x66, 0x99]] * 6, rgb])
    expect(images.map { |value| value.alpha&.bytes }).to eq([nil, nil, [128] * 12, [*0..10, 255].map { |value| (value * 0.8).round }, [5, 6, 7, 9, 10, 255], nil])
    expect(page.operations.select { |operation| operation[0] == :image }.map { |operation| operation[2..5] }.uniq).to eq([[5, 24, 40, 30]])
    expect(content(pdf, page).scan(/ gs$/).length).to eq(1)

    pdf, = draw do |scene|
      [[-1, 0], [0, -1]].each { |x, y| scene.image(5, 6, 40, 30, image: image, texture: pixels, source: Zaniah::Bounds.new(x, y, 3, 2)) }
    end
    expect(pdf.instance_variable_get(:@images).values.map { |_, value| [value.width, value.height] }).to eq([[40, 30]] * 2)
  end

  it "stretches a gradient over its box and multiplies the opacities" do
    pdf, page = draw do |scene|
      scene.push_opacity(0.5) do
        scene.quad(5, 6, 40, 30, color: Zaniah::Gradient.linear(angle: 90, stops: [[0, "#ff000080"], [1, "#0000ff80"]]))
        scene.path("M0 0 L9 0 L9 9 Z", stroke: "#0f03", width: 1)
      end
    end
    expect(content(pdf, page)).to include("\n40.0 0.0 0.0 -30.0 5.0 54.0 cm\n")
    output = pdf.render
    expect(output[%r{/Coords \[(.*?)\]}, 1].split.map(&:to_f)).to match([0.5, 0, 0.5, 1].map { |value| be_within(1e-6).of(value) })
    expect(output.scan(%r{/CA (\S+)}).flatten.map(&:to_f)).to match([128 / 510.0, 0.1].map { |value| be_within(1e-6).of(value) })
  end
end
