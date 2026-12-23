# frozen_string_literal: true

module Okab
  # A paint for Page#fill and Page#stroke. Coordinates are those of the path it
  # paints, and the end colors continue beyond the first and last stop.
  class Gradient
    attr_reader :kind, :coordinates, :stops

    def self.linear(from:, to:, stops:)
      raise ArgumentError, "gradient endpoints must differ" if from == to

      new(:linear, [*point(from), *point(to)], stops)
    end

    def self.radial(center:, radius:, stops:)
      raise ArgumentError, "gradient radius must be positive" unless finite?(radius) && radius.positive?

      center = point(center)
      new(:radial, [*center, 0.0, *center, radius.to_f], stops)
    end

    def self.finite?(value) = value.is_a?(Numeric) && value.real? && value.to_f.finite?

    def self.point(value)
      return value.map(&:to_f) if value.is_a?(Array) && value.length == 2 && value.all? { |coordinate| finite?(coordinate) }

      raise ArgumentError, "gradient points must be [x, y]"
    end
    private_class_method :new, :point

    def initialize(kind, coordinates, stops)
      valid = stops.is_a?(Array) && stops.length >= 2 && stops.all? do |stop|
        stop.is_a?(Array) && stop.length == 2 && Gradient.finite?(stop[0]) && stop[0].between?(0, 1) &&
          stop[1].is_a?(Array) && stop[1].length == 3 && stop[1].all? { |value| Gradient.finite?(value) && value.between?(0, 1) }
      end
      raise ArgumentError, "gradient stops must be two or more [position, [r, g, b]] pairs with values between 0 and 1" unless valid
      raise ArgumentError, "gradient stops must be in order" unless stops.each_cons(2).all? { |left, right| left[0] <= right[0] }

      @kind, @coordinates = kind, coordinates.freeze
      @stops = stops.map { |position, color| [position.to_f, color.map(&:to_f).freeze].freeze }.freeze
      freeze
    end

    # The shading dictionary, whose function joins one interpolation per pair of stops.
    def shading
      points = [[0.0, stops.first.last], *stops, [1.0, stops.last.last]]
      segments = points.each_cons(2).reject { |left, right| left.first == right.first }
      functions = segments.map do |(_, from), (_, to)|
        "<< /FunctionType 2 /Domain [0 1] /C0 #{array(from)} /C1 #{array(to)} /N 1 >>"
      end
      "<< /ShadingType #{kind == :linear ? 2 : 3} /ColorSpace /DeviceRGB /Coords #{array(coordinates)} /Extend [true true] " \
        "/Function << /FunctionType 3 /Domain [0 1] /Functions [#{functions.join(' ')}] " \
        "/Bounds #{array(segments.drop(1).map { |left, _| left.first })} /Encode [#{(['0 1'] * segments.length).join(' ')}] >> >>"
    end

    private

    def array(values) = "[#{values.map { |value| PDF::Encoding.number(value) }.join(' ')}]"
  end
end
