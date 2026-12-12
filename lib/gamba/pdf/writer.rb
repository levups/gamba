# frozen_string_literal: true

require "digest/md5"
require "stringio"
require "zlib"

module Gamba
  module PDF
    module Core
      # Writes a PDF 1.5 file: streams compressed, every other object but an encrypted document's catalog and encryption
      # dictionary packed into one compressed object stream, and a compressed cross-reference stream instead of the xref
      # table (ISO 32000-1 §7.5.7, §7.5.8).
      class Writer
        MINIMUM_VERSION = 1.5
        BINARY_MARKER = "%\xE2\xE3\xCF\xD3\n".b

        def self.call(...)
          new(...).call
        end

        # unpacked: objects written outside the object stream, such as a signature whose bytes are patched once the file
        # is written.
        # streaming: the document is written while it is built (see #start), its objects not all known yet.
        def initialize(objects:, root:, info:, version:, trailer: {}, encryption: nil, identified: false, unpacked: [], streaming: false)
          raise ArgumentError, "an encrypted document is written once whole: its keys hash the file identifier" if streaming && encryption

          @objects = objects
          @unpacked = unpacked
          @root = root
          @info = info
          @version = [version, MINIMUM_VERSION].max
          @trailer = trailer
          @identified_at_finish = streaming && identified
          # document_digest serializes every object.
          @serialized = encryption || identified
          return if streaming || !@serialized

          file_identifier = PDF::Core::ByteString.new(document_digest(encryption&.identifier_secret))
          @trailer = trailer.merge(ID: [file_identifier, file_identifier])
          return unless encryption

          @encryption = encryption
          @encryption_key = encryption.key(file_identifier)
          # An object of its own, in clear and outside the object stream (ISO 32000-1 §7.5.7): a direct dictionary in
          # the cross-reference stream is an object veraPDF tries to decrypt, warning on each of its strings.
          @encryption_reference = PDF::Core::Reference.new(objects.size + 1, encryption.dictionary(file_identifier))
          @trailer[:Encrypt] = @encryption_reference
        end

        # Returns the file's bytes, or writes them in pieces to destination, anything answering write (a File, a socket,
        # a Rack stream), and returns the size written: each stream goes out as soon as it is compressed, and the file is
        # never held whole in memory. Offsets are counted, since a pipe or a socket has no position. Every object is
        # serialized first (see prepare), so that one which cannot be leaves the destination as it was.
        def call(destination = nil)
          prepare unless @location_by_identifier
          @destination = destination || StringIO.new(+"".b)
          @offset = 0
          emit("%PDF-#{version}\n".b << BINARY_MARKER)
          @stream_objects.each do |reference|
            @location_by_identifier[reference.identifier] = [1, @offset]
            emit_indirect_stream(reference.identifier, reference.data, reference.stream, compressed: !reference.uncompressed)
          end
          @loose.each do |identifier, bytes|
            @location_by_identifier[identifier] = [1, @offset]
            emit(bytes)
          end
          if @object_stream
            @location_by_identifier[@object_stream_identifier] = [1, @offset]
            emit_indirect_stream(@object_stream_identifier, *@object_stream)
          end

          cross_reference_identifier = @object_stream_identifier + 1
          @location_by_identifier[cross_reference_identifier] = [1, @offset]
          emit_cross_reference_stream(cross_reference_identifier, @location_by_identifier)
          destination ? @offset : @destination.string
        end

        # A document written while it is built: start writes the header to destination, an IO, write_finished the
        # objects nothing will change again, as pages end, and finish the rest, then the cross-reference stream. The
        # file identifier, which a PDF/A or a PDF/UA file has, is then a digest of the bytes written before it; an
        # encrypted or signed document, which needs the whole file first, is never written this way.
        def start(destination)
          @destination = destination
          @offset = 0
          @location_by_identifier = {}
          @digest = Digest::MD5.new if @identified_at_finish
          emit("%PDF-#{version}\n".b << BINARY_MARKER)
          self
        end

        # Streams are written one by one and their bytes released; the other objects are packed in the object stream
        # given, a reference made for it among the document's objects, and released.
        def write_finished(streams, packed, object_stream)
          streams.each do |reference|
            @location_by_identifier[reference.identifier] = [1, @offset]
            emit_indirect_stream(reference.identifier, reference.data, reference.stream, compressed: !reference.uncompressed)
            reference.stream = nil
          end
          return if packed.empty?

          @location_by_identifier[object_stream.identifier] = [1, @offset]
          emit_indirect_stream(object_stream.identifier, *object_stream(object_stream.identifier, packed, @location_by_identifier))
          packed.each { _1.data = nil }
        end

        # Writes the objects not written yet, then the cross-reference stream, and returns the size written. version,
        # when given, is the one the document came to need after the header was written, which the catalog then states
        # (ISO 32000-1 §7.7.2).
        def finish(version: nil)
          if version && version > self.version
            root.data[:Version] = :"#{version}"
            @version = version
          end
          location_by_identifier = @location_by_identifier
          stream_objects, packed_objects = objects.reject { location_by_identifier.key?(_1.identifier) }.partition(&:stream?)
          stream_objects.each do |reference|
            location_by_identifier[reference.identifier] = [1, @offset]
            emit_indirect_stream(reference.identifier, reference.data, reference.stream, compressed: !reference.uncompressed)
          end
          object_stream_identifier = objects.size + 1
          unless packed_objects.empty?
            location_by_identifier[object_stream_identifier] = [1, @offset]
            emit_indirect_stream(object_stream_identifier, *object_stream(object_stream_identifier, packed_objects, location_by_identifier))
          end

          cross_reference_identifier = object_stream_identifier + 1
          location_by_identifier[cross_reference_identifier] = [1, @offset]
          if @digest
            file_identifier = PDF::Core::ByteString.new(@digest.digest)
            @trailer = trailer.merge(ID: [file_identifier, file_identifier])
          end
          emit_cross_reference_stream(cross_reference_identifier, location_by_identifier)
          @offset
        end

        # Serializes every object, the only step that can fail on a document's content, so that call can open its
        # destination afterwards: an error then leaves a file as it was, and a Rack stream gets no start of a PDF.
        # Returns the writer.
        def prepare
          @location_by_identifier = {}
          @stream_objects, packed_objects = objects.partition(&:stream?)
          # 2026-11, macOS 27.2: Apple's PDFKit and Core Graphics (Preview, Safari, Quick Look) open no encrypted file
          # whose catalog is in an object stream.
          loose = @encryption_key ? {root => encrypted_strings(root.data, root.identifier), @encryption_reference => @encryption_reference.data} : {}
          @unpacked.each { loose[_1] = unpacked_data(_1) }
          packed_objects -= loose.keys
          @loose = loose.map { |reference, data| [reference.identifier, "#{reference.identifier} 0 obj\n#{PDF::Core.serialize(data)}\nendobj\n"] }
          @object_stream_identifier = objects.size + (@encryption_reference ? 2 : 1)
          @object_stream = object_stream(@object_stream_identifier, packed_objects, @location_by_identifier) unless packed_objects.empty?
          @stream_objects.each do |reference|
            raise TypeError, "object #{reference.identifier} has bytes, so its value is a dictionary: a Hash, not #{reference.data.class}" unless reference.data.is_a?(Hash)
            raise TypeError, "the bytes of object #{reference.identifier} are a String, not #{reference.stream.class}" unless reference.stream.is_a?(String)

            PDF::Core.serialize(reference.data) unless @serialized
          end
          PDF::Core.serialize(trailer)
          self
        end

        private

        attr_reader :objects, :root, :info, :version, :trailer

        # A file identifier derived from the document's content, so the same document always gets the same one; an
        # encrypted document's mixes in a secret: its passwords under RC4, a random one under AES-256.
        def document_digest(secret)
          digest = Digest::MD5.new
          digest << secret if secret
          objects.each do |reference|
            digest << PDF::Core.serialize(reference.data)
            digest << reference.stream if reference.stream?
          end
          digest.digest
        end

        # Outside an object stream, each string is encrypted on its own (ISO 32000-1 §7.6.2).
        def encrypted_strings(value, identifier)
          case value
          when Hash then value.transform_values { encrypted_strings(_1, identifier) }
          when Array then value.map { encrypted_strings(_1, identifier) }
          when PDF::Core::Serializable then encrypted_strings(value.to_hash, identifier)
          when Time, String then PDF::Core::ByteString.new(encrypt(PDF::Core.string_bytes(value), identifier))
          else value
          end
        end

        # An unpacked object's strings are encrypted on their own, but a signature's Contents, which ISO 32000-1 §7.6.2
        # leaves in clear: the signature is patched into it once the file is written.
        def unpacked_data(reference)
          return reference.data unless @encryption_key && reference.data.is_a?(Hash)

          encrypted = encrypted_strings(reference.data, reference.identifier)
          (reference.data[:Type] == :Sig) ? encrypted.merge(Contents: reference.data[:Contents]) : encrypted
        end

        def encrypt(bytes, identifier)
          @encryption.encrypt(bytes, @encryption_key, identifier)
        end

        # Every piece binary, so that a Rack body or anything else joining them can: an XMP stream is UTF-8.
        def emit(bytes)
          @offset += bytes.bytesize
          @digest&.update(bytes)
          @destination.write((bytes.encoding == Encoding::BINARY) ? bytes : bytes.b)
        end

        # Streams and the strings of their dictionary are encrypted, the stream once compressed; the cross-reference
        # stream never is (ISO 32000-1 §7.5.8.4).
        def emit_indirect_stream(identifier, dictionary, bytes, encrypted: true, compressed: true)
          compressed &&= dictionary[:Filter].nil?
          bytes = Zlib::Deflate.deflate(bytes) if compressed
          if @encryption_key && encrypted
            bytes = encrypt(bytes, identifier)
            dictionary = encrypted_strings(dictionary, identifier)
          elsif !compressed
            # The document's own bytes, a JPEG as it is: a copy goes out, which the destination may keep or clear.
            bytes = bytes.dup
          end
          dictionary = dictionary.merge(Length: bytes.bytesize)
          dictionary[:Filter] = :FlateDecode if compressed
          emit("#{identifier} 0 obj\n#{PDF::Core.serialize(dictionary)}\nstream\n")
          emit(bytes)
          emit("\nendstream\nendobj\n")
        end

        # The object stream's dictionary and contents, each reference located in it.
        def object_stream(identifier, references, location_by_identifier)
          offsets = +""
          body = +""
          references.each_with_index do |reference, index|
            location_by_identifier[reference.identifier] = [2, identifier, index]
            offsets << "#{reference.identifier} #{body.bytesize} "
            body << PDF::Core.serialize(reference.data) << "\n"
          end
          [{Type: :ObjStm, N: references.size, First: offsets.bytesize}, offsets << body]
        end

        # Each row is one byte of type, then the offset or the object stream, then the generation or the index.
        def emit_cross_reference_stream(identifier, location_by_identifier)
          size = identifier + 1
          offset_width = [(location_by_identifier.values.map { _1[1] }.max.bit_length + 7) / 8, 1].max
          rows = (+"\x00".b) << ("\x00" * offset_width).b << "\xFF\xFF".b
          (1...size).each do |object_identifier|
            type, field, generation_or_index = location_by_identifier.fetch(object_identifier)
            rows << type.chr << [field].pack("Q>").byteslice(8 - offset_width, offset_width) << [generation_or_index.to_i].pack("n")
          end
          dictionary = {Type: :XRef, Size: size, W: [1, offset_width, 2], Root: root, Info: info}.merge(trailer)
          emit_indirect_stream(identifier, dictionary, rows, encrypted: false)
          emit("startxref\n#{location_by_identifier.fetch(identifier)[1]}\n%%EOF\n")
        end
      end
    end
  end
end
