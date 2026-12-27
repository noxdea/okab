# frozen_string_literal: true

require "zlib"

module Okab
  class Image
    # ponytail: cap decoded memory at 50 MP; add streaming raster output if larger images are needed.
    MAX_PIXELS = 50_000_000
    private_constant :MAX_PIXELS
    PNG_SIGNATURE = "\x89PNG\r\n\x1a\n".b.freeze
    private_constant :PNG_SIGNATURE
    PNG_DEPTHS = {0 => [1, 2, 4, 8, 16], 2 => [8, 16], 3 => [1, 2, 4, 8], 4 => [8, 16], 6 => [8, 16]}.freeze
    private_constant :PNG_DEPTHS
    ADAM7 = [[0, 0, 8, 8], [4, 0, 8, 8], [0, 4, 4, 8], [2, 0, 4, 4], [0, 2, 2, 4], [1, 0, 2, 2], [0, 1, 1, 2]].freeze
    private_constant :ADAM7
    # Four 8-bit channels and a filter byte for every pixel. 16-bit samples share this bound.
    MAX_PNG_BYTES = MAX_PIXELS * 5
    private_constant :MAX_PNG_BYTES

    # Matrices from the stored unit square to the displayed one, by Exif orientation.
    ORIENTATIONS = {
      1 => "1 0 0 1 0 0", 2 => "-1 0 0 1 1 0", 3 => "-1 0 0 -1 1 1", 4 => "1 0 0 -1 0 1",
      5 => "0 -1 -1 0 1 1", 6 => "0 -1 1 0 0 1", 7 => "0 1 1 0 0 0", 8 => "0 1 -1 0 1 0"
    }.freeze

    # width and height are the displayed size; stored_width and stored_height are those of the data.
    # inverted is true for CMYK data in which 255 means no ink.
    attr_reader :width, :height, :stored_width, :stored_height, :orientation, :color_space, :data, :alpha, :filter, :decode_parms, :inverted

    def self.decode(bytes, format: :auto)
      raise ArgumentError, "image data must be a String" unless bytes.is_a?(String)
      bytes = bytes.b
      format = :png if format == :auto && bytes.start_with?(PNG_SIGNATURE)
      format = :jpeg if format == :auto && bytes.start_with?("\xff\xd8".b)
      raise ArgumentError, "unsupported image format" unless %i[png jpeg].include?(format)

      format == :png ? decode_png(bytes) : decode_jpeg(bytes)
    end

    def initialize(width:, height:, color_space:, data:, alpha: nil, filter: nil, decode_parms: nil, orientation: 1, inverted: false)
      raise InvalidDocument, "invalid image dimensions" unless width.is_a?(Integer) && height.is_a?(Integer) &&
        width.positive? && height.positive? && width * height <= MAX_PIXELS
      raise InvalidDocument, "invalid image color space" unless %i[gray rgb].include?(color_space) || (color_space == :cmyk && filter == :dct)
      raise InvalidDocument, "invalid image orientation" unless ORIENTATIONS.key?(orientation)
      raise InvalidDocument, "invalid image data" unless data.is_a?(String)
      if filter == :dct
        raise InvalidDocument, "invalid JPEG data" unless data.start_with?("\xff\xd8".b) && alpha.nil?
        raise InvalidDocument, "invalid JPEG decode parameters" unless [nil, "/ColorTransform 1"].include?(decode_parms)
      else
        channels = color_space == :gray ? 1 : 3
        raise InvalidDocument, "invalid pixel data length" unless filter.nil? && decode_parms.nil? && data.bytesize == width * height * channels
        raise InvalidDocument, "invalid alpha data length" if alpha && (!alpha.is_a?(String) || alpha.bytesize != width * height)
      end

      @stored_width, @stored_height, @orientation = width, height, orientation
      @width, @height = orientation > 4 ? [height, width] : [width, height]
      @color_space = color_space
      @data, @alpha, @filter, @decode_parms = data.b.freeze, alpha&.b&.freeze, filter, decode_parms
      @inverted = inverted
      freeze
    end

    def self.decode_png(bytes)
      at, header, palette, transparency, compressed = PNG_SIGNATURE.bytesize, nil, nil, nil, +"".b
      while at < bytes.bytesize
        raise InvalidDocument, "truncated PNG chunk" if at + 12 > bytes.bytesize
        length = bytes.byteslice(at, 4).unpack1("N")
        type = bytes.byteslice(at + 4, 4)
        raise InvalidDocument, "invalid PNG chunk length" if length > bytes.bytesize - at - 12
        payload = bytes.byteslice(at + 8, length)
        checksum = bytes.byteslice(at + 8 + length, 4).unpack1("N")
        raise InvalidDocument, "PNG checksum mismatch" unless Zlib.crc32(type + payload) == checksum
        case type
        when "IHDR" then header = payload
        when "PLTE" then palette = payload
        when "tRNS" then transparency = payload
        when "IDAT" then compressed << payload
        when "IEND" then break
        end
        at += length + 12
      end
      raise InvalidDocument, "missing PNG header" unless header&.bytesize == 13
      width, height, depth, type, compression, filtering, interlace = header.unpack("NNC5")
      raise InvalidDocument, "invalid PNG dimensions" unless width.positive? && height.positive? && width * height <= MAX_PIXELS
      channels = {0 => 1, 2 => 3, 3 => 1, 4 => 2, 6 => 4}[type]
      raise InvalidDocument, "unsupported PNG color type" unless channels
      raise InvalidDocument, "unsupported PNG format" unless PNG_DEPTHS.fetch(type).include?(depth) &&
        compression.zero? && filtering.zero? && [0, 1].include?(interlace)
      raise InvalidDocument, "indexed PNG has no palette" if type == 3 && (!palette || palette.empty? || palette.bytesize % 3 != 0)

      passes = (interlace.zero? ? [[0, 0, 1, 1]] : ADAM7).filter_map do |x, y, dx, dy|
        columns, rows = (width - x + dx - 1) / dx, (height - y + dy - 1) / dy
        [x, y, dx, dy, columns, rows, (columns * channels * depth + 7) / 8] if columns.positive? && rows.positive?
      end
      expected = passes.sum { |*, rows, stride| (stride + 1) * rows }
      raise InvalidDocument, "PNG samples exceed the decoded size limit" if expected > MAX_PNG_BYTES
      decoded = inflate_bounded(compressed, expected)
      row_decoder = png_row_decoder(type, depth, palette, transparency)
      transparent = [4, 6].include?(type) || transparency
      rgb = "\0".b * (width * height * 3)
      alpha = "\0".b * (width * height) if transparent
      at, bpp = 0, [channels * depth / 8, 1].max
      passes.each do |x, y, dx, dy, columns, rows, stride|
        prior = Array.new(stride, 0)
        rows.times do |row|
          prior = unfilter(decoded.getbyte(at), decoded.byteslice(at + 1, stride).bytes, prior, bpp)
          at += stride + 1
          colors, opacities = row_decoder.call(prior, columns)
          start = (y + row * dy) * width + x
          if dx == 1
            rgb[start * 3, columns * 3] = colors
            alpha[start, columns] = opacities if transparent
          else
            columns.times do |column|
              target = start + column * dx
              rgb[target * 3, 3] = colors.byteslice(column * 3, 3)
              alpha.setbyte(target, opacities.getbyte(column)) if transparent
            end
          end
        end
      end
      alpha = nil if alpha && alpha.count("\xff".b) == alpha.bytesize
      new(width: width, height: height, color_space: :rgb, data: rgb, alpha: alpha)
    rescue Zlib::Error => error
      raise InvalidDocument, "invalid PNG compression: #{error.message}"
    end

    def self.decode_jpeg(bytes)
      raise InvalidDocument, "invalid JPEG marker" unless bytes.start_with?("\xff\xd8".b)
      at, frame, orientation, adobe = 2, nil, nil, false
      while at + 4 <= bytes.bytesize
        at += 1 while at < bytes.bytesize && bytes.getbyte(at) != 0xff
        at += 1 while at < bytes.bytesize && bytes.getbyte(at) == 0xff
        marker = bytes.getbyte(at)
        at += 1
        next if [0xd8, 0xd9, 0x01, *0xd0..0xd7].include?(marker)
        length = bytes.byteslice(at, 2)&.unpack1("n")
        raise InvalidDocument, "truncated JPEG segment" unless length && length >= 2 && at + length <= bytes.bytesize
        # ponytail: support Huffman DCT SOF modes only; lossless/arithmetic JPEG needs another PDF image filter.
        if [0xc0, 0xc1, 0xc2].include?(marker)
          precision, height, width, components = bytes.byteslice(at + 2, 6).unpack("CnnC")
          raise InvalidDocument, "unsupported JPEG component count" unless [1, 3, 4].include?(components)
          raise InvalidDocument, "unsupported JPEG precision" unless precision == 8
          frame = [width, height, components]
        elsif marker == 0xe1
          orientation ||= exif_orientation(bytes.byteslice(at + 2, length - 2))
        elsif marker == 0xee
          adobe ||= bytes.byteslice(at + 2, 5) == "Adobe"
        elsif marker == 0xda
          raise InvalidDocument, "JPEG frame header not found" unless frame
          eoi = bytes.rindex("\xff\xd9".b)
          raise InvalidDocument, "JPEG image data is incomplete" unless eoi && eoi >= at + length
          width, height, components = frame
          # Programs that write the Adobe marker store CMYK inverted.
          return new(width: width, height: height, color_space: {1 => :gray, 3 => :rgb, 4 => :cmyk}.fetch(components), inverted: adobe && components == 4,
            data: bytes, filter: :dct, decode_parms: components == 3 ? "/ColorTransform 1" : nil, orientation: orientation || 1)
        end
        at += length
      end
      raise InvalidDocument, frame ? "JPEG scan header not found" : "JPEG frame header not found"
    end

    # Damaged Exif data only loses the orientation, as in other viewers.
    def self.exif_orientation(segment)
      return unless segment.start_with?("Exif\0\0".b)
      tiff = segment.byteslice(6..)
      short, long = {"II*\0".b => %w[v V], "MM\0*".b => %w[n N]}[tiff.byteslice(0, 4)]
      directory = tiff.unpack1(long, offset: 4) if short && tiff.bytesize >= 8
      return unless directory && directory + 2 <= tiff.bytesize
      tiff.unpack1(short, offset: directory).times do |index|
        entry = tiff.byteslice(directory + 2 + index * 12, 12)
        return unless entry&.bytesize == 12
        next unless entry.unpack1(short) == 0x0112
        value = entry.unpack1(short, offset: 8)
        return ORIENTATIONS.key?(value) ? value : nil
      end
      nil
    end

    def self.inflate_bounded(bytes, expected)
      inflater, output = Zlib::Inflate.new, +"".b
      offset = 0
      while offset < bytes.bytesize
        output << inflater.inflate(bytes.byteslice(offset, 4096))
        raise InvalidDocument, "PNG data exceeds declared dimensions" if output.bytesize > expected
        offset += 4096
      end
      output << inflater.finish
      raise InvalidDocument, "PNG data length does not match dimensions" unless output.bytesize == expected
      output
    ensure
      inflater&.close
    end

    # Returns a row converter: (filtered-out bytes, columns) -> [RGB bytes, alpha bytes or nil].
    def self.png_row_decoder(type, depth, palette, transparency)
      maximum = (1 << depth) - 1
      scaled = depth == 16 ? ->(samples) { samples.map { |value| (value * 255 + 32_767) / 65_535 }.pack("C*") } : ->(samples) { samples.pack("C*") }
      case type
      when 0
        gray = Array.new(maximum + 1) { |value| ((value * 255 * 2 + maximum) / (2 * maximum)).chr * 3 }
        key = transparency&.unpack1("n")
        lambda do |bytes, columns|
          samples = png_samples(bytes, depth, columns)
          [samples.map { |value| gray[value] }.join, transparency && samples.map { |value| value == key ? 0 : 255 }.pack("C*")]
        end
      when 2
        key = transparency&.unpack("n3")
        lambda do |bytes, columns|
          samples = png_samples(bytes, depth, columns * 3)
          [scaled.call(samples), transparency && samples.each_slice(3).map { |color| color == key ? 0 : 255 }.pack("C*")]
        end
      when 3
        colors = palette.unpack("a3" * (palette.bytesize / 3))
        opacities = Array.new(colors.length) { |index| transparency&.getbyte(index) || 255 }
        lambda do |bytes, columns|
          samples = png_samples(bytes, depth, columns)
          raise InvalidDocument, "PNG palette index out of range" if samples.max >= colors.length
          [samples.map { |index| colors[index] }.join, transparency && samples.map { |index| opacities[index] }.pack("C*")]
        end
      when 4
        lambda do |bytes, columns|
          row = scaled.call(png_samples(bytes, depth, columns * 2))
          [row.unpack("ax" * columns).map { |value| value * 3 }.join, row.unpack("xa" * columns).join]
        end
      when 6
        lambda do |bytes, columns|
          row = scaled.call(png_samples(bytes, depth, columns * 4))
          [row.unpack("a3x" * columns).join, row.unpack("x3a" * columns).join]
        end
      end
    end

    def self.png_samples(bytes, depth, count)
      case depth
      when 8 then bytes
      when 16 then bytes.pack("C*").unpack("n*")
      else
        mask, shifts = (1 << depth) - 1, (0...8 / depth).map { |index| 8 - depth * (index + 1) }
        bytes.flat_map { |byte| shifts.map { |shift| (byte >> shift) & mask } }.first(count)
      end
    end

    def self.unfilter(filter, bytes, prior, bpp)
      case filter
      when 0 then bytes
      when 1
        index, size = bpp, bytes.length
        while index < size
          bytes[index] = (bytes[index] + bytes[index - bpp]) & 255
          index += 1
        end
        bytes
      when 2 then bytes.each_with_index.map { |byte, index| (byte + prior[index]) & 255 }
      when 3
        bytes.each_index { |index| bytes[index] = (bytes[index] + ((index < bpp ? 0 : bytes[index - bpp]) + prior[index]) / 2) & 255 }
        bytes
      when 4
        # The Paeth predictor of the first pixel is the byte above it.
        index, size = 0, bytes.length
        while index < size
          above = prior[index]
          if index >= bpp
            left, upper_left = bytes[index - bpp], prior[index - bpp]
            left_distance, above_distance = (above - upper_left).abs, (left - upper_left).abs
            corner_distance = (left + above - 2 * upper_left).abs
            above = if left_distance <= above_distance && left_distance <= corner_distance
              left
            elsif above_distance <= corner_distance
              above
            else
              upper_left
            end
          end
          bytes[index] = (bytes[index] + above) & 255
          index += 1
        end
        bytes
      else raise InvalidDocument, "invalid PNG filter"
      end
    end
  end
end
