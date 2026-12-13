# frozen_string_literal: true

require "digest"
require "openssl"
require "securerandom"

module Gamba
  module PDF
    module Core
      # The standard security handler opened with a user or owner password, the empty user password by default, as
      # viewers open a file that has only an owner password: RC4 (revisions 2 to 4), AES-128 (4) and AES-256 (5, 6).
      # ISO 32000-1 §7.6, ISO 32000-2 §7.6.4. It encrypts with the file's key what an incremental update appends.
      class Decryption
        PADDING = Prawn::Document::Security::PASSWORD_PADDING
        IDENTITY = Name.new(value: "Identity")
        AES_128 = Name.new(value: "AESV2")
        AES_256 = Name.new(value: "AESV3")
        RC4 = Name.new(value: "V2")
        STANDARD = Name.new(value: "Standard")
        TYPE_XREF = Name.new(value: "XRef")
        TYPE_METADATA = Name.new(value: "Metadata")
        NONE = Name.new(value: "None")
        # Bit 6, modify annotations, and from revision 3 on bit 9, fill in form fields, signature fields among them
        # (ISO 32000-1 table 22).
        MODIFY_ANNOTATIONS = 1 << 5
        FILL_FORMS = 1 << 8
        # The most bytes of a password revisions 5 and 6 hash.
        MAX_UTF8_PASSWORD_BYTES = 127

        def initialize(dictionary, file_identifier, dictionary_number, password = "")
          raise Prawn::Errors::EncryptedPDF, "Unsupported security handler #{dictionary[:Filter].inspect}" unless dictionary[:Filter] == STANDARD

          @dictionary_number = dictionary_number
          @revision = Reader.integer(dictionary[:R])
          @permissions = Reader.integer(dictionary[:P])
          @encrypt_metadata = dictionary[:EncryptMetadata] != false
          @stream_method, @string_method = methods_for(dictionary)
          @password = password.to_s
          @key = (@revision >= 5) ? aes_256_key(dictionary) : rc4_era_key(dictionary, file_identifier)
        end

        # Whether the file lets a signature field be added: opened with its owner password, its permissions do not apply.
        def permits_signing?
          @owner || @permissions.anybits?((@revision >= 3) ? MODIFY_ANNOTATIONS | FILL_FORMS : MODIFY_ANNOTATIONS)
        end

        # The strings of an object an update appends, encrypted for its number as the file's own are (ISO 32000-1 §7.6.2).
        def encrypt_strings(value, number, generation)
          case value
          when Hash then value.transform_values { encrypt_strings(_1, number, generation) }
          when Array then value.map { encrypt_strings(_1, number, generation) }
          when Time, String then ByteString.new(encrypt_bytes(Core.string_bytes(value), @string_method, number, generation))
          else value
          end
        end

        def encrypt_stream(bytes, number, generation)
          encrypt_bytes(bytes, @stream_method, number, generation)
        end

        def decrypt(value, number, generation)
          return value if number == @dictionary_number

          case value
          when Reader::Stream
            return value if value.dictionary[:Type] == TYPE_XREF
            data = (value.dictionary[:Type] == TYPE_METADATA && !@encrypt_metadata) ? value.data : decrypt_bytes(value.data, @stream_method, number, generation)
            Reader::Stream.new(dictionary: decrypt_strings(value.dictionary, number, generation), data:)
          else decrypt_strings(value, number, generation)
          end
        end

        private

        def methods_for(dictionary)
          case Reader.integer(dictionary[:V])
          when 1, 2 then [:rc4, :rc4]
          when 4, 5
            filters = dictionary[:CF].is_a?(Hash) ? dictionary[:CF] : {}
            [dictionary[:StmF], dictionary[:StrF]].map do |name|
              next :identity if name.nil? || name == IDENTITY

              filter = filters[name.value.to_sym]
              method = filter[:CFM] if filter.is_a?(Hash)
              case method
              when RC4 then :rc4
              when AES_128 then :aes_128
              when AES_256 then :aes_256
              when nil, NONE then :identity
              else raise Prawn::Errors::EncryptedPDF, "Unsupported crypt filter #{method.inspect}"
              end
            end
          else raise Prawn::Errors::EncryptedPDF, "Unsupported encryption version #{dictionary[:V].inspect}"
          end
        end

        def decrypt_strings(value, number, generation)
          case value
          when ByteString then ByteString.new(decrypt_bytes(value, @string_method, number, generation))
          when Array then value.map { decrypt_strings(_1, number, generation) }
          when Hash then value.transform_values { decrypt_strings(_1, number, generation) }
          else value
          end
        end

        def decrypt_bytes(bytes, method, number, generation)
          case method
          when :identity then bytes
          when :rc4 then Prawn::Document::Arcfour.new(object_key(number, generation, false)).encrypt(bytes)
          when :aes_128 then aes_cbc("aes-128-cbc", object_key(number, generation, true), bytes)
          when :aes_256 then aes_cbc("aes-256-cbc", @key, bytes)
          end
        end

        def object_key(number, generation, aes)
          return @key if @revision >= 5

          Prawn::Document::Security.object_key(@key, number, generation, aes ? "sAlT" : nil)
        end

        # The first 16 bytes are the initialization vector. The PKCS#7 padding is stripped by hand, as OpenSSL checks
        # it, so that a wrong one keeps the bytes as decrypted instead of failing.
        def aes_cbc(cipher_name, key, bytes)
          return "".b if bytes.bytesize < 32

          cipher = OpenSSL::Cipher.new(cipher_name).decrypt
          cipher.key = key
          cipher.iv = bytes.byteslice(0, 16)
          cipher.padding = 0
          plain = cipher.update(bytes.byteslice(16, (bytes.bytesize - 16) / 16 * 16)) << cipher.final
          padding = plain.getbyte(-1)
          plain.bytesplice(plain.bytesize - padding, padding, "") if padding.between?(1, 16) && (1..padding).all? { plain.getbyte(-_1) == padding }
          plain
        rescue ArgumentError, OpenSSL::Cipher::CipherError => error
          raise Prawn::Errors::MalformedPDF, "Cannot decrypt: #{error.message}"
        end

        # The bytes in AES-CBC after a random initialization vector, PKCS#7 padded.
        def aes_cbc_encrypt(cipher_name, key, bytes)
          iv = SecureRandom.bytes(16)
          cipher = OpenSSL::Cipher.new(cipher_name).encrypt
          cipher.key = key
          cipher.iv = iv
          iv << cipher.update(bytes) << cipher.final
        end

        def encrypt_bytes(bytes, method, number, generation)
          case method
          when :identity then bytes
          when :rc4 then Prawn::Document::Arcfour.new(object_key(number, generation, false)).encrypt(bytes)
          when :aes_128 then aes_cbc_encrypt("aes-128-cbc", object_key(number, generation, true), bytes)
          when :aes_256 then aes_cbc_encrypt("aes-256-cbc", @key, bytes)
          end
        end

        # Algorithms 2, 4 and 5 with the password as the user's, then algorithm 7: as the owner's, it decrypts /O into
        # the user password.
        def rc4_era_key(dictionary, file_identifier)
          length = (@revision == 2) ? 5 : Reader.integer(dictionary[:Length], 40).clamp(40, 128) / 8
          length = 16 if @stream_method == :aes_128 || @string_method == :aes_128 || (@revision == 4 && dictionary[:Length].nil?)
          owner_entry = dictionary[:O].to_s.b.byteslice(0, 32)
          padded_password = Prawn::Document::Security.pad_password(@password)
          key = rc4_file_key(padded_password, owner_entry, length, file_identifier)
          return key if user_password_valid?(key, dictionary[:U].to_s.b, file_identifier)

          owner_key = Digest::MD5.digest(padded_password)
          50.times { owner_key = Digest::MD5.digest(owner_key) } if @revision >= 3
          owner_key = owner_key.byteslice(0, length)
          rounds = (@revision == 2) ? [0] : 19.downto(0)
          user_password = rounds.reduce(owner_entry) { |bytes, round| Prawn::Document::Arcfour.new(owner_key.bytes.map { _1 ^ round }.pack("C*")).encrypt(bytes) }
          key = rc4_file_key(user_password, owner_entry, length, file_identifier)
          raise Prawn::Errors::EncryptedPDF, wrong_password_message unless user_password_valid?(key, dictionary[:U].to_s.b, file_identifier)

          @owner = true
          key
        end

        def rc4_file_key(padded_password, owner_entry, length, file_identifier)
          seed = padded_password + owner_entry + [@permissions].pack("l<") + file_identifier
          seed << "\xFF\xFF\xFF\xFF".b if @revision >= 4 && !@encrypt_metadata
          key = Digest::MD5.digest(seed).byteslice(0, length)
          50.times { key = Digest::MD5.digest(key).byteslice(0, length) } if @revision >= 3
          key
        end

        def wrong_password_message
          @password.empty? ? "This PDF needs a password to open" : "The password given opens neither as the user nor as the owner of this PDF"
        end

        def user_password_valid?(key, user_entry, file_identifier)
          return Prawn::Document::Arcfour.new(key).encrypt(PADDING) == user_entry if @revision == 2

          hash = Prawn::Document::Arcfour.new(key).encrypt(Digest::MD5.digest(PADDING + file_identifier))
          1.upto(19) { |round| hash = Prawn::Document::Arcfour.new(key.bytes.map { _1 ^ round }.pack("C*")).encrypt(hash) }
          hash == user_entry.byteslice(0, 16)
        end

        # Algorithms 2.A and 2.B: the user entry validates the password, then its key salt unwraps /UE; or the owner
        # entry, keyed by the user one, validates it and unwraps /OE.
        def aes_256_key(dictionary)
          password = begin
            @password.encode(::Encoding::UTF_8).b.byteslice(0, MAX_UTF8_PASSWORD_BYTES)
          rescue ::EncodingError # bytes that are no text
            @password.b.byteslice(0, MAX_UTF8_PASSWORD_BYTES)
          end
          user_entry = dictionary[:U].to_s.b.byteslice(0, 48)
          owner_entry = dictionary[:O].to_s.b.byteslice(0, 48)
          raise Prawn::Errors::MalformedPDF, "Bad /U or /UE in the encryption dictionary" if user_entry.bytesize < 48 || dictionary[:UE].to_s.bytesize < 32

          if hash_2b(password, user_entry.byteslice(32, 8)) == user_entry.byteslice(0, 32)
            wrapping_key = hash_2b(password, user_entry.byteslice(40, 8))
            wrapped_key = dictionary[:UE]
          elsif owner_entry.bytesize == 48 && dictionary[:OE].to_s.bytesize >= 32 && hash_2b(password, owner_entry.byteslice(32, 8), user_entry) == owner_entry.byteslice(0, 32)
            @owner = true
            wrapping_key = hash_2b(password, owner_entry.byteslice(40, 8), user_entry)
            wrapped_key = dictionary[:OE]
          else
            raise Prawn::Errors::EncryptedPDF, wrong_password_message
          end
          cipher = OpenSSL::Cipher.new("aes-256-cbc").decrypt
          cipher.key = wrapping_key
          cipher.iv = "\x00".b * 16
          cipher.padding = 0
          cipher.update(wrapped_key.to_s.b.byteslice(0, 32)) + cipher.final
        end

        def hash_2b(password, salt, user_entry = "".b)
          (@revision == 5) ? Digest::SHA256.digest(password + salt + user_entry) : Prawn::Document::Security.hash_2b(password, salt, user_entry)
        end
      end
    end
  end
end
