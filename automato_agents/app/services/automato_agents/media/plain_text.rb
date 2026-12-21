# Reads a text file (TXT, CSV) of the media port and of the knowledge base: only its beginning,
# up to max_chars, as UTF-8 when it is valid UTF-8, else as Windows-1252 (the usual encoding of
# Brazilian spreadsheets). NUL is dropped, as jsonb cannot keep it.
module AutomatoAgents::Media::PlainText
  FALLBACK_ENCODING = Encoding::Windows_1252
  # UTF-8 takes up to 4 bytes a character.
  MAX_BYTES_A_CHAR = 4

  # Returns the text, stripped and cut at max_chars.
  def self.read(blob, max_chars:)
    read_bytes = [blob.byte_size, max_chars * MAX_BYTES_A_CHAR].min
    bytes = blob.download_chunk(0...read_bytes)
    utf8_text(bytes, cut: read_bytes < blob.byte_size).strip.first(max_chars)
  end

  # A read cut in the middle of a UTF-8 character still reads as UTF-8: the incomplete character
  # at the end is dropped.
  def self.utf8_text(bytes, cut:)
    utf8 = valid_utf8(bytes, cut)
    text = utf8 || bytes.dup.force_encoding(FALLBACK_ENCODING).encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
    text.delete("\u0000")
  end
  private_class_method :utf8_text

  def self.valid_utf8(bytes, cut)
    dropped_bytes = cut ? 0...MAX_BYTES_A_CHAR : 0..0
    dropped_bytes.each do |count|
      utf8 = bytes.byteslice(0, bytes.bytesize - count).force_encoding(Encoding::UTF_8)
      return utf8 if utf8.valid_encoding?
    end
    nil
  end
  private_class_method :valid_utf8
end
