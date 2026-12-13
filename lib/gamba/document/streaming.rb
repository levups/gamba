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

        def gamba_streaming?
          !@gamba_stream.nil?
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
        # Anything else (a FIFO, a device, a file with other names, a symbolic link to no file) is written in place, as
        # Gamba::Document#write writes it, and keeps what was written when the document stops.
        class ReplacingFile
          attr_reader :file

          def initialize(path)
            # Absolute: the document may close after the working directory changed.
            path = File.absolute_path(path)
            path = File.realpath(path) if File.symlink?(path) && File.exist?(path)
            stat = File.lstat(path) if File.exist?(path) || File.symlink?(path)
            replaceable = (stat.nil? || (stat.file? && stat.nlink == 1 && stat.owned? && stat.writable?)) && File.writable?(File.dirname(path))
            unless replaceable
              @file = File.open(path, "wb")
              return
            end

            @path = path
            directory = File.dirname(path)
            @mode = stat ? stat.mode & 0o7777 : ReplacingFile.new_file_mode(directory)
            # Readable by its owner only from the start: another user who opened it could keep it open and read the
            # document as it is written. The file renamed gets the mode path had, or a new file's.
            @temporary = Dir::Tmpname.create([".gamba.", ".tmp"], directory) do |name|
              @file = File.open(name, File::WRONLY | File::CREAT | File::EXCL | File::BINARY, 0o600)
            end
            @stat = stat
            keep_group(stat) if stat
          end

          # The file replaced keeps its group, which decides who reads it; a group this process or the file system cannot
          # give the new file gets it copied in place at close, as a mount point does.
          private def keep_group(stat)
            return if @file.stat.gid == stat.gid

            @file.chown(nil, stat.gid)
          rescue SystemCallError
            @copy_in_place = true
          end

          # The mode a new file in directory gets, from the umask and the directory's default permissions: read from
          # an empty file the system creates there, rather than from File.umask, which sets the process's umask to 0
          # for a moment, a moment in which another thread's new file is open to everyone.
          def self.new_file_mode(directory)
            mode = nil
            probe = Dir::Tmpname.create([".gamba.", ".mode"], directory) do |name|
              File.open(name, File::WRONLY | File::CREAT | File::EXCL, 0o666) { mode = _1.stat.mode & 0o777 }
            end
            mode
          ensure
            File.delete(probe) if probe
          end

          # Closes the file, and renames it over path when it was written next to it. A path rename cannot replace,
          # a mount point, or whose group the new file could not get, gets the file copied in place, keeping its own
          # permissions and group.
          def commit
            # Through the descriptor, once its last bytes are out (a write clears the setuid and setgid bits): a path
            # could have been swapped for a link to another file.
            file.flush
            file.chmod(@mode) if @temporary && !@copy_in_place
            file.close
            return unless @temporary

            return copy_in_place if @copy_in_place

            begin
              File.rename(@temporary, @path)
            rescue Errno::EXDEV, Errno::EBUSY
              copy_in_place
            end
          end

          # Into the file the document began with, never a link or another file put at path since; a file gone since
          # is replaced, as a new one. The document is opened before the target is truncated, so losing it never
          # empties the target.
          private def copy_in_place
            File.open(@temporary, File::RDONLY | File::BINARY) do |source|
              begin
                target = File.open(@path, File::WRONLY | File::NOFOLLOW | File::BINARY)
              rescue Errno::ENOENT
                source.close
                File.chmod(@mode, @temporary)
                return File.rename(@temporary, @path)
              end
              begin
                raise IOError, "#{@path} is no longer the file the document began with: it is left as it is" unless @stat && target.stat.dev == @stat.dev && target.stat.ino == @stat.ino

                target.truncate(0)
                IO.copy_stream(source, target)
              ensure
                target.close
              end
            end
            File.delete(@temporary)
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

        Stream = Struct.new(:writer, :io, :file, :written_pages, :written_objects, :packed, :until_total, :total_known, :repeating, :repeating_written, :held, :new_images)

        # Opens destination, a file name or an IO, told apart as Gamba::Document#write tells them (see
        # Streaming.file_name), and writes the header. A file name gets its file as ReplacingFile writes it.
        def gamba_stream_to(destination)
          gamba_refuse_streaming("a tagged PDF (pdf: :ua) writes its structure tree from every page's marked content") if tagged?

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
          @gamba_stream = Stream.new(writer:, io:, file:, written_pages: 0, written_objects: 0, packed: [], until_total: {}, total_known: false, repeating: false, repeating_written: false, held: {}, new_images: [])
        end

        # Every page but the current one is final: each is finished as render finishes it, written, and released. An
        # error or a throw while a page is written (a refusal, an IO that fails) leaves it half written: the document
        # is abandoned, and takes nothing more.
        def gamba_write_finished_pages
          current = page_number
          return if current - 1 <= @gamba_stream.written_pages

          y_on_current = y
          written = false
          begin
            ((@gamba_stream.written_pages + 1)...current).each { gamba_write_page(_1) }
            written = true
          ensure
            gamba_abandon_stream(:failed) unless written
          end
          go_to_page(current)
          self.y = y_on_current
        end

        def gamba_write_page(number)
          go_to_page(number)
          gamba_close_open_blocks_on_page
          gamba_run_repeaters_on(number, written: true)
          unless page.equal?(pages[number - 1])
            gamba_refuse_streaming("a repeater runs past the bottom of page #{number} onto the next one, which it would write before its time")
          end
          close_graphics_states
          page.finalize
          @gamba_stream.written_pages = number
          @gamba_stream.packed << page.dictionary unless @gamba_stream.held.key?(number)
          @gamba_stream.writer.write_finished([page.content, *gamba_new_images], [], nil)
          page.content.data = nil
          page.stack = []
          @font_metric_cache&.trim(MEASURED_WORDS)
          gamba_pack_page_dictionaries if @gamba_stream.packed.size >= PACKED_PAGES
        end

        # Repeaters draw as render draws them, once every block of the document has ended: within the margin box
        # from its top, with no indent, in the default text state and the page's own coordinates, whatever bounds, indent, text state or
        # transformation block the page broke in. Render draws them in the font the document ends in, unknown here: each draws in the font in
        # effect where it was declared. On a page written before the last, the page count is unknown: reading it
        # raises (see page_count).
        def gamba_run_repeaters_on(number, written: false)
          bounds = @bounding_box
          margin_box = @margin_box
          text_state = TEXT_STATE_VARIABLES.map { instance_variable_get(_1) }
          TEXT_STATE_VARIABLES.each { instance_variable_set(_1, nil) }
          resume_text_state
          @margin_box = nil
          generate_margin_box
          @bounding_box = @margin_box
          transformations = [@transformation_stack, @saved_transformation_stack_lengths]
          @transformation_stack = [TransformationStack::IDENTITY.dup]
          @saved_transformation_stack_lengths = []
          @y = @margin_box.absolute_top
          stream = @gamba_stream
          stream.repeating = true
          stream.repeating_written = written
          repeaters.each do |repeater|
            save_font do
              set_font(*repeater.font_settings)
              repeater.run(number)
            end
          end
        ensure
          if stream
            stream.repeating = false
            stream.repeating_written = false
          end
          @bounding_box = bounds
          @margin_box = margin_box
          @transformation_stack, @saved_transformation_stack_lengths = transformations if transformations
          TEXT_STATE_VARIABLES.zip(text_state) { instance_variable_set(_1, _2) } if text_state
        end

        # Images are final once made: they go out with the first page drawing them.
        # Drawn again, an image needs only its size: its pixels go once it is written.
        def gamba_new_images
          images = @objects[@gamba_stream.written_objects..].select { _1.stream? && _1.data.is_a?(Hash) && _1.data[:Subtype] == :Image }
          @gamba_stream.written_objects = @objects.size
          @gamba_stream.new_images.each { _1.release_data if _1.respond_to?(:release_data) }.clear
          images
        end

        def gamba_pack_page_dictionaries
          @gamba_stream.writer.write_finished([], @gamba_stream.packed, ref!(nil))
          @gamba_stream.packed = []
        end

        # The page total, once the document closes; nil while pages are written.
        def gamba_known_page_total
          page_count if @gamba_stream.is_a?(Stream) && @gamba_stream.total_known
        end

        # What a block draws on this page needs the page total: the page shows a form XObject, which the block
        # draws into once the document closes, from state, the graphic state the page is in here, which the form
        # inherits. A drawer, a header or a footer, gives the same block and state on every page: only the number of
        # each page and of its form are kept for it, and the form is made at the end. The page dictionary waits too,
        # small, for the links the block makes.
        def gamba_draw_when_total_known(drawer, state, &block)
          name = "Total#{(@gamba_stream.until_total.keys.index(drawer) || @gamba_stream.until_total.size) + 1}"
          pages_and_forms = (@gamba_stream.until_total[drawer] ||= [state, block, gamba_font_settings, []]).last
          form = ref!(nil)
          page.xobjects[name] = form
          add_content("/#{name} Do")
          pages_and_forms.push(page_number, form.identifier)
          @gamba_stream.held[page_number] = true
        end

        # Each form a written page shows, drawn on that page's geometry now that the total is known, and written; the
        # links drawn in it go to the page, where viewers look for them.
        def gamba_draw_page_totals
          @gamba_stream.total_known = true
          return if @gamba_stream.until_total.empty?

          @gamba_stream.until_total.each_value do |state, block, font_settings, pages_and_forms|
            pages_and_forms.each_slice(2) do |number, identifier|
              @page_number = number
              @page = pages[number - 1]
              @margin_box = nil
              generate_margin_box
              _left, _bottom, width, height = page.dimensions
              form = @objects[identifier - 1]
              form.data = {Type: :XObject, Subtype: :Form, BBox: [0, 0, width, height]}
              form.empty_stream = true
              # In the font the repeater drew the page in, as on the pages drawn once the total is known.
              save_font do
                set_font(*font_settings)
                page.stamp_stream(form, frozen: false) { save_graphics_state(state, &block) }
              end
              annotations = form.data.delete(:Annots)
              if annotations
                # A widget names the page it is on, which the form stood for while it was drawn.
                annotations.each { _1.data[:P] = page.dictionary if _1.data.is_a?(Hash) && _1.data.key?(:P) }
                (page.dictionary.data[:Annots] ||= []).concat(annotations)
              end
              @gamba_stream.writer.write_finished([form], [], nil)
              form.data = nil
            end
          end
          # The last page may be written: once a trailing page is deleted, every page left is.
          if gamba_written_page?(page_count)
            @page_number = page_count
            @page = pages.last
          else
            go_to_page(page_count)
          end
        end

        # Blocks still open on a page being written began there or before, and end on a later page: as at render,
        # once they have ended, what is drawn on the page from here is drawn outside them, with the settings in
        # effect before them.
        def gamba_close_open_blocks_on_page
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
        def gamba_close_stream
          raise ArgumentError, "the document is not being written: Gamba.document(to:) writes it" unless gamba_streaming?
          gamba_refuse_ended unless @gamba_stream.is_a?(Stream)

          gamba_draw_page_totals
          @gamba_watermark&.fill_stamps(self)
          ((@gamba_stream.written_pages + 1)..page_count).each do |number|
            go_to_page(number)
            close_restored_graphics_states
            gamba_run_repeaters_on(number)
          end
          gamba_finalize_document(@gamba_stream.written_pages)
          @gamba_stream.writer.finish(version: @version)
          if @gamba_stream.file
            @gamba_stream.file.commit
          elsif @gamba_stream.io.respond_to?(:flush)
            @gamba_stream.io.flush
          end
          @gamba_stream = :closed
          self
        end

        # A document that raised while being built: its temporary file goes, the file it was to replace stays.
        # state is :failed when writing a page failed, which Gamba.document then raises about at the end of its block,
        # even a block that rescued the error; abandon, called after, says the caller gives up.
        def gamba_abandon_stream(state = :abandoned)
          @gamba_stream = :abandoned if @gamba_stream == :failed && state == :abandoned
          return unless @gamba_stream.is_a?(Stream)

          stream = @gamba_stream
          @gamba_stream = state
          stream.file&.discard
        end

        def gamba_stream_failed?
          @gamba_stream == :failed
        end

        # Drawing on, or closing, a document written as it is built once it is closed or abandoned: nothing more is
        # written, so nothing more is taken.
        def gamba_refuse_ended
          raise ArgumentError, "the document was abandoned: nothing more is written" if @gamba_stream == :abandoned
          raise ArgumentError, "the document was abandoned when writing a page failed: nothing more is written" if @gamba_stream == :failed

          raise ArgumentError, "the document is closed already: it is written, and takes nothing more"
        end

        def gamba_stream_ended?
          !@gamba_stream.nil? && !@gamba_stream.is_a?(Stream)
        end

        def gamba_stream_open?
          @gamba_stream.is_a?(Stream)
        end

        def gamba_written_page?(number)
          @gamba_stream.is_a?(Stream) && number.between?(1, @gamba_stream.written_pages)
        end

        # A number below 1 counts from the end, as go_to_page takes it.
        def gamba_refuse_written_page(number, what)
          number = ((number - 1) % page_count) + 1 if number < 1
          return unless gamba_written_page?(number)

          raise Errors::PageWritten, "#{what} page #{number}, which is written already: a document written as it is built " \
            "(Gamba.document(to:)) writes each page once the next one starts"
        end

        def gamba_refuse_streaming(reason)
          raise ArgumentError, "this document cannot be written as it is built (Gamba.document(to:)): #{reason}. Build it, then write it with write"
        end

        def gamba_refuse_when_streaming(what, reason = "its pages are written as it is built, and it is complete once closed")
          return unless gamba_streaming?

          raise ArgumentError, "#{what} cannot be used on a document written as it is built (Gamba.document(to:)): #{reason}"
        end
      end
    end
  end
end
