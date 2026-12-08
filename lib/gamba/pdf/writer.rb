# frozen_string_literal: true

require "digest/md5"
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
          return if streaming || !(encryption || identified)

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
        # a Rack stream), and returns it: each stream goes out as soon as it is compressed, and the file is never held
        # whole in memory.
        def call(destination = nil)
          start(destination)
          finish
          destination || @output
        end

        # A document written while it is built: start writes the header, write_finished the objects nothing will change
        # again, as pages end, and finish the rest, then the cross-reference stream. The file identifier, which a
        # PDF/A or a PDF/UA file has, is then a digest of the bytes written before it; an encrypted document, whose
        # keys need it first, is never written this way.
        def start(destination)
          @destination = destination
          @output = destination ? nil : +"".b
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
          emit_object_stream(object_stream.identifier, packed, @location_by_identifier)
          packed.each { _1.data = nil }
        end

        # Writes the objects not written yet, then the cross-reference stream. version, when given, is the one the
        # document came to need after the header was written, which the catalog then states (ISO 32000-1 §7.7.2).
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

          # 2026-11, macOS 27.2: Apple's PDFKit and Core Graphics (Preview, Safari, Quick Look) open no encrypted file
          # whose catalog is in an object stream.
          if @encryption_key
            packed_objects.delete(root)
            location_by_identifier[root.identifier] = [1, @offset]
            emit("#{root.identifier} 0 obj\n#{PDF::Core.serialize(encrypted_strings(root.data, root.identifier))}\nendobj\n")
            location_by_identifier[@encryption_reference.identifier] = [1, @offset]
            emit("#{@encryption_reference.identifier} 0 obj\n#{PDF::Core.serialize(@encryption_reference.data)}\nendobj\n")
          end

          @unpacked.each do |reference|
            packed_objects.delete(reference)
            location_by_identifier[reference.identifier] = [1, @offset]
            emit("#{reference.identifier} 0 obj\n#{PDF::Core.serialize(unpacked_data(reference))}\nendobj\n")
          end

          object_stream_identifier = objects.size + (@encryption_reference ? 2 : 1)
          unless packed_objects.empty?
            location_by_identifier[object_stream_identifier] = [1, @offset]
            emit_object_stream(object_stream_identifier, packed_objects, location_by_identifier)
          end

          cross_reference_identifier = object_stream_identifier + 1
          location_by_identifier[cross_reference_identifier] = [1, @offset]
          if @digest
            file_identifier = PDF::Core::ByteString.new(@digest.digest)
            @trailer = trailer.merge(ID: [file_identifier, file_identifier])
          end
          emit_cross_reference_stream(cross_reference_identifier, location_by_identifier)
          @destination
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

        def emit(bytes)
          @offset += bytes.bytesize
          @digest&.update(bytes)
          @destination ? @destination.write(bytes) : @output << bytes
        end

        # Streams and the strings of their dictionary are encrypted, the stream once compressed; the cross-reference
        # stream never is (ISO 32000-1 §7.5.8.4).
        def emit_indirect_stream(identifier, dictionary, bytes, encrypted: true, compressed: true)
          compressed &&= dictionary[:Filter].nil?
          bytes = Zlib::Deflate.deflate(bytes) if compressed
          if @encryption_key && encrypted
            bytes = encrypt(bytes, identifier)
            dictionary = encrypted_strings(dictionary, identifier)
          end
          dictionary = dictionary.merge(Length: bytes.bytesize)
          dictionary[:Filter] = :FlateDecode if compressed
          emit("#{identifier} 0 obj\n#{PDF::Core.serialize(dictionary)}\nstream\n".b)
          emit((bytes.encoding == Encoding::BINARY) ? bytes : bytes.b)
          emit("\nendstream\nendobj\n".b)
        end

        def emit_object_stream(identifier, references, location_by_identifier)
          offsets = +""
          body = +""
          references.each_with_index do |reference, index|
            location_by_identifier[reference.identifier] = [2, identifier, index]
            offsets << "#{reference.identifier} #{body.bytesize} "
            body << PDF::Core.serialize(reference.data) << "\n"
          end
          dictionary = {Type: :ObjStm, N: references.size, First: offsets.bytesize}
          emit_indirect_stream(identifier, dictionary, offsets << body)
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
