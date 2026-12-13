# frozen_string_literal: true

module Gamba
  # Copies objects of a PDF written elsewhere into one being written, through the references a block makes: each
  # object once, those with the same content (references included) once in all, the rest when #finish is called.
  class Copier
    # References followed to tell whether two objects are the same: a chain deeper than this is copied unshared,
    # instead of overflowing the stack on a file that links its objects into a list as long as it likes.
    MAX_DESCRIBED_DEPTH = 32

    def self.annotation?(object)
      object.is_a?(Hash) && object.key?(:Rect)
    end

    # shared and identifiers carry what was written from earlier files, so that a font they all use is written once.
    def initialize(reader, shared: {}, identifiers: {}, &reference)
      @reader = reader
      @shared = shared
      @identifiers = identifiers
      @reference = reference
      @copies = {}
      @pending = []
      @content_identifiers = {}
      @description_depth = 0
    end

    # An object of the source written by the caller as `copy`, so that a link to it lands on that copy; never shared.
    def place(number, copy)
      @left_out&.delete(number)
      @copies[number] = copy
      @content_identifiers[number] = nil
    end

    # An object of the source not to copy, a page left out: a link to it becomes null. #place takes it back.
    def leave_out(number)
      @copies[number] = nil
      @left_out ||= {}
      @left_out[number] = true
    end

    # An object to leave out as #leave_out does if it is an annotation, told only once a link reaches it: telling
    # parses it, which the annotations of the pages left out, most of a split, never need.
    def leave_out_annotation(number)
      (@left_out ||= {})[number] ||= :annotation
    end

    # The value with each reference to the source replaced by one to its copy, written by #finish.
    def copy(value)
      case value
      when PDF::Core::Reader::Ref
        if @left_out && @copies[value.number].nil? && left_out?(value.number)
          @led_nowhere = true
          return nil
        end

        @copies[value.number] ||= begin
          identifier = content_identifier(value.number)
          identifier ? (@shared[identifier] ||= pending_copy(value.number)) : pending_copy(value.number)
        end
      when Hash, Array then copy_container(value)
      else value
      end
    end

    # Whether the copied dictionary's key, or array's index, was a link to an object left out rather than null in the
    # source.
    def led_nowhere?(container, key)
      @led_nowhere_keys&.[](container)&.key?(key) || false
    end

    def finish
      until @pending.empty?
        number, copy = @pending.pop
        value = @reader.object(number)
        if value.is_a?(PDF::Core::Reader::Stream)
          dictionary = value.dictionary.except(:Length)
          # The writer packs streams without bytes as plain objects: keep one byte of data instead.
          dictionary = dictionary.except(:Filter, :DecodeParms) if value.data.empty?
          copy.data = copy(dictionary)
          copy.stream = value.data.empty? ? +" " : +value.data
        else
          copy.data = copy(value)
        end
      end
    end

    private

    def left_out?(number)
      state = @left_out[number]
      return state unless state == :annotation

      @left_out[number] = Copier.annotation?(@reader.object(number))
    end

    # The keys or indices linking to an object left out are noted only for a dictionary or an array that had one, as
    # rare as pages left out.
    def copy_container(value)
      outer, @led_nowhere = @led_nowhere, false
      copied = value.is_a?(Hash) ? value.transform_values { copy(_1) } : value.map { copy(_1) }
      if @led_nowhere
        keys = (value.is_a?(Hash) ? value.each_key : value.each_index).select { value[_1].is_a?(PDF::Core::Reader::Ref) && copied[_1].nil? }.to_h { [_1, true] }
        (@led_nowhere_keys ||= {}.compare_by_identity)[copied] = keys unless keys.empty?
      end
      @led_nowhere = outer
      copied
    end

    def pending_copy(number)
      @reference.call(nil).tap { @pending << [number, _1] }
    end

    # Objects with the same content, references included, are written once: the fonts, images and glyph procedures a
    # carrier repeats on every label. Pages, and annotations (whose place is their own), are never shared.
    def content_identifier(number)
      return @content_identifiers[number] if @content_identifiers.key?(number)
      return nil if @description_depth >= MAX_DESCRIBED_DEPTH

      @content_identifiers[number] = nil # an object reached again while describing it stays unshared
      @description_depth += 1
      begin
        value = @reader.object(number)
        key = if value.is_a?(PDF::Core::Reader::Stream)
          description = describe(value.dictionary.except(:Length))
          [description, value.data] if description
        elsif !Copier.annotation?(value)
          describe(value)
        end
      ensure
        @description_depth -= 1
      end
      @content_identifiers[number] = key && (@identifiers[key] ||= @identifiers.size)
    end

    def describe(value, description = +"".b)
      case value
      when PDF::Core::Reader::Ref
        identifier = content_identifier(value.number)
        identifier && describe_unsigned(identifier, description << "R")
      when Hash
        description << "<<"
        value.each { |key, entry| describe(entry, description << PDF::Core::NAME_BY_SYMBOL[key] << " ") || (return nil) }
        description << ">>"
      when Array
        description << "["
        value.each { describe(_1, description) || (return nil) }
        description << "]"
      when Integer
        value.negative? ? description << value.inspect << " " : describe_unsigned(value, description << "i")
      when PDF::Core::ByteString then description << "(" << value.bytesize.to_s << ":" << value << ")"
      when PDF::Core::Name then description << PDF::Core.escape_name(value.value) << " "
      when PDF::Core::Real then description << value.source << " "
      else description << value.inspect << " "
      end
    end

    # In BER, whose last byte is the only one below 128, after a tag no other value starts with; byte by byte, as
    # Array#pack would allocate.
    def describe_unsigned(integer, description)
      shift = ((integer.bit_length - 1) / 7) * 7
      while shift.positive?
        description << (((integer >> shift) & 0x7F) | 0x80)
        shift -= 7
      end
      description << (integer & 0x7F)
    end
  end
end
