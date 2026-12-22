# A read-only view of a stream that ends after max_bytes, for the XML parts of a customer's
# office file: a small zip entry can inflate to gigabytes, and only its beginning is needed.
class AutomatoAgents::Media::CappedStream
  # The error the stream raised while being read (the XML reader reports it only as an IO error).
  attr_reader :read_bytes, :error

  def initialize(stream, max_bytes)
    @stream = stream
    @max_bytes = max_bytes
    @read_bytes = 0
  end

  # IO#read(length) semantics, which is what the XML reader calls: nil at the end.
  def read(length = nil, _buffer = nil)
    remaining = @max_bytes - @read_bytes
    return if remaining <= 0

    chunk = @stream.read(length ? [length, remaining].min : remaining)
    @read_bytes += chunk.bytesize if chunk
    chunk
  rescue Zip::Error => e
    @error = e
    raise
  end

  def exhausted?
    @read_bytes >= @max_bytes
  end
end
