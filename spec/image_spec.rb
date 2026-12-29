# frozen_string_literal: true

RSpec.describe Okab::Image do
  # The pass of each pixel of an 8x8 block in an interlaced PNG.
  passes = [[1, 6, 4, 6, 2, 6, 4, 6], [7] * 8, [5, 6, 5, 6, 5, 6, 5, 6], [7] * 8, [3, 6, 4, 6, 3, 6, 4, 6], [7] * 8, [5, 6, 5, 6, 5, 6, 5, 6], [7] * 8]
  channels = {0 => 1, 2 => 3, 3 => 1, 4 => 2, 6 => 4}

  def chunk(type, data) = [data.bytesize].pack("N") + type.b + data.b + [Zlib.crc32(type.b + data.b)].pack("N")

  def png(width, height, type, depth, scanlines, interlace: 0, palette: nil, transparency: nil, methods: [0, 0], last: chunk("IEND", ""))
    "\x89PNG\r\n\x1a\n".b + chunk("IHDR", [width, height, depth, type, *methods, interlace].pack("NNC5")) +
      (palette ? chunk("PLTE", palette) : "".b) + (transparency ? chunk("tRNS", transparency) : "".b) +
      scanlines.scan(/.{1,4096}/mn).then { |parts| parts.empty? ? [""] : parts }.map { |part| chunk("IDAT", part) }.join + last
  end

  # Packs rows of samples and filters every row in turn with one of the five filters.
  def filtered(rows, depth, bytes_per_pixel)
    above = nil
    rows.each_with_index.map do |samples, index|
      row = samples.map { |sample| sample.to_s(2).rjust(depth, "0") }.join.then { |bits| [bits].pack("B*") }.bytes
      above ||= [0] * row.length
      filter = index % 5
      line = row.each_with_index.map do |byte, column|
        left, corner = column < bytes_per_pixel ? [0, 0] : [row[column - bytes_per_pixel], above[column - bytes_per_pixel]]
        up = above[column]
        nearest = [left, up, corner].min_by.with_index { |value, order| [(left + up - corner - value).abs, order] }
        (byte - [0, left, up, (left + up) / 2, nearest][filter]) % 256
      end
      above = row
      [filter, *line].pack("C*")
    end.join
  end

  {0 => [1, 2, 4, 8, 16], 2 => [8, 16], 3 => [1, 2, 4, 8], 4 => [8, 16], 6 => [8, 16]}.each do |type, depths|
    it "decodes PNGs of color type #{type} at every depth, interlaced or not, with every filter" do
      random = Random.new(type)
      depths.product([0, 1], [[1, 1], [2, 5], [13, 11], [60, 25]], [false, true]).each do |depth, interlace, (width, height), transparent|
        next if transparent && type >= 4

        colors = type == 3 ? [1 << depth, 200].min : 1 << depth
        # Neighbors resemble each other, which makes every branch of the Paeth filter count.
        pixels = Array.new(height) { |y| Array.new(width) { |x| Array.new(channels[type]) { ((x + y) * colors / 40 + random.rand(colors)) % colors } } }
        key = pixels[height / 2][width / 2]
        palette = Array.new(colors) { Array.new(3) { random.rand(256) } } if type == 3
        opacities = Array.new([colors, 100].min) { random.rand(255) } if type == 3 && transparent
        rows = interlace.zero? ? [pixels] : (1..7).map { |pass| pixels.each_with_index.map { |row, y| row.select.with_index { |_, x| passes[y % 8][x % 8] == pass } }.reject(&:empty?) }
        data = rows.map { |lines| filtered(lines.map(&:flatten), depth, [channels[type] * depth / 8, 1].max) }.join
        chunks = {palette: palette&.flatten&.pack("C*"), transparency: transparent ? (opacities ? opacities.pack("C*") : key.pack("n*")) : nil}
        image = described_class.decode(png(width, height, type, depth, Zlib::Deflate.deflate(data), interlace: interlace, **chunks))

        scale = ->(sample) { (sample * 255.0 / ((1 << depth) - 1)).round }
        pixels = pixels.flatten(1)
        expected = pixels.map { |pixel| type == 3 ? palette[pixel[0]] : pixel.first(3).map(&scale).then { |values| values.length < 3 ? values.first(1) * 3 : values } }
        alpha = if type >= 4 then pixels.map { |pixel| scale.call(pixel.last) }
        elsif opacities then pixels.map { |pixel| opacities[pixel[0]] || 255 }
        elsif transparent then pixels.map { |pixel| pixel == key ? 0 : 255 }
        end
        context = [type, depth, interlace, width, height, transparent].inspect
        expect([image.width, image.height, image.color_space]).to eq([width, height, :rgb]), context
        expect(image.data.bytes == expected.flatten).to be(true), context
        expect(image.alpha&.bytes == (alpha unless alpha&.all?(255))).to be(true), context
      end
    end
  end

  it "leaves out the alpha of an opaque PNG" do
    image = ->(alpha) { described_class.decode(png(1, 1, 6, 8, Zlib::Deflate.deflate([0, 9, 8, 7, alpha].pack("C*")))) }
    expect([254, 255].map { |alpha| image.call(alpha).alpha }).to eq(["\xFE".b, nil])
  end

  it "decodes a PNG without its last chunk" do
    row = Zlib::Deflate.deflate([0, 9, 8, 7].pack("C*"))
    expect(described_class.decode(png(1, 1, 2, 8, row, last: "")).data.bytes).to eq([9, 8, 7])
  end

  it "says what is wrong with a PNG" do
    pack = ->(*bytes) { Zlib::Deflate.deflate(bytes.pack("C*")) }
    signature = "\x89PNG\r\n\x1a\n".b
    whole = png(1, 1, 2, 8, pack.call(0, 9, 8, 7))
    gray = ->(width, height) { png(width, height, 0, 8, pack.call(0)) }
    {
      "truncated PNG chunk" => [signature + "\0" * 11, signature + "\0", whole.byteslice(0...-1)],
      "invalid PNG chunk length" => [signature + "\0\0\0\1IHDR\0\0\0\0", signature + "\0\0\0\x0cIHDR" + "\0" * 15, signature + "\xff\xff\xff\xffIHDR\0\0\0\0".b],
      "PNG checksum mismatch" => [whole.sub("IHDR", "IHDS"), signature + "\0" * 12],
      "missing PNG header" => [signature, signature + chunk("IHDR", "\0" * 12), signature + chunk("IDAT", "") + chunk("IEND", "")],
      "invalid PNG dimensions" => [gray.call(0, 1), gray.call(1, 0), gray.call(50_000_001, 1), gray.call(10_000, 5_001)],
      "unsupported PNG color type" => [1, 5, 7].map { |type| png(1, 1, type, 8, pack.call(0)) },
      "unsupported PNG format" => [png(1, 1, 0, 3, pack.call(0)), png(1, 1, 3, 16, pack.call(0)), png(1, 1, 2, 8, pack.call(0), methods: [1, 0]),
        png(1, 1, 2, 8, pack.call(0), methods: [0, 1]), png(1, 1, 2, 8, pack.call(0), interlace: 2)],
      "indexed PNG has no palette" => [nil, "", "abcd"].map { |palette| png(1, 1, 3, 8, pack.call(0, 0), palette: palette) },
      "PNG palette index out of range" => [2, 3].map { |index| png(2, 1, 3, 8, pack.call(0, 0, index), palette: "abcdef") },
      "PNG samples exceed the decoded size limit" => [png(31_250_000, 1, 6, 16, pack.call(0))],
      "PNG data exceeds declared dimensions" => [png(1, 1, 2, 8, pack.call(0, 1, 2, 3, 4))],
      "PNG data length does not match dimensions" => [png(1, 1, 2, 8, pack.call(0, 1, 2)), gray.call(50_000_000, 1), png(3, 10_000_000, 6, 16, pack.call(0))],
      "invalid PNG compression" => [png(1, 1, 2, 8, "abc"), png(1, 1, 2, 8, pack.call(0, 9, 8, 7).byteslice(0...-5)), png(1, 1, 2, 8, "")],
      "invalid PNG filter" => [png(1, 1, 2, 8, pack.call(5, 1, 2, 3))]
    }.each do |message, files|
      files.each_with_index { |bytes, index| expect { described_class.decode(bytes) }.to raise_error(Okab::InvalidDocument, /\A#{message}/), "#{message} #{index}" }
    end
    expect { described_class.decode(nil) }.to raise_error(ArgumentError, /must be a String/)
    [["GIF89a"], [""], [whole, :gif], [whole, nil]].each { |bytes, format = :auto| expect { described_class.decode(bytes, format: format) }.to raise_error(ArgumentError, /unsupported image format/) }
    expect { described_class.decode(whole, format: :jpeg) }.to raise_error(Okab::InvalidDocument, /invalid JPEG marker/)
    expect(described_class.decode(whole, format: :png).data).to eq("\t\b\a")
  end

  it "says what is wrong with raw image data" do
    valid = {width: 2, height: 1, color_space: :rgb, data: "abcdef"}
    jpeg = valid.merge(data: "\xff\xd8".b, filter: :dct)
    {
      "invalid image dimensions" => [{width: 0}, {height: -1}, {width: 2.0}, {height: "1"}, {width: 50_000_001}, {width: 10_000, height: 5_001}],
      "invalid image color space" => [{color_space: :lab}, {color_space: :cmyk, data: "abcdefgh"}],
      "invalid image orientation" => [{orientation: 0}, {orientation: 9}, {orientation: nil}],
      "invalid image data" => [{data: nil}, {data: 1}],
      "invalid pixel data length" => [{data: "abcde"}, {color_space: :gray, data: "abcdef"}, {filter: :lzw}, {decode_parms: "/ColorTransform 1"}],
      "invalid alpha data length" => [{alpha: "a"}, {alpha: 12}, {alpha: "abc"}],
      "invalid JPEG data" => [jpeg.merge(data: "abcdef"), jpeg.merge(alpha: "ab"), jpeg.merge(data: "", alpha: "ab")],
      "invalid JPEG decode parameters" => [jpeg.merge(decode_parms: "/ColorTransform 0"), jpeg.merge(decode_parms: "")]
    }.each do |message, cases|
      cases.each { |options| expect { described_class.new(**valid, **options) }.to raise_error(Okab::InvalidDocument, message), options.inspect }
    end
    image = described_class.new(**valid, alpha: "gh")
    expect([image.data, image.alpha, image.frozen?]).to eq(["abcdef", "gh", true])
    expect(described_class.new(**valid, color_space: :gray, data: "ab").data).to eq("ab")
  end

  context "with a JPEG" do
    soi, eoi, scan = "\xff\xd8".b, "\xff\xd9".b, "\xff\xda\0\x02ab".b
    segment = ->(marker, data) { [0xff, marker, data.bytesize + 2].pack("CCn") + data.b }
    frame = lambda do |components = 3, marker: 0xc0, precision: 8, width: 7, height: 5|
      segment.call(marker, [precision, height, width, components].pack("CnnC") + "\0" * (components * 3))
    end
    exif = lambda do |entries, header = "MM\0*", rest = ("\0" * 6)|
      short, long = header.start_with?("M") ? %w[n N] : %w[v V]
      list = entries.map { |tag, value| [tag, 3].pack("#{short}*") + [1].pack(long) + [value, 0].pack("#{short}*") }.join
      segment.call(0xe1, "Exif\0\0".b + header.b + [8].pack(long) + [entries.length].pack(short) + list + rest)
    end

    it "finds the frame among all kinds of segments" do
      # This frame inside other segments must not count.
      fake = "\xff\xc0\0\x0b\x08\0\x01\0\x01\x01\0\0\0".b
      standalone = [0x01, *0xd0..0xd7].map { |marker| [0xff, marker].pack("C2") }.join
      others = [0x02, 0xc4, 0xcf, 0xdb, 0xe0, 0xfe].map { |marker| segment.call(marker, fake) }.join
      [0xc0, 0xc1, 0xc2].each do |marker|
        image = described_class.decode(soi + standalone + others + "\0\x11" + "\xff\xff".b + frame.call(marker: marker) + scan + eoi)
        expect([image.width, image.height, image.color_space, image.orientation, image.decode_parms]).to eq([7, 5, :rgb, 1, "/ColorTransform 1"])
      end
      {1 => :gray, 4 => :cmyk}.each do |components, space|
        image = described_class.decode(soi + frame.call(components) + scan + eoi)
        expect([image.color_space, image.decode_parms, image.inverted]).to eq([space, nil, false])
      end
      document = Okab::Document.new
      document.page(width: 9, height: 9) do |page|
        [1, 3].each { |components| page.image(soi + frame.call(components) + scan + eoi, x: 0, y: 0, width: 7, height: 5) }
      end
      expect(document.render.scan(/<< \/Length \d+ \/Type \/XObject (.*?) *>>\nstream/mn).flatten.map { |object| object.squeeze(" ") }).to eq([
        "/Subtype /Image /Width 7 /Height 5 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /DCTDecode",
        "/Subtype /Image /Width 7 /Height 5 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /DecodeParms << /ColorTransform 1 >>"
      ])
    end

    it "says what is wrong with it" do
      {
        "JPEG frame header not found" => [soi, soi + eoi, soi + scan + eoi, soi + frame.call(marker: 0xc3), soi + segment.call(0xfe, ""), soi + "\xff\xfe\0".b],
        "JPEG scan header not found" => [soi + frame.call, soi + frame.call + eoi],
        "JPEG image data is incomplete" => [soi + frame.call + scan, soi + segment.call(0xfe, eoi) + frame.call + scan],
        "truncated JPEG segment" => [soi + frame.call.byteslice(0...-1), soi + "\xff\xfe\0\x03".b, soi + "\xff\xfe\0\x01ab".b, soi + "\xff\xfe\0\0ab".b, soi + "\0\0\xff\xfe\0".b],
        "unsupported JPEG component count" => [2, 5].map { |count| soi + frame.call(count) + scan + eoi },
        "unsupported JPEG precision" => [soi + frame.call(precision: 12) + scan + eoi],
        "invalid image dimensions" => [soi + frame.call(width: 0) + scan + eoi, soi + frame.call(height: 0) + scan + eoi]
      }.each do |message, files|
        files.each_with_index { |bytes, index| expect { described_class.decode(bytes) }.to raise_error(Okab::InvalidDocument, message), "#{message} #{index}" }
      end
    end

    it "reads the orientation from the first Exif segment that has one" do
      orientation = ->(*segments) { described_class.decode(soi + segments.join + frame.call + scan + eoi).orientation }
      xmp = segment.call(0xe1, "http://ns.adobe.com/xap/1.0/\0<x/>")
      ["MM\0*", "II*\0"].each do |header|
        expect(orientation.call(xmp, exif.call([[0x010f, 3], [0x0110, 4], [0x0112, 6], [0x0113, 8]], header))).to eq(6)
        expect(orientation.call(exif.call([[0x010f, 3]], header), exif.call([[0x0112, 5]], header), exif.call([[0x0112, 2]], header))).to eq(5)
        [0, 9].each { |value| expect(orientation.call(exif.call([[0x0112, value]], header))).to eq(1) }
      end
      # Directories at and beyond the end, and a list of entries that is cut off.
      8.upto(12) { |offset| expect(orientation.call(segment.call(0xe1, "Exif\0\0MM\0*".b + [offset].pack("N") + "\0\x01"))).to eq(1) }
      expect(orientation.call(exif.call([[0x010f, 3], [0x0112, 6]], "MM\0*", "").byteslice(0...-1).then { |cut| [0xff, 0xe1, cut.bytesize - 2].pack("CCn") + cut.byteslice(4..) })).to eq(1)
      ["", "x", "Exif\0\0"].each { |data| expect(orientation.call(segment.call(0xe1, data))).to eq(1) }
    end
  end

  it "refuses gradients that a PDF cannot express" do
    stops = [[0, [0, 0, 0]], [1, [1, 1, 1]]]
    linear = ->(**options) { Okab::Gradient.linear(from: [0, 0], to: [1, 0], stops: stops, **options) }
    radial = ->(**options) { Okab::Gradient.radial(center: [0, 0], radius: 1, stops: stops, **options) }
    points = [nil, 1, "ab", [], [1], [1, 2, 3], ["1", 2], [nil, 2], [Complex(1, 1), 2], [1, Float::INFINITY], [1, 10**400], {1 => 2, 3 => 4}]
    points.each do |point|
      [-> { linear.call(to: point) }, -> { linear.call(from: point) }, -> { radial.call(center: point) }].each { |call| expect(&call).to raise_error(ArgumentError, /points must be/), point.inspect }
    end
    [nil, "1", 0, -1, Complex(1, 1), Float::NAN, 10**400].each { |radius| expect { radial.call(radius: radius) }.to raise_error(ArgumentError, /radius must be positive/) }
    colors = [nil, 1, [0, 0], [0, 0, 0, 0], [0, 0, "0"], [0, nil, 0], [0, 0, -0.1], [1.1, 0, 0], [Complex(1, 1), 0, 0]]
    broken = [nil, 1, [0], [0, [0, 0, 0], 1], *[-0.1, 1.1, "0", nil, Complex(1, 1), Float::NAN].map { |position| [position, [0, 0, 0]] }, *colors.map { |color| [1, color] }]
    [nil, 1, [], stops.first(1), *broken.map { |stop| [stops[0], stop] }].each { |value| expect { linear.call(stops: value) }.to raise_error(ArgumentError, /two or more/), value.inspect }
    [stops.reverse, [stops[0], stops[1], [0.5, [0, 0, 0]]]].each { |value| expect { linear.call(stops: value) }.to raise_error(ArgumentError, /in order/) }
    expect(radial.call(center: [1, 2], radius: 3).coordinates).to eq([1, 2, 0, 1, 2, 3])
  end
end
