# frozen_string_literal: true

require "tmpdir"

module Gamba
  module Prawn
    class Document
      # A document written while it is built: each page goes out, its content compressed, once the next one starts,
      # and its content is released. What only the end knows (fonts, which are subset, the page tree, the outline,
      # PDF/A's metadata, the cross-reference stream) comes last, with the headers and footers that show the page
      # total, each drawn in a form XObject its page shows. Gamba.document(to:) writes this way.
      #
      # A written page cannot be drawn on again, so what needs one is refused, and says why: going back to it
      # (go_to_page, float across a page break, delete_page), a repeater or number_pages reaching it, signing,
      # encryption and tagged PDF.
      module Streaming
        # Page dictionaries are packed this many at a time in an object stream of their own.
        PACKED_PAGES = 64
        # Words measured are remembered up to this many per font and size, then forgotten: a page's words are often
        # new ones (names, amounts, dates). A tenth of this forgot so often that measuring again cost 15% with YJIT.
        MEASURED_WORDS = 32_768
        TEXT_STATE_VARIABLES = PDF::Core::GraphicState::DEFAULT_TEXT_STATE.keys.map { :"@#{_1}" }.freeze

        def streaming?
          !@stream.nil?
        end

        # The path a destination names, as Gamba::Document#write takes one: a String, a Pathname, or anything else
        # answering to_path but not write; nil for anything else.
        def self.file_name(destination)
          return destination if destination.is_a?(String)
          return destination.to_path if (defined?(::Pathname) && destination.is_a?(::Pathname)) || (destination.respond_to?(:to_path) && !destination.respond_to?(:write))

          nil
        end

        # Whether destination takes the file in pieces, as Gamba::Document#write gives them: an IO, a wrapper answering
        # to_io, or anything that appends, answering write and << but not to_path (a socket, a Rack 3 stream).
        def self.appends?(destination)
          destination.respond_to?(:write) && (destination.is_a?(IO) || destination.respond_to?(:to_io) || (destination.respond_to?(:<<) && !destination.respond_to?(:to_path)))
        end

        # The file a file name gets. A new file, or a regular one with a single name, which this process owns and may
        # write, in a directory that takes a new file: a new file next to it, unreadable to others, renamed over it
        # once complete, so that an error while writing, which may last as long as building the document does,
        # leaves path as it was; the file then keeps an existing file's permissions, and a new one gets the umask's.
        # Anything else (a FIFO, a device, a file with other names, a symbolic link to no file) is written in place,
        # as Gamba::Document#write writes it, and keeps what was written when the document stops.
        class ReplacingFile
          attr_reader :file

          def initialize(path)
            # Absolute: the document may close after the working directory changed.
            path = File.expand_path(path)
            path = File.realpath(path) if File.symlink?(path) && File.exist?(path)
            stat = File.lstat(path) if File.exist?(path) || File.symlink?(path)
            replaceable = (stat.nil? || (stat.file? && stat.nlink == 1 && stat.owned? && stat.writable?)) && File.writable?(File.dirname(path))
            unless replaceable
              @file = File.open(path, "wb")
              return
            end

            @path = path
            # A new file's mode is the umask's, which the system applies: read here, rather than from File.umask,
            # which sets the process's umask to 0 for a moment, a moment in which another thread's new file is
            # world-writable.
            @temporary = Dir::Tmpname.create([".gamba.", ".tmp"], File.dirname(path)) do |name|
              @file = File.open(name, File::WRONLY | File::CREAT | File::EXCL | File::BINARY, 0o666)
            end
            @mode = (stat || @file.stat).mode & 0o7777
            @file.chmod(0o600)
          end

          # Closes the file, and renames it over path when it was written next to it. A path rename cannot replace,
          # a mount point, gets the file copied in place.
          def commit
            file.close
            return unless @temporary

            File.chmod(@mode, @temporary)
            begin
              File.rename(@temporary, @path)
            rescue Errno::EXDEV, Errno::EBUSY
              File.open(@path, "wb") { IO.copy_stream(@temporary, _1) }
              File.delete(@temporary)
            end
          end

          # Removes the file unless committed; the error that stopped the document stands, not one closing raises.
          def discard
            begin
              file.close unless file.closed?
            rescue IOError, SystemCallError
              nil
            end
          ensure
            File.delete(@temporary) if @temporary && File.exist?(@temporary)
          end
        end
        private_constant :ReplacingFile

        private

        Stream = Struct.new(:writer, :io, :file, :written_pages, :written_objects, :packed, :until_total, :total_known, :repeating_written, :held)

        # Opens destination, a file name or an IO, told apart as Gamba::Document#write tells them (see
        # Streaming.file_name), and writes the header. A file name gets its file as ReplacingFile writes it.
        def stream_to(destination)
          refuse_streaming("a tagged PDF (pdf: :ua) writes its structure tree from every page's marked content") if tagged?

          path = Streaming.file_name(destination)
          unless path || Streaming.appends?(destination)
            raise ArgumentError, "to: takes a file name or an IO, anything that appends what it is given (answering write and <<), " \
              "such as a File, a socket or a Rack stream: #{destination.class} may keep only the last of the many pieces it would be given"
          end

          file = ReplacingFile.new(path) if path
          begin
            io = file ? file.file : destination
            version = pdf_a? ? 1.7 : @version
            writer = PDF::Core::Writer.new(objects: @objects, root: @root, info: @info, version:, trailer: @trailer, identified: pdf_a?, streaming: true)
            writer.start(io)
          rescue
            file&.discard
            raise
          end
          @stream = Stream.new(writer:, io:, file:, written_pages: 0, written_objects: 0, packed: [], until_total: {}, total_known: false, repeating_written: false, held: {})
        end

        # Every page but the current one is final: each is finished as render finishes it, written, and released.
        def write_finished_pages
          current = page_number
          return if current - 1 <= @stream.written_pages

          y_on_current = y
          ((@stream.written_pages + 1)...current).each { write_page(_1) }
          go_to_page(current)
          self.y = y_on_current
        end

        def write_page(number)
          go_to_page(number)
          close_open_blocks_on_page
          run_repeaters_on(number, written: true)
          close_graphics_states
          page.finalize
          @stream.written_pages = number
          @stream.packed << page.dictionary unless @stream.held.key?(number)
          @stream.writer.write_finished([page.content, *new_images], [], nil)
          page.content.data = nil
          page.stack = []
          @font_metric_cache&.trim(MEASURED_WORDS)
          pack_page_dictionaries if @stream.packed.size >= PACKED_PAGES
        end

        # Repeaters draw as render draws them, once every block of the document has ended: within the margin box
        # from its top, with no indent, in the default text state, whatever bounds, indent or text state block the
        # page broke in. Render draws them in the font the document ends in, unknown here: each draws in the font in
        # effect where it was declared. On a page written before the last, the page count is unknown: reading it
        # raises (see page_count).
        def run_repeaters_on(number, written: false)
          bounds = @bounding_box
          margin_box = @margin_box
          text_state = TEXT_STATE_VARIABLES.map { instance_variable_get(_1) }
          TEXT_STATE_VARIABLES.each { instance_variable_set(_1, nil) }
          resume_text_state
          @margin_box = nil
          generate_margin_box
          @bounding_box = @margin_box
          @y = @margin_box.absolute_top
          @stream.repeating_written = written
          repeaters.each do |repeater|
            save_font do
              set_font(*repeater.font_settings)
              repeater.run(number)
            end
          end
        ensure
          @stream.repeating_written = false
          @bounding_box = bounds
          @margin_box = margin_box
          TEXT_STATE_VARIABLES.zip(text_state) { instance_variable_set(_1, _2) } if text_state
        end

        # Images are final once made: they go out with the first page drawing them.
        # Drawn again, an image needs only its size: its pixels go once it is written.
        def new_images
          images = @objects[@stream.written_objects..].select { _1.stream? && _1.data.is_a?(Hash) && _1.data[:Subtype] == :Image }
          @stream.written_objects = @objects.size
          unless images.empty? || @image_registry.nil?
            written = images.to_h { [_1, true] }.compare_by_identity
            @image_registry.each_value { _1[:info].release_data if written[_1[:obj]] && _1[:info].respond_to?(:release_data) }
          end
          images
        end

        def pack_page_dictionaries
          @stream.writer.write_finished([], @stream.packed, ref!(nil))
          @stream.packed = []
        end

        # The page total, once the document closes; nil while pages are written.
        def known_page_total
          page_count if @stream.is_a?(Stream) && @stream.total_known
        end

        # What a block draws on this page needs the page total: the page shows a form XObject, which the block
        # draws into once the document closes, from state, the graphic state the page is in here, which the form
        # inherits. A drawer, a header or a footer, gives the same block and state on every page: only the number of
        # each page and of its form are kept for it, and the form is made at the end. The page dictionary waits too,
        # small, for the links the block makes.
        def draw_when_total_known(drawer, state, &block)
          name = "Total#{(@stream.until_total.keys.index(drawer) || @stream.until_total.size) + 1}"
          pages_and_forms = (@stream.until_total[drawer] ||= [state, block, []]).last
          form = ref!(nil)
          page.xobjects[name] = form
          add_content("/#{name} Do")
          pages_and_forms.push(page_number, form.identifier)
          @stream.held[page_number] = true
        end

        # Each form a written page shows, drawn on that page's geometry now that the total is known, and written; the
        # links drawn in it go to the page, where viewers look for them.
        def draw_page_totals
          @stream.total_known = true
          return if @stream.until_total.empty?

          @stream.until_total.each_value do |state, block, pages_and_forms|
            pages_and_forms.each_slice(2) do |number, identifier|
              @page_number = number
              @page = pages[number - 1]
              @margin_box = nil
              generate_margin_box
              _left, _bottom, width, height = page.dimensions
              form = @objects[identifier - 1]
              form.data = {Type: :XObject, Subtype: :Form, BBox: [0, 0, width, height]}
              form.empty_stream = true
              page.stamp_stream(form, frozen: false) { save_graphics_state(state, &block) }
              annotations = form.data.delete(:Annots)
              if annotations
                # A widget names the page it is on, which the form stood for while it was drawn.
                annotations.each { _1.data[:P] = page.dictionary if _1.data.is_a?(Hash) && _1.data.key?(:P) }
                (page.dictionary.data[:Annots] ||= []).concat(annotations)
              end
              @stream.writer.write_finished([form], [], nil)
              form.data = nil
            end
          end
          # The last page may be written: once a trailing page is deleted, every page left is.
          if written_page?(page_count)
            @page_number = page_count
            @page = pages.last
          else
            go_to_page(page_count)
          end
        end

        # Blocks still open on a page being written began there or before, and end on a later page: as at render,
        # once they have ended, what is drawn on the page from here is drawn outside them, with the settings in
        # effect before them.
        def close_open_blocks_on_page
          closed = nil
          while (state = page.stack.last)&.save
            closed = state
            page.content_stream << "Q\n"
            page.stack.pop
          end
          return unless closed

          graphic_state
          resume_graphic_settings(closed.save.restored_to || closed.save.previous)
        end

        # The pages left, then what only the end knows, then the cross-reference stream; a file name gets its file.
        def close_stream
          raise ArgumentError, "the document is not being written: Gamba.document(to:) writes it" unless streaming?
          raise ArgumentError, "the document was abandoned: nothing more is written" if @stream == :abandoned
          raise ArgumentError, "the document is closed already: it is written" unless @stream.is_a?(Stream)

          draw_page_totals
          @gamba_watermark&.fill_stamps(self)
          ((@stream.written_pages + 1)..page_count).each do |number|
            go_to_page(number)
            close_restored_graphics_states
            run_repeaters_on(number)
          end
          finalize_document(@stream.written_pages)
          @stream.writer.finish(version: @version)
          if @stream.file
            @stream.file.commit
          elsif @stream.io.respond_to?(:flush)
            @stream.io.flush
          end
          @stream = :closed
          self
        end

        # A document that raised while being built: its temporary file goes, the file it was to replace stays.
        def abandon_stream
          return unless @stream.is_a?(Stream)

          stream = @stream
          @stream = :abandoned
          stream.file&.discard
        end

        def stream_open?
          @stream.is_a?(Stream)
        end

        def written_page?(number)
          @stream.is_a?(Stream) && number.between?(1, @stream.written_pages)
        end

        # A number below 1 counts from the end, as go_to_page takes it.
        def refuse_written_page(number, what)
          number = ((number - 1) % page_count) + 1 if number < 1
          return unless written_page?(number)

          raise Errors::PageWritten, "#{what} page #{number}, which is written already: a document written as it is built " \
            "(Gamba.document(to:)) writes each page once the next one starts"
        end

        def refuse_streaming(reason)
          raise ArgumentError, "this document cannot be written as it is built (Gamba.document(to:)): #{reason}. Build it, then write it with write"
        end

        def refuse_when_streaming(what, reason = "its pages are written as it is built, and it is complete once closed")
          return unless streaming?

          raise ArgumentError, "#{what} cannot be used on a document written as it is built (Gamba.document(to:)): #{reason}"
        end
      end
    end
  end
end
